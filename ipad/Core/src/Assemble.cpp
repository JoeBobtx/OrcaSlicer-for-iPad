// The Assembly view (Plater::select_view_3D("Assemble"), the AssembleView canvas): the instances at their assemble
// transformations without the bed, the explosion ratio and selection mode (GLCanvas3D::_render_assemble_control) and the
// assembly info (_render_assemble_info), both compiled from upstream on a stand-in canvas in the ImGui overlay.
#define IMGUI_DEFINE_MATH_OPERATORS
#include <cmath>
#include <cstdio>
#include <mutex>
#include <string>
#include <string_view>
#include <vector>

#include "Core.hpp"
#include "Host.hpp"
#include "ImGuiOverlay.hpp"
#include "Gizmos.hpp"
#include "Painter.hpp"
#include "Plater.hpp"
#include "Viewport.hpp"
#include "imgui_internal.h"
#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/Model.hpp"
#include "slic3r/GUI/I18N.hpp"

using namespace Slic3r;

namespace orca {
namespace asmv {
using namespace std::literals::string_view_literals;

enum class ECanvasType { CanvasView3D, CanvasPreview, CanvasAssembleView };
static float g_explosion_ratio = 1.f;   // GLVolume::explosion_ratio

struct Size
{
    int w, h;
    int get_width() const { return w; }
    int get_height() const { return h; }
};

// Selection: the volume selection mode of the Assembly view, and the box of the selected parts as shown
struct AsmSelection
{
    enum EMode { Volume, Instance };
    BoundingBoxf3 box;
    EMode get_volume_selection_mode() const { return Plater::get().assemble_part_mode ? Volume : Instance; }
    void  set_volume_selection_mode(EMode m)
    {
        Plater::get().assemble_part_mode = m == Volume;
        Host::event("assemble", {{"part_mode", m == Volume}});
    }
    void lock_volume_selection_mode() {}
    void unlock_volume_selection_mode() {}
    bool is_empty() const { return !box.defined; }
    const BoundingBoxf3 &get_bounding_box() const { return box; }
};
struct AsmGizmos
{
    enum class EType { Undefined, MmSegmentation };
    EType get_current_type() const { return Painter::get().kind() == "mmu" ? EType::MmSegmentation : EType::Undefined; }
    // GLGizmosManager::get_icon_texture_id: the "?" icon (toolbar_tooltip.svg)
    ImTextureID get_icon_texture_id(int) const { return (ImTextureID) (intptr_t) gl_icon_texture("toolbar_tooltip"); }
};
struct GLGizmosManager { enum MENU_ICON_NAME { IC_TOOLBAR_TOOLTIP }; };
struct AsmCanvas;
// GLGizmoUtils' "?" button: the shortcuts as its tooltip (shown while the finger is on it)
namespace GLGizmoUtils {
bool toolbar_circular_button(ImTextureID textureID, const char *id, float scale);
void render_tooltip_button(ImGuiWrapper *imgui_wrapper, const AsmCanvas &canvas, const std::vector<std::pair<wxString, wxString>> &shortcuts, float x, float y);
}
std::string shortkey_alt_prefix() { return u8"\u2325+"; }   // GUI.cpp on macOS
struct GLVolume { void set_bounding_boxes_as_dirty() { Viewport::get().reload(); } };
struct AsmVolumes { GLVolume one; std::vector<GLVolume *> volumes{&one}; };

struct AsmCanvas
{
    ECanvasType  m_canvas_type{ECanvasType::CanvasAssembleView};
    float        m_explosion_ratio{1.f};
    AsmSelection m_selection;
    AsmGizmos    m_gizmos;
    AsmVolumes   m_volumes;
    Size         size{1, 1};
    float        scale{1.f};
    float        inset_l{0.f}, inset_b{0.f}, inset_r{0.f};   // Viewport's safe insets (the app's bars over the canvas)

    Size  get_canvas_size() const { return size; }
    float get_scale() const { return scale; }
    const AsmGizmos &get_gizmos_manager() const { return m_gizmos; }
    // GLCanvas3D's constructor: the shortcuts of the Assembly view's "?" button
    std::vector<std::pair<wxString, wxString>> m_shortcuts_assembly_view = {
        {_L("Left mouse button"), _L("Object selection")},
        {wxString(shortkey_alt_prefix()) + _L("Left mouse button"), _L("Part selection")},
        {_L("1~16 number keys"), _L("Number keys can quickly change the color of objects")},
    };
    float _render_assembly_tooltip_button(ImGuiWrapper *imgui_wrapper) const;
    void  _render_assemble_control();
    void  _render_assemble_info() const;
};
#include "slic3r/GUI/AssembleOverlay.inc"
namespace GLGizmoUtils {
#include "slic3r/GUI/AsmTooltipButton.inc"
}

} // namespace asmv

static bool g_return_pressed = false;   // the Return button, acted on when the engine lock is free

// Return's place and what happened to the taps on it (IP.1): the app taps `return_rect` and reads `return_diag`
namespace {
struct ReturnDiag {
    std::mutex  m;
    ImRect      drawn;               // the button as last drawn, camera pixels
    bool        has_drawn = false;   // drawn since the Assembly view opened
    int         touches = 0, inside = 0, taken = 0, presses = 0, exits = 0, lock_busy = 0;
    json        last_touch;          // the last touch event in the Assembly view
    std::string frames;              // the overlay's answers since the last press: 1 asked for another frame, 0 did not
    int         frame_budget = 0;    // frames still logged after a touch
};
ReturnDiag &rdiag() { static ReturnDiag d; return d; }
} // namespace

// where render_assemble_overlay puts the button before a frame has drawn it: the window at 30 x 14 (x the UI scale) plus the
// insets, the button one window padding in, fs x 4.6 by fs x 1.7
static ImRect predicted_return_rect()
{
    const float  s   = Gizmos::get().ui_scale();
    const float  fs  = std::round(16.f * s);   // ensure_context's font size
    const float  pad = std::floor(8.f * s);    // ImGuiStyle::WindowPadding after ScaleAllSizes
    const ImVec2 p(std::floor(30.f * s + Viewport::get().inset(1)) + pad, std::floor(14.f * s + Viewport::get().inset(0)) + pad);
    return ImRect(p, ImVec2(p.x + fs * 4.6f, p.y + fs * 1.7f));
}

static json rect_points(const ImRect &r)
{
    const float k  = Viewport::get().points_scale();
    auto        r1 = [](float v) { return std::round(v * 10.f) / 10.f; };
    return {{"x", r1(r.Min.x / k)}, {"y", r1(r.Min.y / k)}, {"w", r1(r.GetWidth() / k)}, {"h", r1(r.GetHeight() / k)}};
}

static void forget_drawn_return()
{
    std::lock_guard<std::mutex> l(rdiag().m);
    rdiag().has_drawn = false;
}

// Viewport::navigator_touch, in the Assembly view: the hit test against Return, logged
void assemble_note_touch(float x, float y, int action, bool taken, const char *why)
{
    ReturnDiag &d = rdiag();
    const float k = Viewport::get().points_scale();
    char        line[320];
    {
        std::lock_guard<std::mutex> l(d.m);
        const ImRect r  = d.has_drawn ? d.drawn : predicted_return_rect();
        const bool   in = r.Contains(ImVec2(x, y));
        if (action == 0) {
            ++d.touches; d.inside += in; d.taken += taken;
            d.frames.clear();
        }
        d.last_touch   = {{"x", x / k}, {"y", y / k}, {"action", action}, {"inside", in}, {"taken", taken}, {"why", why}};
        d.frame_budget = 12;
        std::snprintf(line, sizeof line,
                      "assembly Return: touch %d at %.1f,%.1f pt (%.0f,%.0f px); Return %.0f,%.0f to %.0f,%.0f px (%s); inside %d, taken %d %s; "
                      "scale ui %.2f, px/pt %.2f",
                      action, x / k, y / k, x, y, r.Min.x, r.Min.y, r.Max.x, r.Max.y, d.has_drawn ? "drawn" : "predicted", int(in), int(taken),
                      why, Gizmos::get().ui_scale(), k);
    }
    Host::log(line);
}

// after each overlay frame: what it asked of the app's display link, for a few frames after a touch in the Assembly view
void assemble_note_frame(bool more)
{
    ReturnDiag &d = rdiag();
    char        line[160];
    {
        std::lock_guard<std::mutex> l(d.m);
        if (d.frame_budget <= 0) return;
        --d.frame_budget;
        if (d.frames.size() < 48) d.frames += more ? '1' : '0';
        std::snprintf(line, sizeof line, "assembly Return: frame %zu after the touch asks for another: %d (view %d, press pending %d)", d.frames.size(),
                      int(more), int(Plater::get().assemble_view), int(g_return_pressed));
    }
    Host::log(line);
}

static json assemble_reply()
{
    Plater     &p = Plater::get();
    ReturnDiag &d = rdiag();
    const Camera cam = Viewport::get().camera();
    std::lock_guard<std::mutex> l(d.m);
    const bool drawn = d.has_drawn && p.assemble_view;
    return {{"view", bool(p.assemble_view)},
            {"part_mode", bool(p.assemble_part_mode)},
            {"explosion", float(p.explosion_ratio)},
            {"return_rect", rect_points(drawn ? d.drawn : predicted_return_rect())},
            {"return_rect_source", drawn ? "drawn" : "predicted"},
            {"return_diag",
             {{"touches", d.touches}, {"inside", d.inside}, {"taken", d.taken}, {"presses", d.presses}, {"exits", d.exits},
              {"lock_busy", d.lock_busy}, {"last_touch", d.last_touch}, {"frames", d.frames},
              {"ui_scale", Gizmos::get().ui_scale()}, {"px_per_pt", Viewport::get().points_scale()},
              {"canvas_px", {cam.width, cam.height}}}}};
}

void render_assemble_overlay(const Camera &cam, bool dark)
{
    using namespace asmv;
    static AsmCanvas c;
    if (g_return_pressed) {   // Return: Plater::select_view_3D("3D"); the app hears it as an `assemble` event
        std::unique_lock<std::recursive_mutex> lock(Core::get().mutex, std::try_to_lock);
        if (lock.owns_lock()) {
            g_return_pressed = false;
            {
                std::lock_guard<std::mutex> dl(rdiag().m);
                ++rdiag().exits;
                rdiag().has_drawn = false;
            }
            Host::log("assembly Return: leaving the Assembly view");
            Viewport::get().set_assemble(false);
            Plater &p = Plater::get();
            Host::event("assemble", {{"view", false}, {"part_mode", bool(p.assemble_part_mode)}, {"explosion", float(p.explosion_ratio)}});
            imgui_wrapper().set_requires_extra_frame();   // the 3D view's first frame
            return;
        }
        imgui_wrapper().set_requires_extra_frame();   // the lock is busy: try again on the next frame
        std::lock_guard<std::mutex> dl(rdiag().m);
        if (rdiag().lock_busy++ % 30 == 0) Host::log("assembly Return: the engine lock is busy, trying again next frame");
    }
    ImGuiWrapper::on_change_color_mode(dark);
    c.size  = {cam.width, cam.height};
    c.scale = Gizmos::get().ui_scale();   // GLCanvas3D::get_scale: the display density
    c.inset_l = Viewport::get().inset(1);
    c.inset_b = Viewport::get().inset(2);
    c.inset_r = Viewport::get().inset(3);
    // the selection box of the parts as shown (exploded)
    c.m_selection.box = Viewport::get().selection_box();
    c.m_explosion_ratio = g_explosion_ratio = Plater::get().explosion_ratio;
    c._render_assemble_control();
    c._render_assemble_info();
    // GLCanvas3D::_render_return_toolbar: "Return" at the top left, a rounded button in the toolbar colours
    {
        const float fs = ImGui::GetFontSize();
        const ImVec4 fg = dark ? ImVec4(1.f, 1.f, 1.f, 0.88f) : ImVec4(50 / 255.f, 58 / 255.f, 61 / 255.f, 1.f);
        const ImVec4 bg = dark ? ImVec4(57 / 255.f, 60 / 255.f, 66 / 255.f, 1.f) : ImVec4(250 / 255.f, 250 / 255.f, 250 / 255.f, 1.f);   // COL_TOOLBAR_BG(_DARK)
        ImGui::SetNextWindowPos(ImVec2(30.f * c.scale + c.inset_l, 14.f * c.scale + Viewport::get().inset(0)), ImGuiCond_Always);   // below the app's bar
        ImGui::PushStyleVar(ImGuiStyleVar_FrameRounding, 18.f * c.scale);
        ImGui::PushStyleColor(ImGuiCol_Button, bg);
        ImGui::PushStyleColor(ImGuiCol_ButtonHovered, bg);
        ImGui::PushStyleColor(ImGuiCol_ButtonActive, bg);
        ImGui::PushStyleColor(ImGuiCol_WindowBg, ImVec4(0.f, 0.f, 0.f, 0.f));
        ImGui::PushStyleColor(ImGuiCol_Text, fg);
        ImGui::Begin(_u8L("Assembly Return").c_str(), nullptr, ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoBackground |
                                                         ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoCollapse |
                                                         ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoSavedSettings);
        // the button fires on the lift; the press is acted on at the start of the next frame, so ask for one (an app that
        // draws only while drawFrame says YES would otherwise never act on it)
        const bool pressed = ImGui::Button(("< " + _u8L("Return")).c_str(), ImVec2(fs * 4.6f, fs * 1.7f));
        {
            std::lock_guard<std::mutex> dl(rdiag().m);
            rdiag().drawn     = ImRect(ImGui::GetItemRectMin(), ImGui::GetItemRectMax());
            rdiag().has_drawn = true;
            rdiag().presses += pressed;
        }
        if (pressed) {
            Host::log("assembly Return: pressed (acted on next frame)");
            g_return_pressed = true;
            imgui_wrapper().set_requires_extra_frame();
        }
        ImGui::End();
        ImGui::PopStyleColor(5);
        ImGui::PopStyleVar();
    }
    if (g_explosion_ratio != Plater::get().explosion_ratio) {
        Plater::get().explosion_ratio = g_explosion_ratio;
        Viewport::get().reload();
    }
}

static json assemble_set(const json &a)
{
    Plater &p = Plater::get();
    if (a.contains("view")) {
        // Plater::priv::select_view_3D: the gizmos close when the view changes (reset_all_states)
        if (a.at("view").get<bool>() != bool(p.assemble_view)) forget_drawn_return();
        Viewport::get().set_assemble(a.at("view").get<bool>());
    }
    if (a.contains("part_mode")) p.assemble_part_mode = a.at("part_mode").get<bool>();
    return assemble_reply();
}

// Plater::priv::has_assemble_view (upstream): an instance placed in the Assembly view, or an object of several parts
struct PlaterPriv { bool has_assemble_view() const; };
#include "slic3r/GUI/HasAssembleView.inc"
static json assemble_available(const json &) { return PlaterPriv().has_assemble_view(); }

static Commands reg({
    {"assemble.set", assemble_set},
    {"assemble.available", assemble_available},
    {"assemble.state", [](const json &) { return assemble_reply(); }},
});

} // namespace orca
