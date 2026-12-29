// OrcaCore's Objective-C++ bridge: implements Core/Bridge/include/OrcaCore.h over the lifted Android core.
// - OCEngine: commands run on one engine thread (16 MB stack, like libslic3r's own workers), JSON <-> Foundation,
//   completions and events on the main queue.
// - OCViewport: the core's Viewport (camera, picking, drags) drawn by the Metal renderer (Core/Metal).
// - Every method runs its C++ inside orca::guard (OCGuard.hpp): no C++ exception crosses this file.
#import "OrcaCore.h"

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include <atomic>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <mutex>

#include <boost/thread.hpp>

#include "OCGuard.hpp"
#include "Core.hpp"
#include "Gizmos.hpp"
#include "Host.hpp"
#include "LayersEditing.hpp"
#include "Preview.hpp"
#include "CadView.hpp"
#include "Viewport.hpp"
#include "ImGuiOverlay.hpp"
#include "I18n.hpp"
#include "MetalRenderer.hpp"
#include "libslic3r/Thread.hpp"

using orca::json;

NSErrorDomain const OCErrorDomain = @"OCErrorDomain";
NSString *const OCErrorCxxTypeKey = @"OCErrorCxxType";
NSString *const OCErrorCommandKey = @"OCErrorCommand";

namespace orca { extern std::atomic<bool> shift_down, ctrl_down; }
namespace orca { const char *build_time(); }   // build_stamp.cpp, generated on every build (round 5b)
// round 5b test hook (Core/Tests): the engine lock, for the tests where another thread holds it and then asks
namespace orca { std::recursive_mutex &test_engine_lock() { return Core::get().mutex; } }

#pragma mark - JSON <-> Foundation

static NSString *ns_string(const std::string &s)
{
    NSString *r = [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding];
    if (!r) r = [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSISOLatin1StringEncoding];
    return r ?: @"";
}

static id ns_from_json(const json &j)
{
    switch (j.type()) {
    case json::value_t::null: return [NSNull null];
    case json::value_t::boolean: return j.get<bool>() ? @YES : @NO;
    case json::value_t::number_integer: return @(j.get<int64_t>());
    case json::value_t::number_unsigned: return @(j.get<uint64_t>());
    case json::value_t::number_float: return @(j.get<double>());
    case json::value_t::string: return ns_string(j.get_ref<const std::string &>());
    case json::value_t::array: {
        NSMutableArray *a = [NSMutableArray arrayWithCapacity:j.size()];
        for (const json &x : j) [a addObject:ns_from_json(x)];
        return a;
    }
    case json::value_t::object: {
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:j.size()];
        for (auto it = j.begin(); it != j.end(); ++it) d[ns_string(it.key())] = ns_from_json(it.value());
        return d;
    }
    default: return [NSNull null];
    }
}

static json json_from_ns(id o)
{
    if (!o || o == [NSNull null]) return nullptr;
    if ([o isKindOfClass:[NSString class]]) return std::string([(NSString *)o UTF8String] ?: "");
    if ([o isKindOfClass:[NSNumber class]]) {
        NSNumber *n = o;
        if (CFGetTypeID((__bridge CFTypeRef)n) == CFBooleanGetTypeID()) return bool(n.boolValue);
        const char *t = n.objCType;
        if (t[0] == 'f' || t[0] == 'd') return n.doubleValue;
        if (t[0] == 'Q' || t[0] == 'L' || t[0] == 'I') return n.unsignedLongLongValue;
        return n.longLongValue;
    }
    if ([o isKindOfClass:[NSArray class]]) {
        json a = json::array();
        for (id x in (NSArray *)o) a.push_back(json_from_ns(x));
        return a;
    }
    if ([o isKindOfClass:[NSDictionary class]]) {
        json d = json::object();
        for (id k in (NSDictionary *)o) d[std::string([[k description] UTF8String] ?: "")] = json_from_ns(((NSDictionary *)o)[k]);
        return d;
    }
    return std::string([[o description] UTF8String] ?: "");
}

static NSDictionary *ns_result(const json &r)
{
    if (r.is_object()) return ns_from_json(r);
    return @{@"result": ns_from_json(r)};
}

static NSError *ns_error(const orca::GuardFailure &f, NSString *command)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[NSLocalizedDescriptionKey] = ns_string(f.message.empty() ? std::string("C++ exception") : f.message);
    info[OCErrorCxxTypeKey] = ns_string(f.type);
    if (command) info[OCErrorCommandKey] = command;
    return [NSError errorWithDomain:OCErrorDomain code:f.code ?: OCErrorInternal userInfo:info];
}

#pragma mark - Engine thread

namespace {
// The serial engine queue: one thread with a 16 MB stack (secondary threads default to 512 KB on iOS, too little
// for libslic3r), running tasks in order. Every task runs inside orca::guard.
class EngineThread
{
public:
    EngineThread() { m_thread = Slic3r::create_thread([this] { loop(); }); }
    void post(std::function<void()> fn)
    {
        {
            std::lock_guard<std::mutex> l(m_mutex);
            m_tasks.push_back(std::move(fn));
        }
        m_cv.notify_one();
    }
    // runs fn on the engine thread and waits for it
    void sync(const std::function<void()> &fn)
    {
        std::mutex m;
        std::condition_variable cv;
        bool done = false;
        post([&] {
            fn();
            std::lock_guard<std::mutex> l(m);
            done = true;
            cv.notify_one();
        });
        std::unique_lock<std::mutex> l(m);
        cv.wait(l, [&] { return done; });
    }

private:
    void loop()
    {
        for (;;) {
            std::function<void()> fn;
            {
                std::unique_lock<std::mutex> l(m_mutex);
                m_cv.wait(l, [this] { return !m_tasks.empty(); });
                fn = std::move(m_tasks.front());
                m_tasks.pop_front();
            }
            // a C++ thread has no autorelease pool: each task gets one (the result conversion to Foundation objects
            // autoreleases; a large preview.info result overflowed the runtime's fallback pool and aborted)
            @autoreleasepool {
                orca::GuardFailure f = orca::guard(fn);
                if (f) orca::report_failure("engine task", f);
            }
        }
    }
    boost::thread                     m_thread;
    std::mutex                        m_mutex;
    std::condition_variable           m_cv;
    std::deque<std::function<void()>> m_tasks;
};
EngineThread &engine_thread()
{
    static EngineThread *t = new EngineThread();   // lives for the process
    return *t;
}
} // namespace

#pragma mark - OCEngine

@interface OCEngineImpl : NSObject <OCEngine>
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *kind, NSDictionary<NSString *, id> *data);
@property (nonatomic, copy) NSString *resources;
@end

@implementation OCEngineImpl

- (void)call:(NSString *)command
        args:(NSDictionary<NSString *, id> *)args
  completion:(void (^)(NSDictionary<NSString *, id> *_Nullable, NSError *_Nullable))completion
{
    std::string cmd = command.UTF8String ?: "";
    json a = json::object();
    orca::GuardFailure pf = orca::guard([&] { a = json_from_ns(args ?: @{}); });
    void (^done)(NSDictionary *, NSError *) = [completion copy];
    if (pf) {
        NSError *e = ns_error(pf, command);
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(nil, e); });
        return;
    }
    engine_thread().post([cmd, a, command, done] {
        json result;
        orca::GuardFailure f = orca::guard([&] { result = orca::Core::get().call(cmd, a); });
        NSDictionary *r = nil;
        NSError *e = nil;
        if (f) e = ns_error(f, command);
        else {
            orca::GuardFailure cf = orca::guard([&] { r = ns_result(result); });
            if (cf) e = ns_error(cf, command);
        }
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(r, e); });
    });
}

- (nullable NSDictionary<NSString *, id> *)pure:(NSString *)command
                                           args:(NSDictionary<NSString *, id> *)args
                                          error:(NSError **)error
{
    NSDictionary *r = nil;
    orca::GuardFailure f = orca::guard([&] {
        json result = orca::Core::call_pure(command.UTF8String ?: "", json_from_ns(args ?: @{}));
        r = ns_result(result);
    });
    if (f) {
        if (error) *error = ns_error(f, command);
        return nil;
    }
    return r;
}

- (NSString *)translate:(NSString *)text context:(nullable NSString *)context
{
    NSString *r = text;
    orca::GuardFailure f = orca::guard([&] {
        std::string out = context.length ? orca::translate_ctx(text.UTF8String ?: "", context.UTF8String)
                                         : orca::translate(text.UTF8String ?: "");
        r = ns_string(out);
    });
    return f ? text : r;
}

// round 5 (item F): questions wait for the app's answer (Host_apple.mm)
- (void)setAnswersQuestions:(BOOL)on
{
    orca::GuardFailure f = orca::guard([&] { orca::Host::set_answers_questions(on); });
    if (f) orca::report_failure("setAnswersQuestions", f);
}

- (BOOL)answerQuestion:(NSInteger)questionId answer:(NSDictionary<NSString *, id> *)answer
{
    bool ok = false;
    orca::GuardFailure f = orca::guard([&] {
        json a = json_from_ns(answer ?: @{});
        ok = orca::Host::answer((long long) questionId, a.is_object() ? a : json::object());
    });
    if (f) orca::report_failure("answerQuestion", f);
    return ok;
}

- (void)deliver:(NSString *)kind data:(NSDictionary *)data
{
    void (^cb)(NSString *, NSDictionary *) = self.onEvent;
    if (cb) cb(kind, data);
}

@end

#pragma mark - OCViewport

// Round 5 (item F), round 5b: the main thread never blocks on the engine lock. The thread that holds it may be about to
// ask a question, and the main thread is the one that answers (round 5a checked only for a question already waiting, so
// a call made just before the question froze the app for good). Viewport calls that need the lock only try it; when
// it is busy, or a question waits, they are held back here (main thread only) and retried in order: every 50 ms and
// once the last question has its answer. Calls made while others are held back queue behind them.
static NSMutableArray<BOOL (^)(void)> *g_deferred;   // each returns NO while it still cannot run
static int  g_deferred_drag_ends = 0;   // held-back drag ends: no new drag starts before they ran
static bool g_retry_scheduled = false;
static bool question_waiting() { return orca::Host::questions_waiting() > 0; }
static bool calls_held_back() { return g_deferred.count > 0; }
static void run_deferred();
static void schedule_retry()
{
    if (g_retry_scheduled) return;
    g_retry_scheduled = true;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        g_retry_scheduled = false;
        run_deferred();
    });
}
static void defer_call(BOOL (^b)(void))
{
    if (!g_deferred) g_deferred = [NSMutableArray array];
    [g_deferred addObject:[b copy]];
    schedule_retry();
}
static void run_deferred()
{
    while (g_deferred.count && !question_waiting()) {
        BOOL (^b)(void) = g_deferred.firstObject;
        if (!b()) break;
        [g_deferred removeObjectAtIndex:0];
    }
    if (g_deferred.count) schedule_retry();
}
// runs fn holding the engine lock if it is free (or already this thread's: the lock is recursive); false: busy, not run
static bool with_engine_lock(const std::function<void()> &fn)
{
    std::unique_lock<std::recursive_mutex> l(orca::Core::get().mutex, std::try_to_lock);
    if (!l.owns_lock()) return false;
    fn();
    return true;
}

// round 5 (item A): how the app commits a drag (Android's PrepareScreen onMoved): the command and its arguments
static json drag_result(const json &j)
{
    if (j.is_array() && j.size() >= 3) {   // the selected objects: the distance in mm
        const double dx = j[0], dy = j[1];
        if (std::abs(dx) + std::abs(dy) <= 1e-6) return json::object();
        json delta = {dx, dy, 0.};
        return {{"delta", delta}, {"commit", {{"command", "selection.translate"}, {"args", {{"delta", delta}}}}}};
    }
    if (!j.is_object()) return json::object();
    json r = j;
    if (j.contains("wipe_tower") && j.contains("delta"))
        r["commit"] = {{"command", "wipe_tower.move"}, {"args", {{"plate", j["wipe_tower"]}, {"delta", j["delta"]}}}};
    else if (j.contains("connector") && j.contains("pos"))
        r["commit"] = {{"command", "gizmo.cut_connector_move"}, {"args", {{"index", j["connector"]}, {"pos", j["pos"]}}}};
    else if (j.contains("matrix"))
        r["commit"] = {{"command", "selection.transform_world"}, {"args", {{"matrix", j["matrix"]}, {"name", j.value("name", std::string())}}}};
    return r;
}

@interface OCViewportImpl : NSObject <OCViewport>
@end

@implementation OCViewportImpl {
    orca::MetalRenderer *_renderer;
    orca::Viewport::Window *_window;   // this canvas's tab, camera and size; the engine keeps the memory (never freed)
    CGFloat _scale;
    BOOL _uiScaleSet;   // setUIScale: called; until then the UI scale is the screen's (GLCanvas3D::get_scale on a Retina Mac)
    CGFloat _insets[4]; // setSafeInsets (points): top, left, bottom, right, applied again when the scale changes
}

- (instancetype)initWithResources:(NSString *)resources
{
    if ((self = [super init])) {
        _scale = 1;
        _renderer = new orca::MetalRenderer(resources.UTF8String ?: "");
        _window = orca::Viewport::get().open_window();
    }
    return self;
}

- (void)dealloc
{
    delete _renderer;
    if (_window) orca::Viewport::get().close_window(_window);
}
// also on every touch: with a window on an external display, UIKit may leave both windows key
- (void)becomeActive { orca::Viewport::get().activate(_window); }

// runs a viewport call for one window inside the guard; a failure is logged and reported as an "error" event
static bool vp_guard(orca::Viewport::Window *window, const char *where, const std::function<void()> &fn)
{
    orca::Viewport::Use use(window);
    orca::GuardFailure f = orca::guard(fn);
    if (f) orca::report_failure(std::string("viewport ") + where, f);
    return !f;
}

- (void)attachToLayer:(CAMetalLayer *)layer device:(id<MTLDevice>)device
{
    vp_guard(_window, "attach", [&] { _renderer->attach(layer, device); });
}

- (void)resizeToWidth:(CGFloat)width height:(CGFloat)height scale:(CGFloat)scale
{
    _scale = scale > 0 ? scale : 1;
    vp_guard(_window, "resize", [&] {
        _renderer->set_contents_scale(_scale);
        if (!_uiScaleSet) orca::Gizmos::get().set_ui_scale(float(_scale));   // the ImGui panels, navigator and gizmos in points
        orca::Viewport::get().set_points_scale(float(_scale));
        orca::Viewport::get().set_safe_insets(float(_insets[0] * _scale), float(_insets[1] * _scale), float(_insets[2] * _scale), float(_insets[3] * _scale));
        _renderer->resize(int(width * _scale + 0.5), int(height * _scale + 0.5));
    });
}

- (void)setLiveResize:(BOOL)live
{
    vp_guard(_window, "setLiveResize", [&] { _renderer->set_live_resize(live); });
}

- (BOOL)drawFrame
{
    bool more = false;
    vp_guard(_window, "draw", [&] { more = _renderer->draw(); });
    return more;
}

- (void)orbitByDX:(CGFloat)dx dy:(CGFloat)dy { [self becomeActive]; vp_guard(_window, "orbit", [&] { orca::Viewport::get().orbit(dx * _scale, dy * _scale); }); }
- (void)panByDX:(CGFloat)dx dy:(CGFloat)dy { [self becomeActive]; vp_guard(_window, "pan", [&] { orca::Viewport::get().pan(dx * _scale, dy * _scale); }); }
- (BOOL)revealSelectionFromTop:(CGFloat)top toBottom:(CGFloat)bottom share:(CGFloat)share
{
    bool moved = false;
    vp_guard(_window, "reveal", [&] { moved = orca::Viewport::get().reveal_selection(top * _scale, bottom * _scale, share); });
    return moved;
}
- (void)zoomBy:(CGFloat)factor atX:(CGFloat)x y:(CGFloat)y
{
    [self becomeActive];
    vp_guard(_window, "zoom", [&] { orca::Viewport::get().zoom(factor, x * _scale, y * _scale); });
}
- (void)setView:(NSString *)name { vp_guard(_window, "setView", [&] { orca::Viewport::get().set_view(name.UTF8String ?: "iso"); }); }
- (void)zoomTo:(NSString *)what
{
    NSString *w = [what copy] ?: @"plate";
    orca::Viewport::Window *const window = _window;
    BOOL (^zoom)(void) = ^BOOL {
        bool done = true;   // a failure inside is reported once, not retried
        vp_guard(window, "zoomTo", [&] { done = orca::Viewport::get().zoom_to(w.UTF8String, false); });
        return done;
    };
    if (question_waiting() || calls_held_back() || !zoom()) defer_call(zoom);
}

- (NSDictionary<NSString *, id> *)pickAtX:(CGFloat)x y:(CGFloat)y
{
    NSDictionary *r = @{@"kind": @"empty", @"hit": @NO};
    [self becomeActive];
    vp_guard(_window, "pick", [&] {
        json p = orca::Viewport::get().pick(x * _scale, y * _scale);
        if (!p.contains("kind")) {
            if (p.value("hit", false)) p["kind"] = "object";
            else if (p.contains("plate") && p["plate"].is_number_integer() && p["plate"].get<int>() >= 0) p["kind"] = "plate";
            else p["kind"] = "empty";
        }
        r = ns_from_json(p);
    });
    return r;
}

- (BOOL)dragStartAtX:(CGFloat)x y:(CGFloat)y
{
    if (question_waiting() || g_deferred_drag_ends) return NO;   // a held-back drag end would end this new drag
    bool taken = false;
    [self becomeActive];
    vp_guard(_window, "dragStart", [&] { taken = orca::Viewport::get().drag_start(x * _scale, y * _scale); });
    return taken;
}
- (void)dragMoveToX:(CGFloat)x y:(CGFloat)y
{
    auto move = [&] { vp_guard(_window, "dragMove", [&] { orca::Viewport::get().drag_move(x * _scale, y * _scale); }); };
    if (!orca::Viewport::get().drag_takes_core_lock()) { move(); return; }
    if (question_waiting() || g_deferred_drag_ends) return;
    with_engine_lock(move);   // the lock busy: this step of the drag is dropped, the next one catches up
}
- (NSDictionary<NSString *, id> *)dragEnd
{
    NSDictionary *r = @{};
    auto end = [&] { vp_guard(_window, "dragEnd", [&] { r = ns_from_json(drag_result(orca::Viewport::get().drag_end())); }); };
    if (!orca::Viewport::get().drag_end_takes_core_lock()) { end(); return r; }
    if (!question_waiting() && !calls_held_back() && with_engine_lock(end)) return r;
    ++g_deferred_drag_ends;
    orca::Viewport::Window *const window = _window;
    defer_call(^BOOL {
        if (!with_engine_lock([window] { vp_guard(window, "dragEnd", [] { orca::Viewport::get().drag_end(); }); })) return NO;
        --g_deferred_drag_ends;
        return YES;
    });
    return @{};
}

- (BOOL)designTouch:(OCDesignTouch)kind atX:(CGFloat)x y:(CGFloat)y modifiers:(NSInteger)modifiers
{
    using Touch = orca::cad_view::Touch;
    if (!orca::cad_view::open()) return NO;
    const Touch  k  = Touch(kind);
    const double px = x * _scale, py = y * _scale;
    const int    mods = int(modifiers);
    if (k == Touch::Press) [self becomeActive];
    bool taken = false;
    // A press dropped while the engine was busy: when the finger lifts where it came down, the tap still counts.
    static bool   missed = false;
    static double missed_x = 0, missed_y = 0;
    if (k == Touch::Drag && missed && std::hypot(px - missed_x, py - missed_y) > 6 * _scale) missed = false;
    const bool tap = k == Touch::Release && missed;
    if (k != Touch::Drag && k != Touch::Hover) missed = false;
    auto send = [&] { vp_guard(_window, "designTouch", [&] {
        if (tap) orca::cad_view::touch(Touch::Press, px, py, mods);
        taken = orca::cad_view::touch(k, px, py, mods);
    }); };
    if (!question_waiting() && !g_deferred_drag_ends && !calls_held_back() && with_engine_lock(send)) return taken;
    if (k == Touch::Press) { missed = true; missed_x = px; missed_y = py; }
    if (k == Touch::Press || k == Touch::Drag || k == Touch::Hover) return NO;   // busy: dropped, as a gizmo drag's
    ++g_deferred_drag_ends;   // the end of a gesture or a tap must arrive; no new one starts before it
    orca::Viewport::Window *const window = _window;
    defer_call(^BOOL {
        if (!with_engine_lock([=] { vp_guard(window, "designTouch", [=] {
                if (tap) orca::cad_view::touch(Touch::Press, px, py, mods);
                orca::cad_view::touch(k, px, py, mods);
            }); })) return NO;
        --g_deferred_drag_ends;
        return YES;
    });
    return YES;
}

- (void)hoverAtX:(CGFloat)x y:(CGFloat)y
{
    vp_guard(_window, "hover", [&] {
        orca::Viewport &vp = orca::Viewport::get();
        const bool gone = isnan(x) || isnan(y);
        // IP.4: ImGui's windows (the focus mode plate switcher) see the pointer; PartPlate's icons take their hover form
        bool changed = orca::ImGuiOverlay::get().hover(gone ? 0.f : float(x * _scale), gone ? 0.f : float(y * _scale), !gone);
        int icon = -1;
        if (gone) _renderer->set_hover(-1, -1);
        else {
            // never waits for the engine lock (every pointer move); busy with an old copy: kind "busy", no object hovered
            json p = vp.pick(x * _scale, y * _scale, false);
            if (p.value("hit", false)) _renderer->set_hover(p.value("obj", -1), p.value("inst", -1));
            else _renderer->set_hover(-1, -1);
            if (p.contains("plate_icon") && p["plate_icon"].is_string()) {
                static const char *names[] = {"close", "orient", "arrange", "lock", "settings", "move_front", "imex_mode", "name", "filament_map"};
                const std::string n = p["plate_icon"];
                for (int k = 0; k < 9; ++k)
                    if (n == names[k]) icon = p.value("plate", 0) * 16 + k;
            }
        }
        changed |= vp.set_hover_icon(icon);
        if (changed) vp.request_redraw();
    });
}

- (BOOL)layersPressAtX:(CGFloat)x y:(CGFloat)y action:(NSInteger)action
{
    if (question_waiting() || calls_held_back()) return NO;
    bool taken = false;
    [self becomeActive];
    with_engine_lock([&] { vp_guard(_window, "layersPress", [&] { taken = orca::LayersEditing::get().press(x * _scale, y * _scale, int(action)); }); });
    return taken;
}
- (void)layersMoveToX:(CGFloat)x y:(CGFloat)y
{
    if (question_waiting()) return;
    with_engine_lock([&] { vp_guard(_window, "layersMove", [&] { orca::LayersEditing::get().move(x * _scale, y * _scale); }); });
}
- (void)layersRelease
{
    orca::Viewport::Window *const window = _window;
    BOOL (^release)(void) = ^BOOL {
        return with_engine_lock([window] { vp_guard(window, "layersRelease", [] { orca::LayersEditing::get().release(); }); });
    };
    if (question_waiting() || calls_held_back() || !release()) defer_call(release);
}

- (void)setPreview:(BOOL)on plate:(NSInteger)plate
{
    [self setPreview:on plate:plate shown:on];
}
- (void)setPreview:(BOOL)on plate:(NSInteger)plate shown:(BOOL)previewShown
{
    vp_guard(_window, "setPreview", [&] {
        orca::Viewport::get().set_preview(on, previewShown);
        if (on) orca::Preview::get().show_plate(int(plate));
    });
}
- (void)previewSet:(NSDictionary<NSString *, id> *)args
{
    vp_guard(_window, "previewSet", [&] {
        json j = json_from_ns(args ?: @{});
        orca::Preview::get().set(j);
        orca::Viewport::get().request_redraw();
    });
}
- (NSDictionary<NSString *, id> *)overlay
{
    NSDictionary *r = @{};
    vp_guard(_window, "overlay", [&] {
        json j = orca::Viewport::get().overlay();
        r = j.is_object() ? ns_from_json(j) : @{@"result": ns_from_json(j)};
    });
    return r;
}
- (void)setUIScale:(CGFloat)scale
{
    _uiScaleSet = YES;
    vp_guard(_window, "setUIScale", [&] { orca::Gizmos::get().set_ui_scale(float(scale)); });
}
- (void)setSafeInsetsTop:(CGFloat)top left:(CGFloat)left bottom:(CGFloat)bottom right:(CGFloat)right
{
    _insets[0] = top; _insets[1] = left; _insets[2] = bottom; _insets[3] = right;   // kept in points: a later resize rescales them
    const CGFloat k = _scale;   // points -> the camera's pixels
    vp_guard(_window, "setSafeInsets", [&] { orca::Viewport::get().set_safe_insets(float(top * k), float(left * k), float(bottom * k), float(right * k)); });
}
- (void)setShift:(BOOL)down { orca::shift_down = down; }
- (void)setControl:(BOOL)down { orca::ctrl_down = down; }
- (BOOL)centerOfMassTapAtX:(CGFloat)x y:(CGFloat)y
{
    if (question_waiting()) return NO;
    bool taken = false;
    vp_guard(_window, "comTap", [&] { taken = orca::Viewport::get().center_of_mass_tap(x * _scale, y * _scale); });
    return taken;
}
- (BOOL)navigatorTouchAtX:(CGFloat)x y:(CGFloat)y action:(NSInteger)action
{
    if (question_waiting()) return NO;
    bool taken = false;
    vp_guard(_window, "navigatorTouch", [&] { taken = orca::Viewport::get().navigator_touch(float(x * _scale), float(y * _scale), int(action)); });
    return taken;
}
- (void)setNavigatorTouchEnabled:(BOOL)on { orca::Viewport::get().set_navigator_touch(on); }
- (BOOL)paintTapAtX:(CGFloat)x y:(CGFloat)y
{
    if (question_waiting()) return NO;
    bool taken = false;
    with_engine_lock([&] { vp_guard(_window, "paintTap", [&] { taken = orca::Viewport::get().paint_tap(x * _scale, y * _scale); }); });
    return taken;
}

// iOS test hook (not in OrcaCore.h): renders one frame offscreen and returns BGRA8 pixels.
- (nullable NSData *)renderOffscreenWidth:(NSInteger)width height:(NSInteger)height device:(id<MTLDevice>)device
{
    NSData *out = nil;
    vp_guard(_window, "offscreen", [&] {
        std::vector<uint8_t> px;
        if (_renderer->render_offscreen(device, int(width), int(height), px)) out = [[NSData alloc] initWithBytes:px.data() length:px.size()];
    });
    return out;
}

// iOS test hook (not in OrcaCore.h, round 5b): the Text / SVG rotation ring's grabber on screen (points), {} without a ring
- (NSDictionary<NSString *, NSNumber *> *)ringGrabber
{
    NSDictionary *r = @{};
    vp_guard(_window, "ringGrabber", [&] {
        Slic3r::Vec2d g;
        if (orca::Gizmos::get().emboss_ring_grabber(orca::Viewport::get().camera(), g)) r = @{@"x": @(g.x() / _scale), @"y": @(g.y() / _scale)};
    });
    return r;
}

// iOS test hooks (not in OrcaCore.h), round 5b: the active gizmo's grabbers ({id, x, y} in points, as drag_start takes
// them) and a world point on screen (points), so a test drags a grabber by a known amount
- (NSArray<NSDictionary *> *)gizmoGrabbers
{
    NSMutableArray *r = [NSMutableArray array];
    vp_guard(_window, "gizmoGrabbers", [&] {
        for (const auto &g : orca::Viewport::get().gizmo_grabbers())
            [r addObject:@{@"id": @(g.first), @"x": @(g.second.x() / _scale), @"y": @(g.second.y() / _scale)}];
    });
    return r;
}
- (NSDictionary<NSString *, NSNumber *> *)projectWorldX:(double)x y:(double)y z:(double)z
{
    NSDictionary *r = @{};
    vp_guard(_window, "projectWorld", [&] {
        const Slic3r::Vec2d p = orca::Gizmos::project_point(orca::Viewport::get().camera(), Slic3r::Vec3d(x, y, z));
        r = @{@"x": @(p.x() / _scale), @"y": @(p.y() / _scale)};
    });
    return r;
}

// iOS test hook (not in OrcaCore.h): the last frame's timings (ms) and toolpath segment count.
- (NSDictionary<NSString *, id> *)frameStats
{
    return @{@"cpu_ms": @(_renderer->last_cpu_ms()), @"gpu_ms": @(_renderer->last_gpu_ms()), @"wait_ms": @(_renderer->last_wait_ms()),
             @"segments": @(_renderer->last_segments()), @"options": @(_renderer->last_options()), @"paths": @(_renderer->path_diagnostics().c_str()), @"more": @(_renderer->last_more()),
             @"fresh_segments": @(_renderer->last_fresh_segments()), @"preview": @(_renderer->last_preview())};
}

@end

#pragma mark - Factory

@implementation OCCore

static OCEngineImpl *s_engine;

+ (nullable id<OCEngine>)engineWithResources:(NSString *)resources
                                        data:(NSString *)data
                                    language:(NSString *)language
                                       error:(NSError **)error
{
    if (s_engine) return s_engine;   // one engine per process in round 2 (Core is a singleton)
    OCEngineImpl *engine = [OCEngineImpl new];
    engine.resources = resources;
    __weak OCEngineImpl *weak = engine;
    orca::Host::set_event_sink([weak](const std::string &kind, const json &data) {
        // GUI_App::CallAfter (Core::call_after): the Android app answered this event with "core.call_after"; here the
        // bridge drains the queue on the engine thread itself, and Swift never sees the event.
        if (kind == "call_after") {
            engine_thread().post([] {
                if (auto f = orca::guard([] { orca::Core::get().call("core.call_after", json::object()); }))
                    orca::report_failure("core.call_after", f);
            });
            return;
        }
        @autoreleasepool {   // events come from the engine, slicing and job threads (C++ threads without a pool)
            NSString *k = ns_string(kind);
            NSDictionary *d = data.is_object() ? ns_from_json(data) : @{@"result": ns_from_json(data)};
            dispatch_async(dispatch_get_main_queue(), ^{ [weak deliver:k data:d]; });
        }
    });
    // round 5: once the last waiting question has its answer, the held-back viewport calls run on the main thread
    orca::Host::set_idle_callback([] { dispatch_async(dispatch_get_main_queue(), ^{ run_deferred(); }); });
    std::string res = resources.UTF8String ?: "", dat = data.UTF8String ?: "", lang = language.UTF8String ?: "en";
    orca::GuardFailure f;
    engine_thread().sync([&] {
        f = orca::guard([&] {
            const auto t0 = std::chrono::steady_clock::now();
            json info = orca::Core::get().init(res, dat, lang);
            info["init_ms"] = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t0).count();
            info["build_time"] = orca::build_time();   // round 5b: the app's build stamp (UTC, ISO 8601)
            orca::set_init_info(info);
        });
    });
    if (f) {
        if (error) *error = ns_error(f, @"init");
        return nil;
    }
    s_engine = engine;
    return engine;
}

+ (id<OCViewport>)viewportForEngine:(id<OCEngine>)engine
{
    NSString *resources = [engine isKindOfClass:[OCEngineImpl class]] ? ((OCEngineImpl *)engine).resources : @"";
    return [[OCViewportImpl alloc] initWithResources:resources ?: @""];
}

@end
