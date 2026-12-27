// T72: the Design tool's sketch tool on our 3D view. The desktop's DesignSketchTool.cpp is compiled as it is; this file
// gives it a canvas, a camera, GL and a mouse (the stand-ins in shim/ and cadshim/), does what DesignCanvas and the
// sketch part of DesignPanel do around it, and tells the app its state ("cad.sketch", "cad.changed", "cad.notice").
//
// The tool measures its tolerances, handles and lines in screen pixels. Here it runs in the app's points, so a handle is
// as large under a finger as the desktop's is under a mouse, whatever the screen's scale.
#include <cstring>
#include <functional>
#include <string>
#include <wx/gdicmn.h>
#define private public   // the app draws the value field itself: its text, title and place
#include "slic3r/GUI/CAD/SketchInlineEditor.hpp"
#undef private
#include "CadDesign.hpp"
#include "CadView.hpp"
#include "Gizmos.hpp"
#include "Host.hpp"
#include "ImGuiOverlay.hpp"
#include "Plater.hpp"
#include "Viewport.hpp"
#include "libslic3r/CAD/GeometryEngine.hpp"
#include "libslic3r/CAD/SketchImport.hpp"
#include "libslic3r/CAD/ThreadStandards.hpp"
#include "libslic3r/Geometry.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/Tesselate.hpp"
#include "libslic3r/TriangleMesh.hpp"
#include "slic3r/GUI/CAD/DesignOffer.hpp"
#include "slic3r/GUI/CAD/DesignSketchTool.hpp"
#include "slic3r/GUI/Camera.hpp"
#include "slic3r/GUI/GLCanvas3D.hpp"
#include "slic3r/GUI/GLShader.hpp"
#include "slic3r/GUI/GUI_App.hpp"
#include "slic3r/GUI/I18N.hpp"
#include "slic3r/GUI/ImGuiWrapper.hpp"
#include "slic3r/GUI/Plater.hpp"
#include <glad/gl.h>
#include <imgui/imgui.h>
#include <atomic>
#include <cmath>
#include <map>
#include <memory>

namespace {
orca::Camera         s_cam;            // the 3D view's camera, as of the last sync()
double               s_k = 1;          // its pixels per point
Slic3r::GUI::Camera  s_camera;         // the same as the tool reads it, in points
orca::GizmoDrawList *s_out = nullptr;  // where the tool draws

void sync_camera()
{
    s_cam = orca::Viewport::get().camera();
    s_k   = std::max(0.1f, orca::Viewport::get().points_scale());
    s_camera.set(s_cam);
}
} // namespace

orca::cadgl::State &orca::cadgl::state() { static State s; return s; }

// ---- the stand-ins' other halves ----
namespace Slic3r { namespace GUI {

void Camera::set(const orca::Camera &c)
{
    m_type     = c.ortho ? EType::Ortho : EType::Perspective;
    m_viewport = {{0, 0, std::max(1, int(std::lround(c.width / s_k))), std::max(1, int(std::lround(c.height / s_k)))}};
    m_view.matrix()       = c.view();
    m_projection.matrix() = c.projection(c.near_z(), c.distance * 4 + 2000);
    m_zoom     = m_viewport[3] / (2 * c.distance * std::tan(c.fov * M_PI / 360));
    m_position = c.eye();
    m_target   = c.target;
}

const Camera &Plater::get_camera() const { return s_camera; }
Plater::BedOutline Plater::build_volume() const { return {orca::Plater::get().bed_box()}; }

Linef3 GLCanvas3D::mouse_ray(const Point &pos)
{
    Vec3d o, d;
    s_cam.ray(pos.x() * s_k, pos.y() * s_k, o, d);
    d.normalize();
    const double reach = s_cam.distance * 4 + 2000;
    if (s_cam.ortho) o -= d * reach;   // our orthographic rays start in the eye's plane, inside a body near the eye
    return Linef3(o, o + d * 2 * reach);
}
float GLCanvas3D::get_scale() const { return 1.f; }
void  GLCanvas3D::set_as_dirty() { orca::Viewport::get().request_redraw(); }
void  GLCanvas3D::zoom_to_volumes() { orca::Viewport::get().zoom_to("all", false); }

std::vector<unsigned int> GLSelectionRectangle::contains(const std::vector<Vec3d> &points) const
{
    std::vector<unsigned int> out;
    const Eigen::Matrix4d m = s_camera.get_projection_matrix().matrix() * s_camera.get_view_matrix().matrix();
    const auto           &v = s_camera.get_viewport();
    const Vec2d lo = m_start.cwiseMin(m_end), hi = m_start.cwiseMax(m_end);
    for (size_t i = 0; i < points.size(); ++i) {
        const Eigen::Vector4d p = m * Eigen::Vector4d(points[i].x(), points[i].y(), points[i].z(), 1);
        if (p.w() <= 0) continue;
        const Vec2d s((p.x() / p.w() + 1) / 2 * v[2], (1 - p.y() / p.w()) / 2 * v[3]);
        if ((s.array() >= lo.array()).all() && (s.array() <= hi.array()).all()) out.push_back(unsigned(i));
    }
    return out;
}

void GLSelectionRectangle::render(const GLCanvas3D &)
{
    if (m_state == EState::Off || !s_out) return;
    const auto &v = s_camera.get_viewport();
    const Vec2d lo = m_start.cwiseMin(m_end), hi = m_start.cwiseMax(m_end);
    const std::array<float, 4> c = m_state == EState::Select ? std::array<float, 4>{{0.3f, 0.3f, 1.f, 1.f}} : std::array<float, 4>{{1.f, 0.3f, 0.3f, 1.f}};
    auto &it   = s_out->add(orca::GizmoDrawList::Ndc, c);
    auto  quad = [&](double x0, double y0, double x1, double y1) {
        auto at = [&](double x, double y) { return Vec3f(float(x / v[2] * 2 - 1), float(1 - y / v[3] * 2), 0.f); };
        for (const Vec3f &p : {at(x0, y0), at(x1, y0), at(x1, y1), at(x0, y0), at(x1, y1), at(x0, y1)}) it.pts.push_back(p);
    };
    const double w = 0.75;
    quad(lo.x() - w, lo.y() - w, hi.x() + w, lo.y() + w); quad(lo.x() - w, hi.y() - w, hi.x() + w, hi.y() + w);
    quad(lo.x() - w, lo.y() - w, lo.x() + w, hi.y() + w); quad(hi.x() - w, lo.y() - w, hi.x() + w, hi.y() + w);
}

ImGuiWrapper    *GUI_App::imgui() { static ImGuiWrapper w; return &w; }
GLShaderProgram *GUI_App::get_shader(const std::string &) { static GLShaderProgram s; return &s; }

void ImGuiWrapper::push_common_window_style(float) { orca::ImGuiWrapper::push_common_window_style(orca::Gizmos::get().ui_scale()); }
void ImGuiWrapper::pop_common_window_style() { orca::ImGuiWrapper::pop_common_window_style(); }
unsigned ImGuiWrapper::to_ImU32(const ColorRGBA &c) { return ImGui::ColorConvertFloat4ToU32(ImVec4(c.r(), c.g(), c.b(), c.a())); }
void ImGuiWrapper::set_next_window_pos(float x, float y, int flag, float px, float py)
{
    orca::imgui_wrapper().set_next_window_pos(float(x * s_k), float(y * s_k), flag, px, py);
}
void ImGuiWrapper::set_next_window_bg_alpha(float alpha) { ImGui::SetNextWindowBgAlpha(alpha); }
bool ImGuiWrapper::begin(const std::string &name, int flags) { return orca::imgui_wrapper().begin(name, flags); }
void ImGuiWrapper::end() { orca::imgui_wrapper().end(); }
void ImGuiWrapper::text(const std::string &label) { orca::ImGuiWrapper::text(label); }

// ---- the value field: the desktop's, drawn by the app ----
namespace {
std::string fmt_value(double v, int digits = 3)
{
    char buf[64];
    std::snprintf(buf, sizeof(buf), "%.*f", digits, v);
    std::string s(buf);
    for (char &c : s) if (c == ',') c = '.';
    if (s.find('.') != std::string::npos) {
        while (!s.empty() && s.back() == '0') s.pop_back();
        if (!s.empty() && s.back() == '.') s.pop_back();
    }
    return s == "-0" ? "0" : s;
}
void ux_trace(const char *, const std::string &, const std::string &) {}
} // namespace
#include "slic3r/GUI/SketchInlineEdit.inc"
bool SketchInlineEditor::render(ImGuiWrapper &, float) { return m_open; }
void SketchInlineEditor::bring_to_front() {}
}} // namespace Slic3r::GUI

namespace Slic3r { namespace GUI {
void GLModel::render()
{
    if (!s_out || m_geometry.indices.empty()) return;
    const ColorRGBA &g = m_geometry.color;
    const std::array<float, 4> c{{g.r(), g.g(), g.b(), g.a()}};
    const bool depth = orca::cadgl::state().depth, write = orca::cadgl::state().depth_write;
    auto *it = s_out->items.empty() ? nullptr : &s_out->items.back();
    if (!it || it->kind != orca::GizmoDrawList::Triangles || it->color != c || it->depth != depth || it->depth_write != write) {
        it = &s_out->add(orca::GizmoDrawList::Triangles, c);
        it->depth = depth;
        it->depth_write = write;
    }
    it->pts.reserve(it->pts.size() + m_geometry.indices.size());
    for (unsigned i : m_geometry.indices) it->pts.push_back(m_geometry.vertices[i]);
}
}} // namespace Slic3r::GUI

// ---- DesignCanvas and the sketch part of DesignPanel ----
namespace Slic3r { namespace GUI { namespace {

using cad::json;
using Mode  = DesignSketchTool::Mode;
using Touch = orca::cad_view::Touch;

const char *const kModes[] = {"select", "dimension", "polyline", "line", "corner_rect", "center_rect", "oblique_rect", "rounded_rect",
    "center_circle", "two_point_circle", "point", "three_point_circle", "three_point_arc", "tangent_arc", "center_arc", "slot", "arc_slot",
    "polygon", "ellipse", "ellipse_arc", "bspline", "fillet", "chamfer", "offset", "mirror", "trim", "extend", "move", "rotate", "scale",
    "array", "polar_array", "transform_art", "constrain"};
const char *const kConstraints[] = {"fix", "coincident", "horizontal", "vertical", "distance", "lock_x", "lock_y", "equal_length", "parallel",
    "perpendicular", "concentric", "tangent", "midpoint", "symmetric", "angle", "radius", "diameter", "point_on_line", "point_on_object",
    "equal_radius", "collinear", "distance_x", "distance_y", "symmetric_about_y", "symmetric_about_x"};
static_assert(int(Mode::Constrain) + 1 == int(std::size(kModes)), "one name for each sketch mode");
static_assert(int(SketchConstraintType::SymmetricAboutX) + 1 == int(std::size(kConstraints)), "one name for each constraint");

template<size_t N> int named(const json &v, const char *const (&names)[N], const char *what)
{
    if (v.is_number_integer() && v.get<int>() >= 0 && v.get<int>() < int(N)) return v.get<int>();
    if (v.is_string())
        for (size_t i = 0; i < N; ++i) if (v.get<std::string>() == names[i]) return int(i);
    throw std::runtime_error(std::string("unknown ") + what);
}

// The modes where a touch places a point: it lands when the finger lifts, so it can be aimed.
bool draws(Mode m) { return m >= Mode::Polyline && m <= Mode::BSpline; }
bool places(Mode m) { return draws(m) || m == Mode::Trim || m == Mode::Extend; }

std::string reject_text(ConstraintReject r, SketchConstraintType t)
{
    using T = SketchConstraintType;
    switch (r) {
    case ConstraintReject::NeedOneEntity:       return _u8L("Pick an entity first");
    case ConstraintReject::NeedTwoEntities:     return _u8L("Pick two entities first");
    case ConstraintReject::NeedALine:           return _u8L("Horizontal and Vertical apply to a line");
    case ConstraintReject::NeedTwoLines:        return t == T::Angle ? _u8L("Angle applies between two lines") : t == T::Collinear ? _u8L("Collinear needs two lines") :
                                                       _u8L("Parallel, perpendicular and equal length apply to two lines");
    case ConstraintReject::NeedTwoRounds:       return t == T::EqualRadius ? _u8L("Equal radius needs two circles or arcs") : _u8L("Concentric needs two circles or arcs");
    case ConstraintReject::NeedTangentPair:     return _u8L("Tangent needs a line and a circle/arc, or two circles/arcs");
    case ConstraintReject::NeedJoinablePoints:  return _u8L("This constraint needs two entities with a point to join");
    case ConstraintReject::NeedMeasurablePoints:return _u8L("This dimension needs two entities with a point to measure between");
    case ConstraintReject::NeedPointAndLine:    return _u8L("Midpoint needs a point and a line");
    case ConstraintReject::NeedTwoPointsOrLines:return t == T::Symmetric ? _u8L("Symmetric needs two points or two lines + an axis") : _u8L("Symmetric needs two points or two lines");
    case ConstraintReject::NeedAxisLine:        return _u8L("Symmetric: pick two entities, then an axis line");
    case ConstraintReject::NeedRound:           return _u8L("Radius/Diameter needs a circle or arc");
    case ConstraintReject::Unsupported:         return _u8L("Unsupported constraint");
    default:                                    return {};
    }
}

struct SketchView
{
    DesignSketchTool      tool;
    SketchInlineEditor    editor;
    GLCanvas3D            canvas;
    std::atomic<bool>     open{false};
    std::atomic<unsigned> revision{1};

    // what the panel keeps
    bool choosing_plane{false}, show_origin{false}, construction{false}, show_bed{true}, show_axes{false};
    int  edit_index{-1};            // the sketch being edited, -1 a new one
    int  highlight{-1};             // the tree's selection: its faces are lit
    int  sel_body{-1}, sel_face{-1}, sel_edge{-1};
    bool sel_vertex{false};
    std::vector<int> sel_edges;
    int  loop_feature{-1}, loop_region{-1}, loop_entity{-1};
    int  ref_plane{-1};             // the picked reference plane
    int  sel_constraint{-1};
    int  step{0}, picks{0}, dof{0};
    bool ok{true}, has_constraints{false};
    double metric_length{0}, metric_angle{0};
    bool   metric_locked{false};
    std::string readout, status;

    // the bodies as the 3D view draws them
    std::vector<std::shared_ptr<const TriangleMesh>> meshes;
    TriangleMesh                                     pick_mesh;
    std::vector<bool>                                visible;
    std::vector<std::pair<int, int>>                 lit;

    bool changed{true}, scene_changed{false};
    json last;

    // the model tool whose card is open (CadTools.inc)
    struct ModelTool
    {
        bool        on{false}, ok{false}, hide{false}, due{false}, dragging{false};
        int         index{-1};                  // the feature being edited, -1 a new one
        CadFeature  f;                          // the card's fields: the candidate
        std::string status;
        std::shared_ptr<const TriangleMesh> ghost;
        int         slot{0};                    // Boolean: the operand the next tap fills
        std::string arm;                        // Plane: "face2" or "edge2" while the second reference is asked for
        bool        bounded{false};             // Hole: on a face, with its extent
        double      bounds[4]{0, 0, 0, 0};
        int         posed{-1};                  // Transform and Move: the body that shows the move, and where it was
        Transform3d base{Transform3d::Identity()};
        int         move{-1};                   // Move body: placed without a feature
    } mt;
    bool posted{false};
    json tool_last{{"on", false}};
    bool tool_busy() const { return mt.on || mt.move >= 0; }
    void tool_defaults(CadFeature &f);
    void hole_on(CadFeature &f, int body, int face);
    void tool_open(CadFeatureType type, int index);
    void tool_close();
    void tool_pose();
    Transform3d tool_undo() const;
    void tool_preview();
    void tool_touched();
    void tool_gizmo();
    void tool_hooks();
    void tool_pick(int level, int body, int face, int edge);
    void tool_plane(int base);
    void move_open(int body);
    bool tool_confirm();
    json tool_json();
    void pose_mesh(int body);

    // CadArt.inc
    struct Art { int feature{-1}; bool fresh{false}; } art;   // the text or drawing being placed
    void art_open(int index);
    void art_insert(const ImportRegions &regions, const std::string &name);
    void art_text(const json &a, json &out);
    void art_svg(const std::string &path);
    void art_gizmo();
    void art_show();
    void art_close(bool keep);
    json art_json();
    bool tool_sketch(int f);
    void place_on_face();
    void section(const json &a);
    json section_json();
    BoundingBoxf3 bodies_box();

    struct { bool down{false}, taken{false}, moved{false}, placed{false}; int x{0}, y{0}; } gesture;

    SketchView();
    void feed();
    void sync_sketches();
    void sync_planes();
    void sync_datums();
    void publish();
    json state();
    OfferSel offer();
    void notice(const std::string &text, bool error);
    void say(const std::string &text) { status = text; changed = true; }

    void commit(const std::vector<SketchEntity> &ents, const std::vector<SketchEntityConstraintDef> &cons, const SketchPlane &plane);
    bool plane_target(SketchPlane &plane);
    void start_on(const SketchPlane &plane);
    void edit(int index);
    void look_at(const SketchPlane &plane);
    void constrain(SketchConstraintType type);
    void drop_picks();
    bool touch(Touch kind, double px, double py, int mods);
};

SketchView &view() { static SketchView *v = new SketchView; return *v; }

void SketchView::notice(const std::string &text, bool error)
{
    if (!text.empty()) orca::Host::event("cad.notice", {{"text", text}, {"error", error}});
}

void SketchView::drop_picks()
{
    sel_body = sel_face = sel_edge = -1; sel_vertex = false; sel_edges.clear();
    loop_feature = loop_region = loop_entity = -1;
    ref_plane = -1;
    tool.clear_solid_selection();
    tool.clear_display_pick();
    changed = true;
}

SketchView::SketchView()
{
    auto touched = [this] { changed = true; orca::Viewport::get().request_redraw(); };
    tool.inline_editor   = &editor;
    tool_hooks();
    editor.request_frame = touched;
    tool.on_inline_edit  = [this, touched](wxPoint px, double current, const std::string &title, std::function<void(double)> commit, std::function<void()> cancel) {
        tool.set_inline_busy(true);
        editor.open(px, current, title,
            [this, touched, commit](double v) {
                tool.set_inline_busy(false);
                if (commit) commit(v);
                if (editor.is_open()) tool.set_inline_busy(true);   // refused: the field came back
                touched();
            },
            [this, touched, cancel] { tool.set_inline_busy(false); if (cancel) cancel(); touched(); });
        touched();
    };
    tool.on_inline_dismiss = [this, touched] { editor.cancel(); touched(); };
    tool.on_inline_commit  = [this, touched] { editor.commit(); touched(); };
    tool.on_readout        = [this, touched](std::string s) { if (readout != s) { readout = s; touched(); } };
    tool.on_notice         = [this](const std::string &msg, bool error) { notice(msg, error); };
    tool.on_cursor_metrics = [this](double l, double a, bool locked) { metric_length = l; metric_angle = a; metric_locked = locked; changed = true; };
    tool.on_segment_drawn  = [this](double l, double a) { metric_length = l; metric_angle = a; changed = true; };
    tool.on_step_changed   = [this](Mode, int s, int n) { step = s; picks = n; changed = true; };
    tool.on_selection_changed    = [this](int) { changed = true; };
    tool.on_constraints_changed  = [this] { sel_constraint = -1; changed = true; };
    tool.on_constraint_selected  = [this](int i) { sel_constraint = i; changed = true; };
    tool.on_solve_state          = [this](int d, bool solved, bool any) { dof = d; ok = solved; has_constraints = any; changed = true; };
    tool.on_commit_entities      = [this](const std::vector<SketchEntity> &e, const std::vector<SketchEntityConstraintDef> &c, const SketchPlane &p) { commit(e, c, p); };
    tool.on_commit               = [this](const SketchProfile &prof, const SketchPlane &plane) {
        CadDocument &doc = design().m_doc;
        doc.checkpoint();
        doc.add_sketch_profile(prof, plane, "Sketch " + std::to_string(doc.features.size() + 1));
        doc.recompute();
        design().after_edit();
    };
    tool.on_solid_selection_changed = [this](int level, int body, int face, int edge) {
        const bool any = level >= 1;
        sel_body   = any ? body : -1;
        sel_face   = level == 2 ? face : -1;
        sel_edge   = level == 3 ? edge : -1;
        sel_vertex = level == 4;
        sel_edges  = level == 3 ? tool.selected_edges() : std::vector<int>{};
        changed    = true;
        if (!any) return;
        loop_feature = loop_region = loop_entity = -1;
        ref_plane    = -1;
        if (choosing_plane) {
            SketchPlane plane;
            if (plane_target(plane)) start_on(plane);
            else notice(_u8L("That face is not flat. Tap a flat face or a reference plane."), true);
        }
        tool_pick(level, body, face, edge);
    };
    tool.on_empty_pick = [this] { if (!tool_busy()) drop_picks(); };
    tool.on_display_sketch_selected  = [this](int f, int r, int e) { if (mt.on && tool_sketch(f)) return; loop_feature = f; loop_region = r; loop_entity = e; sel_body = sel_face = sel_edge = -1; changed = true; };
    tool.on_display_sketch_activated = [this](int f) { if (!tool_busy()) edit(f); };
    tool.on_datum_base_picked = [this](int base) {
        ref_plane = base;
        changed   = true;
        SketchPlane plane;
        if (choosing_plane && plane_target(plane)) start_on(plane);
        else tool_plane(base);
    };
    tool.selected_base    = [this] { return ref_plane; };
    // a closed region tapped in the live sketch: the desktop finishes the sketch and opens Extrude on it
    tool.on_face_selected = [this](int region) {
        const int was = edit_index;
        tool.finish();
        const int f = was >= 0 ? was : int(design().m_doc.features.size()) - 1;
        loop_feature = f; loop_region = region; loop_entity = -1;
        tool.set_display_pick(f, region);
        changed = true;
        orca::Host::event("cad.tool.open", {{"type", "Extrude"}, {"sketch_ref", f}, {"region", region}});
    };
    tool.on_exit = [this] { tool.cancel(); edit_index = -1; changed = true; };
    tool.on_exit_refused = [this] { notice(_u8L("Sketch kept. Use Finish to keep it in the design, or Cancel to discard it."), false); };
}

// ---- what the tool shows of the document ----
void SketchView::sync_sketches()   // DesignPanel::sync_sketch_display
{
    const CadDocument &doc = design().m_doc;
    const int n = int(doc.features.size());
    std::vector<bool> consumed(n, false);
    std::vector<std::vector<SketchEntity>> loops;
    for (const CadFeature &f : doc.features) {
        if (f.type != CadFeatureType::Extrude || !f.enabled) continue;
        if (f.sketch_ref >= 0 && f.sketch_ref < n)        consumed[f.sketch_ref] = true;
        else if (f.sketch_ref < 0 && !f.entities.empty()) loops.push_back(f.entities);
    }
    auto same_loop = [](const std::vector<SketchEntity> &a, const std::vector<SketchEntity> &b) {
        if (a.size() != b.size() || a.empty()) return false;
        auto eq = [](const Vec2d &u, const Vec2d &v) { return (u - v).squaredNorm() < 1e-10; };
        for (size_t k = 0; k < a.size(); ++k)
            if (a[k].type != b[k].type || !eq(a[k].p0, b[k].p0) || !eq(a[k].p1, b[k].p1) || !eq(a[k].center, b[k].center) || std::abs(a[k].radius - b[k].radius) > 1e-7)
                return false;
        return true;
    };
    std::vector<DesignSketchTool::DisplaySketch> ds;
    for (int i = 0; i < n; ++i) {
        const CadFeature &f = doc.features[i];
        if (f.type != CadFeatureType::Sketch || consumed[i] || !f.enabled || (tool.is_active() && i == edit_index)) continue;
        std::vector<SketchEntity> shown;
        if (!f.entities.empty()) {
            std::vector<char> drop(f.entities.size(), 0);
            if (!loops.empty())
                for (const std::vector<int> &loop : tool.region_entity_indices_with_holes(f.entities)) {
                    std::vector<SketchEntity> es;
                    for (int e : loop) if (e >= 0 && e < int(f.entities.size())) es.push_back(f.entities[e]);
                    if (std::any_of(loops.begin(), loops.end(), [&](const auto &l) { return same_loop(es, l); }))
                        for (int e : loop) if (e >= 0 && e < int(drop.size())) drop[e] = 1;
                }
            for (size_t e = 0; e < f.entities.size(); ++e) if (!drop[e]) shown.push_back(f.entities[e]);
        } else {
            for (const auto &region : transform_regions(f.imported_regions, f.import_offset, f.import_scale_x, f.import_scale_y))
                for (const auto &contour : region)
                    for (size_t k = 0; k < contour.size(); ++k) {
                        SketchEntity e;
                        e.type = SketchEntity::Type::Line;
                        e.p0   = contour[k];
                        e.p1   = contour[(k + 1) % contour.size()];
                        shown.push_back(e);
                    }
        }
        if (!shown.empty()) ds.push_back({std::move(shown), f.plane, i});
    }
    tool.set_display_sketches(std::move(ds));
}

void SketchView::sync_datums()   // refresh_datum_planes, refresh_mate_connectors
{
    const CadDocument       &doc = design().m_doc;
    std::vector<SketchPlane> planes;
    std::vector<Vec2d>       sizes;
    for (const auto &d : doc.resolve_datum_planes()) planes.push_back(d.second);
    for (const CadFeature &f : doc.features)
        if (f.type == CadFeatureType::Plane && f.enabled) sizes.emplace_back(f.plane_u_size, f.plane_v_size);
    tool.set_datum_planes(std::move(planes), std::move(sizes));

    // what a connector does in a mate: 1 fixed, 2 driven; the open Mate card wins over the committed one
    std::map<int, int>               role;
    std::vector<std::pair<int, int>> pairs;
    auto mate = [&](const CadFeature &f) {
        if (f.mate_cs_a >= 0) role[f.mate_cs_a] = 1;
        if (f.mate_cs_b >= 0) role[f.mate_cs_b] = 2;
        if (f.mate_cs_a >= 0 && f.mate_cs_b >= 0 && f.mate_cs_a != f.mate_cs_b) pairs.emplace_back(f.mate_cs_a, f.mate_cs_b);
    };
    const bool card = mt.on && mt.f.type == CadFeatureType::Mate;
    for (int i = 0; i < int(doc.features.size()); ++i)
        if (doc.features[i].type == CadFeatureType::Mate && doc.features[i].enabled && !(card && mt.index == i)) mate(doc.features[i]);
    if (card) mate(mt.f);

    std::vector<DesignSketchTool::MateConnectorGlyph> glyphs;
    std::map<int, Vec3d> origin;
    const auto frames = doc.resolve_datum_coordsys();
    size_t     k      = 0;
    for (int i = 0; i < int(doc.features.size()) && k < frames.size(); ++i) {
        const CadFeature &f = doc.features[i];
        if (f.type != CadFeatureType::CoordSys || !f.enabled) continue;
        const auto &fr = frames[k++];
        if (!fr.error.empty()) continue;   // unresolved: nothing, never a guess
        DesignSketchTool::MateConnectorGlyph g;
        g.origin = fr.origin; g.x = fr.x; g.y = fr.y;
        g.role   = role.count(i) ? role[i] : 0;
        g.roll_undefined = f.coordsys_type == CoordSysType::FaceAndDirection && f.coordsys_edge < 0;
        origin[i] = g.origin;
        glyphs.push_back(g);
    }
    std::vector<std::pair<Vec3d, Vec3d>> links;
    for (const auto &p : pairs)
        if (origin.count(p.first) && origin.count(p.second)) links.emplace_back(origin[p.first], origin[p.second]);
    tool.set_mate_connectors(std::move(glyphs));
    tool.set_mate_links(std::move(links));
}

void SketchView::sync_planes()   // update_reference_planes
{
    sync_datums();
    const bool wanted = mt.on && (mt.f.type == CadFeatureType::Plane || mt.f.type == CadFeatureType::Mirror);
    if (!show_origin && !choosing_plane && !wanted) { tool.clear_base_pick(); return; }
    const CadDocument &doc = design().m_doc;
    std::vector<SketchPlane> planes{SketchPlane::XY(), SketchPlane::XZ(), SketchPlane::YZ()};
    std::vector<std::string> labels{"XY", "XZ", "YZ"};
    for (SketchPlane &p : planes) p.origin += doc.modeling_origin;
    if (choosing_plane)
        for (const auto &d : doc.resolve_datum_planes()) { labels.push_back(d.first); planes.push_back(d.second); }
    std::vector<int> bases;
    for (size_t i = 0; i < planes.size(); ++i) bases.push_back(int(i));
    tool.set_base_pick(planes, bases, labels);
}

void SketchView::feed()   // feed_bodies, rebuild_disp_meshes
{
    DesignPanel &p = design();
    const CadDocument &doc = p.m_doc;
    const auto &src = doc.display_body_meshes;
    const bool moved = std::any_of(p.m_body_xform.begin(), p.m_body_xform.end(), [](const Transform3d &t) { return !t.isApprox(Transform3d::Identity()); });
    meshes.clear();
    pick_mesh = moved ? TriangleMesh() : doc.display_mesh;
    visible.assign(src.size(), true);
    for (size_t b = 0; b < src.size(); ++b) {
        TriangleMesh m = src[b];
        if (b < p.m_body_xform.size()) m.transform(p.m_body_xform[b]);
        if (moved) pick_mesh.merge(m);
        meshes.push_back(std::make_shared<const TriangleMesh>(std::move(m)));
        if (p.m_hidden.count(int(b))) visible[b] = false;
    }
    p.m_body_xform.resize(doc.bodies.size(), Transform3d::Identity());
    tool.set_solid_pick(&doc.bodies, &pick_mesh, &doc.display_tri_face, &doc.display_tri_body, &visible, &p.m_body_xform);
    sel_body = sel_face = sel_edge = -1; sel_vertex = false; sel_edges.clear();
    if (highlight >= int(doc.features.size())) highlight = -1;
    tool.set_highlight_faces(highlight >= 0 && !tool.is_active() ? doc.faces_made_by(highlight) : std::vector<std::pair<int, int>>{});
    lit = tool.selected_faces();
    if (loop_feature >= int(doc.features.size())) loop_feature = loop_region = loop_entity = -1;
    sync_sketches();
    sync_planes();
    ++revision;
    changed = true;
    orca::Viewport::get().request_redraw();
}

void SketchView::pose_mesh(int b)   // one body moved, not changed
{
    const auto &src = design().m_doc.display_body_meshes;
    if (b < 0 || b >= int(src.size()) || b >= int(meshes.size())) return;
    TriangleMesh m = src[b];
    m.transform(design().m_body_xform[b]);
    meshes[b] = std::make_shared<const TriangleMesh>(std::move(m));
}

// ---- sketch sessions ----
void SketchView::look_at(const SketchPlane &plane)
{
    orca::Camera c = orca::Viewport::get().camera();
    Eigen::Matrix3d r;
    r.row(0) = plane.x_axis.normalized();
    r.row(1) = plane.y_axis.normalized();
    r.row(2) = plane.x_axis.cross(plane.y_axis).normalized();   // not `normal`: XZ's points the other way
    c.set_rotation(r);
    c.target = plane.origin;
    orca::Viewport::get().set_camera(c);
    sync_camera();
}

bool SketchView::plane_target(SketchPlane &plane)
{
    const CadDocument &doc = design().m_doc;
    if (sel_body >= 0 && sel_face >= 0 && doc.plane_of_face(sel_body, sel_face, plane)) return true;
    if (ref_plane < 0) return false;
    if (ref_plane >= 3) {
        const auto datums = doc.resolve_datum_planes();
        if (ref_plane - 3 >= int(datums.size())) return false;
        plane = datums[ref_plane - 3].second;
        return true;
    }
    plane = ref_plane == 1 ? SketchPlane::XZ() : ref_plane == 2 ? SketchPlane::YZ() : SketchPlane::XY();
    plane.origin += doc.modeling_origin;
    return true;
}

void SketchView::start_on(const SketchPlane &plane)
{
    choosing_plane = construction = false;
    edit_index     = -1;
    drop_picks();
    tool.begin(plane, Mode::Select);
    tool.set_construction(false);
    feed();
    look_at(plane);
}

void SketchView::edit(int index)
{
    const CadDocument &doc = design().m_doc;
    if (index < 0 || index >= int(doc.features.size()) || doc.features[index].type != CadFeatureType::Sketch) return;
    if (tool.is_active() || tool_busy()) throw std::runtime_error(_u8L("Finish or cancel what is open first"));
    const CadFeature f = doc.features[index];
    if (f.entities.empty()) throw std::runtime_error(_u8L("This sketch is imported art: change its size and place instead"));
    choosing_plane = construction = false;
    drop_picks();
    edit_index = index;
    tool.begin_edit(f.entities, f.entity_constraints, f.plane);
    feed();
    look_at(f.plane);
}

void SketchView::commit(const std::vector<SketchEntity> &ents, const std::vector<SketchEntityConstraintDef> &cons, const SketchPlane &plane)
{
    CadDocument &doc = design().m_doc;
    const int i = edit_index;
    edit_index  = -1;
    changed     = true;
    if (ents.empty()) { notice(_u8L("Sketch empty: nothing was added to the design"), true); feed(); return; }
    doc.checkpoint();
    int sketch = i;
    if (i >= 0 && i < int(doc.features.size()) && doc.features[i].type == CadFeatureType::Sketch) {
        CadFeature f         = doc.features[i];
        f.entities           = ents;
        f.entity_constraints = cons;
        f.plane              = plane;
        if (!doc.replace_feature(i, f)) { const std::string why = doc.error; doc.abandon_checkpoint(); notice(format(_u8L("Edit rejected: %s"), why), true); feed(); return; }
    } else
        sketch = doc.add_sketch_entities(ents, plane, "Sketch " + std::to_string(doc.features.size() + 1), cons);
    if (!cons.empty()) doc.solve_sketch_feature(sketch);
    if (!doc.recompute()) notice(format(_u8L("The model could not be rebuilt: %s"), doc.error), true);
    design().after_edit();   // and feeds the view
    loop_feature = sketch; loop_region = loop_entity = -1;
    tool.set_display_pick(sketch, -1);
}

void SketchView::constrain(SketchConstraintType type)   // apply_live_constraint
{
    const std::vector<int> &s = tool.selection();
    auto at = [&](size_t i) { return i < s.size() ? s[i] : -1; };
    ConstraintPlan plan = plan_entity_constraint(tool.entities(), at(0), at(1), at(2), type);
    auto add = [this, type](std::vector<SketchEntityConstraintDef> defs, std::optional<double> v) {
        if (v) for (auto &d : defs) d.value = d.type == SketchConstraintType::Angle ? *v * M_PI / 180 : *v;
        if (!tool.try_add_constraints(defs)) notice(_u8L("Constraint rejected (over-constrained)"), true);
        changed = true;
    };
    switch (plan.kind) {
    case ConstraintPlan::Kind::Reject: throw std::runtime_error(reject_text(plan.reason, type));
    case ConstraintPlan::Kind::Apply:  add(plan.defs, std::nullopt); break;
    case ConstraintPlan::Kind::AskValue: {
        wxPoint at_px(s_camera.get_viewport()[2] / 2, s_camera.get_viewport()[3] / 2);
        tool.constrain_value_anchor(at_px);
        tool.on_inline_edit(at_px, plan.prefill, kConstraints[int(type)], [add, defs = plan.defs](double v) { add(defs, v); }, {});
        break;
    }
    }
}

// ---- what the app shows ----
OfferSel SketchView::offer()   // DesignPanel::offer_selection_kind
{
    if (tool.is_active()) {
        if (tool.selection().size() >= 2) return OfferSel::Sk2Ent;
        SketchEntity::Type t;
        if (tool.selection().size() == 1 && tool.first_selected_type(t))
            return t == SketchEntity::Type::Line ? OfferSel::SkLine : t == SketchEntity::Type::Point ? OfferSel::SkPoint : OfferSel::SkArc;
        return OfferSel::SkNone;
    }
    const CadDocument &doc = design().m_doc;
    if (sel_body >= 0 && sel_body < int(doc.bodies.size())) {
        const TopoDS_Shape &shape = doc.bodies[sel_body].shape;
        if (sel_vertex) return OfferSel::Vertex;
        if (sel_edge >= 0) return GeometryEngine::circle_of_edge(GeometryEngine::edge_by_index(shape, sel_edge)).ok ? OfferSel::EdgeCirc : OfferSel::EdgeStr;
        if (sel_face >= 0) {
            SketchPlane plane;
            if (doc.plane_of_face(sel_body, sel_face, plane)) return OfferSel::FacePlanar;
            return GeometryEngine::cylinder_of_face(GeometryEngine::face_by_index(shape, sel_face)).ok ? OfferSel::FaceCyl : OfferSel::FaceOther;
        }
        return CadDocument::is_sheet_shape(shape) ? OfferSel::BodySheet : OfferSel::BodySolid;
    }
    if (loop_feature >= 0 && loop_region >= 0) return OfferSel::SkLoop;
    return OfferSel::None;
}

json SketchView::state()
{
    const bool live = tool.is_active() && art.feature < 0;
    json s{{"open", open.load()}, {"active", live}, {"mode", kModes[int(tool.mode())]}, {"choosing_plane", choosing_plane}, {"edit_index", edit_index},
           {"construction", construction}, {"step", step}, {"picks", picks}, {"readout", readout}, {"offer", int(offer())}, {"highlight", highlight},
           {"show", {{"planes", show_origin}, {"bed", show_bed}, {"axes", show_axes}}}};
    json cons = json::array();
    if (live) for (const auto &c : tool.constraints()) {
        json j    = cad::constraint_json(c);
        j["name"] = kConstraints[int(c.type)];
        cons.push_back(j);
    }
    s["entities"]    = live ? int(tool.entities().size()) : 0;
    s["constraints"] = cons;
    s["selected_constraint"] = live ? sel_constraint : -1;
    s["selection"]   = live ? json(tool.selection()) : json::array();
    s["can_undo"]    = live && tool.can_undo_entity();
    s["can_redo"]    = live && tool.can_redo_entity();
    s["pending"]     = live && (tool.gesture_pending() || tool.has_pending_picks());
    s["solve"]       = {{"dof", dof}, {"ok", ok}, {"any", live && has_constraints}};
    s["metrics"]     = {{"length", metric_length}, {"angle", metric_angle}, {"locked", metric_locked}};
    s["dimension"]   = {{"kind", live ? int(tool.dimension_kind()) : 0}, {"value", live && tool.dimension_kind() != DesignSketchTool::DimType::None ? tool.dimension_current() : 0.0}};
    s["pick"]        = {{"body", sel_body}, {"face", sel_face}, {"edge", sel_edge}, {"edges", sel_edges}, {"vertex", sel_vertex}, {"plane", ref_plane}};
    s["loop"]        = {{"feature", loop_feature}, {"region", loop_region}, {"entity", loop_entity}};
    json f{{"open", editor.is_open()}};
    if (editor.is_open()) {
        f["title"] = editor.m_title; f["text"] = std::string(editor.m_buf); f["error"] = editor.m_err;
        f["x"] = editor.m_anchor.x;  f["y"] = editor.m_anchor.y;
    }
    s["value"] = f;
    s["art"]     = art_json();
    s["section"] = section_json();
    return s;
}

void SketchView::publish()
{
    if (scene_changed) { scene_changed = false; orca::Host::event("cad.changed", cad::scene(&design())); }
    if (!changed) return;
    changed = false;
    if (const auto now = tool.selected_faces(); now != lit) { lit = now; ++revision; }
    design().m_selection = int(offer());
    if (json t = tool_json(); t != tool_last) { tool_last = t; orca::Host::event("cad.tool", t); }
    json s = state();
    if (s == last) return;
    last = s;
    orca::Host::event("cad.sketch", s);
}

void publish_later()
{
    orca::Core::call_after([] { std::lock_guard<std::recursive_mutex> l(orca::Core::get().mutex); view().publish(); });
}

// ---- touch ----
bool SketchView::touch(Touch kind, double px, double py, int mods)
{
    using E = wxMouseEvent;
    const int x = int(std::lround(px / s_k)), y = int(std::lround(py / s_k));
    auto send = [&](E::Kind k, int ex, int ey, bool left = false) { E e(k, ex, ey, left, false, mods); return tool.on_mouse(e, canvas); };
    const bool place = tool.is_active() && places(tool.mode()) && !editor.is_open();
    bool out = false;
    switch (kind) {
    case Touch::Hover: send(E::Move, x, y); break;
    case Touch::Press:
        gesture = {};
        gesture.down = true; gesture.x = x; gesture.y = y;
        send(E::Move, x, y);
        gesture.taken = place || send(E::LeftPress, x, y);
        out = gesture.taken;
        break;
    case Touch::Drag:
        if (!gesture.down) break;
        if (!gesture.moved && std::hypot(x - gesture.x, y - gesture.y) <= 6) { out = gesture.taken; break; }
        if (place) {
            // the first point of a shape drawn with one stroke is where the finger came down
            if (!gesture.moved && draws(tool.mode()) && tool.mode() != Mode::Point && tool.pending_points() == 0) {
                send(E::Move, gesture.x, gesture.y);
                send(E::LeftPress, gesture.x, gesture.y);
                gesture.placed = true;
            }
            send(E::Move, x, y);
            out = true;
        } else if (gesture.taken || (mods & wxMOD_SHIFT)) {
            send(E::Move, x, y, true);
            out = gesture.taken = true;
        }
        gesture.moved = true;
        break;
    case Touch::Release:
        if (!gesture.down) break;
        if (std::hypot(x - gesture.x, y - gesture.y) > 6) gesture.moved = true;   // also when every step of the drag met a busy engine
        if (place) { send(E::Move, x, y); send(E::LeftPress, x, y); send(E::LeftRelease, x, y); }
        else if (gesture.taken || !gesture.moved) {
            if (gesture.taken && gesture.moved) send(E::Move, x, y, true);   // a drag dropped while the engine was busy: end where the finger is
            send(E::LeftRelease, x, y);
        }
        else send(E::LeftRelease, -10000, -10000);   // the camera moved: the tool forgets the press and picks nothing
        out = gesture.taken;
        gesture = {};
        break;
    case Touch::Cancel:   // a second finger
        if (!gesture.down) break;
        if (gesture.placed) tool.abort_gesture();
        else if (!place) send(E::LeftRelease, gesture.taken ? x : -10000, gesture.taken ? y : -10000);
        gesture = {};
        break;
    case Touch::DoubleTap:
        send(E::Move, x, y);
        out = send(E::LeftDouble, x, y);
        send(E::LeftRelease, x, y);
        gesture = {};
        break;
    case Touch::LongPress:
        if (gesture.down) touch(Touch::Cancel, px, py, mods);
        send(E::RightPress, x, y);
        send(E::RightRelease, x, y);
        out = tool.take_right_click(canvas);
        if (!out) {
            if (tool.is_active()) tool.select_at_screen(canvas, x, y);
            changed = true;
            publish();
            orca::Host::event("cad.context", {{"x", x}, {"y", y}, {"offer", int(offer())}});
            out = true;
        }
        break;
    }
    changed = true;
    orca::Viewport::get().request_redraw();
    return out;
}

const float kPalette[6][3] = {{.86f, .66f, .20f}, {.84f, .42f, .66f}, {.45f, .78f, .42f}, {.86f, .45f, .40f}, {.70f, .52f, .86f}, {.90f, .70f, .35f}};

// one body's triangles, the lit faces' or the others
std::shared_ptr<const TriangleMesh> part_of(const TriangleMesh &m, const std::vector<char> &in, char which)
{
    indexed_triangle_set its;
    its.vertices = m.its.vertices;
    for (size_t t = 0; t < m.its.indices.size(); ++t) if (in[t] == which) its.indices.push_back(m.its.indices[t]);
    its_compactify_vertices(its);
    return std::make_shared<const TriangleMesh>(std::move(its));
}

#include "CadTools.inc"
#include "CadArt.inc"

// ---- commands ----
template<class Fn> json act(const json &a, Fn fn)
{
    return cad::run(a, cad::Read, [&fn](DesignPanel *, const json &args) {
        SketchView &v = view();
        sync_camera();
        json out = json::object();
        fn(v, args, out);
        v.changed = true;
        v.publish();
        out["sketch"] = v.last;
        return out;
    });
}
void live(SketchView &v) { if (!v.tool.is_active() || v.art.feature >= 0) throw std::runtime_error(_u8L("No sketch is open")); }

#define SKETCH(name, ...) {"cad." name, [](const json &a) { return act(a, [](SketchView &v, const json &a, json &out) { (void) a; (void) out; __VA_ARGS__ }); }}
#define LIVE(name, ...) SKETCH("sketch." name, live(v); __VA_ARGS__)

orca::Commands sketch_commands({
    SKETCH("view.open",  if (const auto &c = orca::Core::get().app_config) { v.show_origin = c->get_bool("design_show_origin"); v.show_bed = c->get("design_show_bed").empty() || c->get_bool("design_show_bed"); }
                         v.open = true; v.feed(); out["scene"] = cad::scene(&design());),
    SKETCH("view.close", v.art_close(true); s_section = false; if (v.tool_busy()) v.tool_close(); if (v.tool.is_active()) { v.tool.cancel(); v.edit_index = -1; } v.editor.close(); v.choosing_plane = false; v.open = false; ++v.revision;
                         orca::Viewport::get().request_redraw();),
    SKETCH("view.state", ),
    SKETCH("view.section", v.section(a);),
    SKETCH("place_on_face", v.place_on_face(); out["scene"] = cad::scene(&design());),
    SKETCH("text",        v.art_text(a, out);),
    SKETCH("svg",         v.art_svg(a.at("path").get<std::string>());),
    SKETCH("art.edit",    v.art_open(a.at("index").get<int>());),
    SKETCH("art.confirm", if (v.art.feature < 0) throw std::runtime_error(_u8L("No tool is open")); v.art_close(true); out["scene"] = cad::scene(&design());),
    SKETCH("art.cancel",  v.art_close(false); out["scene"] = cad::scene(&design());),
    SKETCH("view.show",  const auto &c = orca::Core::get().app_config;
                         if (a.contains("planes")) { v.show_origin = a["planes"].get<bool>(); if (c) c->set_bool("design_show_origin", v.show_origin); }
                         if (a.contains("bed")) { v.show_bed = a["bed"].get<bool>(); if (c) c->set_bool("design_show_bed", v.show_bed); }
                         if (a.contains("axes")) { v.show_axes = a["axes"].get<bool>(); v.tool.set_show_axes(v.show_axes); }
                         v.sync_planes();),
    SKETCH("view.highlight", v.highlight = a.value("feature", -1); v.feed();),
    SKETCH("view.select", v.drop_picks(); if (const int b = a.value("body", -1); b >= 0) { v.tool.select_body(b); v.sel_body = b; v.sel_face = a.value("face", -1); }),
    SKETCH("view.normal", SketchPlane plane;
                          if (v.tool.is_active()) v.look_at(v.tool.plane());
                          else if (v.plane_target(plane)) v.look_at(plane);
                          else throw std::runtime_error(_u8L("Pick a flat face or a reference plane first"));),
    SKETCH("sketch.begin",
        if (v.tool.is_active() || v.tool_busy()) throw std::runtime_error(_u8L("Finish or cancel what is open first"));
        SketchPlane plane;
        if (a.contains("base")) { v.drop_picks(); v.ref_plane = a["base"].get<int>(); }
        if (a.contains("face")) { v.sel_body = a["face"].at("body").get<int>(); v.sel_face = a["face"].at("face").get<int>(); }
        if (v.plane_target(plane)) v.start_on(plane);
        else if (a.contains("base") || a.contains("face")) throw std::runtime_error(_u8L("That face is not flat. Tap a flat face or a reference plane."));
        else { v.choosing_plane = true; v.sync_planes(); }),
    SKETCH("sketch.edit",   v.edit(a.at("index").get<int>());),
    SKETCH("sketch.cancel", v.art_close(false); if (v.tool.is_active()) v.tool.cancel(); v.editor.close(); v.tool.set_inline_busy(false); v.edit_index = -1; v.choosing_plane = false; v.feed();),
    LIVE("tool",         v.editor.cancel(); v.tool.set_tool(Mode(named(a.at("mode"), kModes, "sketch tool")));),
    LIVE("construction", v.construction = a.at("on").get<bool>(); v.tool.set_construction(v.construction);),
    LIVE("construction_selection", out["changed"] = v.tool.toggle_selection_construction();),
    LIVE("polygon",      if (a.contains("sides")) v.tool.set_polygon_sides(a["sides"].get<int>()); if (a.contains("circumscribed")) v.tool.set_polygon_circumscribed(a["circumscribed"].get<bool>());),
    LIVE("finish",       v.tool.finish();),
    LIVE("exit",         v.tool.request_exit();),
    LIVE("undo",         v.tool.undo_last_entity();),
    LIVE("redo",         v.tool.redo_last_entity();),
    LIVE("delete",       v.tool.delete_selected();),
    LIVE("clear_selection", v.tool.clear_selection();),
    LIVE("end_chain",    v.tool.end_chain();),
    LIVE("confirm",      v.tool.confirm_pending();),
    LIVE("abort",        v.editor.cancel(); v.tool.abort_gesture();),
    LIVE("select",       out["ok"] = v.tool.select_indices(a.at("indices").get<std::vector<int>>());),
    LIVE("add",          std::vector<SketchEntity> ents; for (const json &e : a.at("entities")) ents.push_back(cad::entity_from_json(e)); out["added"] = v.tool.add_entities_scripted(ents);),
    LIVE("heal",         out["healed"] = v.tool.heal_coincidences(a.value("tolerance", 0.05), a.value("ignore_construction", true));),
    LIVE("describe",     json ents = json::array(); int i = 0; for (const SketchEntity &e : v.tool.entities()) ents.push_back(cad::entity_json(e, i++)); out["entities"] = ents;),
    LIVE("constrain",    v.constrain(SketchConstraintType(named(a.at("type"), kConstraints, "constraint")));),
    LIVE("constraint.remove", out["ok"] = v.tool.remove_constraint(a.at("index").get<int>());),
    LIVE("constraint.select", v.tool.select_constraint(a.at("index").get<int>()); v.sel_constraint = a["index"].get<int>();),
    LIVE("dimension",    if (a.contains("value")) v.tool.apply_dimension(a["value"].get<double>()); else v.tool.open_selection_dimension_editor();),
    SKETCH("value",
        if (!v.editor.is_open()) throw std::runtime_error(_u8L("No value is being entered"));
        std::strncpy(v.editor.m_buf, orca::str_arg(a, "text").c_str(), sizeof(v.editor.m_buf) - 1);
        v.editor.m_buf[sizeof(v.editor.m_buf) - 1] = 0;
        v.editor.commit();),
    SKETCH("value.cancel", v.editor.cancel();),

    // the model tools: {type} opens a new one from what is picked, {index} an existing feature; {fields} are the card's
    // values, {base} a reference plane, {pick} which reference the next tap fills, {thread_standard} a size by its name
    SKETCH("tool.set",
        const int index = a.value("index", -1);
        const auto &features = design().m_doc.features;
        if (index >= int(features.size())) throw std::runtime_error(_u8L("There is no such feature"));
        if (index >= 0 && !(v.mt.on && v.mt.index == index)) v.tool_open(features[index].type, index);
        else if (index < 0 && a.contains("type")) v.tool_open(cad::feature_type(a["type"].get<std::string>()), -1);
        if (!v.mt.on) throw std::runtime_error(_u8L("No tool is open"));
        if (a.contains("fields")) cad::feature_from_json(a["fields"], v.mt.f);
        if (a.contains("pick")) v.mt.arm = a["pick"].get<std::string>();
        if (a.contains("slot")) v.mt.slot = a["slot"].get<int>() == 1 ? 1 : 0;
        if (a.contains("base")) {
            v.sel_body = v.sel_face = v.sel_edge = -1;
            v.ref_plane = a["base"].get<int>();
            v.tool_plane(v.ref_plane);
        }
        if (a.contains("thread_standard")) {
            const ThreadSpec *t = nullptr;
            const std::string name = a["thread_standard"].get<std::string>();
            for (const ThreadSpec &s : thread_standards()) if (s.name == name) t = &s;
            if (!t) throw std::runtime_error(_u8L("There is no such thread standard"));
            CadFeature &f = v.mt.f;
            f.thread_radius = 0.5 * t->major_diameter_mm;
            f.thread_pitch  = t->pitch_mm;
            f.thread_depth  = f.thread_internal ? t->internal_depth_mm() : t->thread_depth_mm();
        }
        v.sync_datums();
        v.tool_preview();
        out["tool"] = v.tool_json();),
    SKETCH("tool.confirm",
        const bool feature = v.mt.on;
        const int  index   = v.mt.index;
        const bool ok      = v.tool_confirm();
        if (feature) out = cad::edited(&design(), ok, {{"index", index >= 0 ? index : ok ? int(design().m_doc.features.size()) - 1 : -1}});
        else         out["ok"] = ok;
        out["scene"] = cad::scene(&design());
        out["tool"] = v.tool_json();),
    SKETCH("tool.cancel",
        if (v.tool_busy()) {
            const bool moving = v.mt.move >= 0;
            v.tool_close();
            v.feed();
            if (moving) v.say(_u8L("Move canceled"));
        }
        out["tool"] = v.tool_json();),
    SKETCH("move", v.move_open(a.value("body", v.sel_body)); out["tool"] = v.tool_json();),
    SKETCH("thread_standards",
        json list = json::array();
        for (const ThreadSpec &s : thread_standards()) list.push_back({{"name", s.name}, {"diameter", s.major_diameter_mm}, {"pitch", s.pitch_mm}});
        out["standards"] = list;),
});

} // namespace

// ---- the document changed (CadDesign.cpp) ----
void cad::view_changed()
{
    SketchView &v = view();
    v.scene_changed = true;
    if (v.art.feature >= int(design().m_doc.features.size())) { v.art = {}; if (v.tool.is_active()) v.tool.cancel(); }
    if (v.mt.index >= int(design().m_doc.features.size())) v.tool_close();
    if (v.open) v.feed();
    if (v.mt.on) v.tool_touched();
    publish_later();
}
void cad::view_edited() { view().scene_changed = false; }
void cad::view_cleared()
{
    SketchView &v = view();
    if (v.tool_busy()) v.tool_close();
    v.art = {};
    if (v.tool.is_active()) v.tool.cancel();
    v.editor.close();
    v.tool.set_inline_busy(false);
    v.choosing_plane = false;
    v.edit_index = v.highlight = -1;
    v.drop_picks();
    view_changed();
}
}} // namespace Slic3r::GUI

// ---- for the viewport, the renderer and the touch bridge ----
namespace orca { namespace cad_view {
using namespace Slic3r;
using namespace Slic3r::GUI;

bool     open() { return GUI::view().open; }
unsigned revision() { return GUI::view().revision; }

bool touch(Touch kind, double x, double y, int modifiers)
{
    if (!open()) return false;
    sync_camera();
    SketchView &v = GUI::view();
    bool taken = false;
    try { taken = v.touch(kind, x, y, modifiers); }
    catch (const Standard_Failure &e) { v.notice(e.GetMessageString() ? e.GetMessageString() : "OCCT", true); }
    catch (const std::exception &e) { v.notice(e.what(), true); }
    v.publish();
    return taken;
}

// GLCanvas3D's Design bed: the printer's bed at home (plate 0) without the plates' names and icons, a grid from the
// modeling origin (10 mm, bold every 50 mm) and the triad there. See-through from below, and it hides no sketch line.
static void draw_bed(GizmoDrawList &out, bool axes)
{
    Core &core = Core::get();
    if (!core.preset_bundle) return;
    const auto *area = core.preset_bundle->printers.get_edited_preset().config.option<ConfigOptionPoints>("printable_area");
    if (!area || area->values.size() < 3) return;
    const BoundingBoxf bb(area->values);
    const Vec2d        center = bb.center();
    const bool         dark   = core.app_config && core.app_config->get("dark_color_mode") == "1";
    if (s_cam.eye().z() > s_cam.target.z()) {
        static std::vector<Vec2d> shape;
        static std::vector<Vec2f> tris;
        if (shape != area->values) {
            shape = area->values;
            ExPolygon poly;
            for (const Vec2d &p : shape) poly.contour.points.push_back(scaled<coord_t>(p));
            poly.contour.make_counter_clockwise();
            tris = triangulate_expolygon_2f(poly);
        }
        auto &fill = out.add(GizmoDrawList::Triangles, dark ? std::array<float, 4>{{0.255f, 0.255f, 0.283f, 1.f}} : std::array<float, 4>{{0.326f, 0.337f, 0.337f, 1.f}});
        fill.depth_write = false;
        for (const Vec2f &p : tris) fill.pts.emplace_back(p.x(), p.y(), -0.03f);
    }
    for (const auto &[step, grey] : {std::make_pair(10., 0.40f), std::make_pair(50., 0.90f)}) {
        auto &grid = out.add(GizmoDrawList::Lines, {{grey, grey, step > 10 ? 0.90f : 0.42f, 1.f}});
        grid.depth_write = false;
        for (int a = 0; a < 2; ++a)
            for (double at = center[a] - std::floor((center[a] - bb.min[a]) / step) * step; at <= bb.max[a]; at += step)
                for (double end : {bb.min[1 - a], bb.max[1 - a]}) {
                    Vec3f p(0.f, 0.f, -0.03f);
                    p[a] = float(at); p[1 - a] = float(end);
                    grid.pts.push_back(p);
                }
    }
    if (!axes) return;
    const double len = 0.1 * std::max(bb.size().x(), bb.size().y());
    static double                len_of = 0;
    static indexed_triangle_set  cyl;
    if (len_of != len) { len_of = len; cyl = its_make_cylinder(len / 75., len, 2. * PI / 16.); }
    const Vec3d origin(center.x(), center.y(), 0);
    const std::pair<Transform3d, std::array<float, 4>> dirs[3] = {
        {Geometry::assemble_transform(origin, {0.0, 0.5 * PI, 0.0}), {{0.75f, 0.f, 0.f, 1.f}}},
        {Geometry::assemble_transform(origin, {-0.5 * PI, 0.0, 0.0}), {{0.f, 0.75f, 0.f, 1.f}}},
        {Geometry::assemble_transform(origin), {{0.f, 0.f, 0.75f, 1.f}}}};
    for (const auto &[t, c] : dirs) {
        auto &axis = out.add(GizmoDrawList::Triangles, c);
        for (const Vec3i32 &f : cyl.indices)
            for (int k = 0; k < 3; ++k) axis.pts.push_back((t * cyl.vertices[f[k]].cast<double>()).cast<float>());
    }
}

// the sketches a Sweep or a Loft is made from, in their own colours (set_highlight_sketches)
static void draw_operands(GizmoDrawList &out, const CadFeature &f)
{
    auto sketch = [&out](int index, const std::array<float, 4> &color) {
        const auto &features = design().m_doc.features;
        if (index < 0 || index >= int(features.size()) || features[index].type != CadFeatureType::Sketch) return;
        const SketchPlane &pl = features[index].plane;
        auto &item = out.add(GizmoDrawList::Lines, color);
        item.depth = false;
        auto line = [&](const std::vector<Vec2d> &pts) {
            for (size_t i = 0; i + 1 < pts.size(); ++i)
                for (const Vec2d &p : {pts[i], pts[i + 1]}) item.pts.push_back(Vec3d(pl.origin + p.x() * pl.x_axis + p.y() * pl.y_axis).cast<float>());
        };
        for (const SketchEntity &e : features[index].entities) {
            if (e.construction || e.type == SketchEntity::Type::Point) continue;
            if (e.type == SketchEntity::Type::Line)    { line({e.p0, e.p1}); continue; }
            if (e.type == SketchEntity::Type::BSpline) { line(e.ctrl); continue; }
            const bool whole = e.type == SketchEntity::Type::Circle || e.type == SketchEntity::Type::Ellipse;
            const bool oval  = e.type == SketchEntity::Type::Ellipse || e.type == SketchEntity::Type::EllipseArc;
            const double a0 = whole ? 0. : e.start_angle, a1 = whole ? 2. * M_PI : e.end_angle, turn = oval ? e.rotation : 0.;
            std::vector<Vec2d> pts;
            for (int i = 0; i <= 48; ++i) {
                const double t = a0 + (a1 - a0) * i / 48.;
                pts.push_back(e.center + Eigen::Rotation2Dd(turn) * Vec2d(e.radius * std::cos(t), (oval ? e.rminor : e.radius) * std::sin(t)));
            }
            line(pts);
        }
    };
    if (f.type == CadFeatureType::Sweep) {
        sketch(f.sketch_ref, {{0.30f, 0.85f, 1.0f, 1.f}});
        sketch(f.sweep_path_ref, {{1.0f, 0.40f, 0.90f, 1.f}});
    } else if (f.type == CadFeatureType::Loft || f.type == CadFeatureType::SurfaceLoft)
        for (int s : f.loft_profile_refs) sketch(s, {{0.40f, 0.90f, 0.50f, 1.f}});
}

void render(GizmoDrawList &out)
{
    if (!open()) return;
    sync_camera();
    cadgl::state() = {};
    s_out = &out;
    SketchView &v = GUI::view();
    if (v.show_bed) draw_bed(out, !v.tool.draws_reference_axes());
    if (v.mt.ghost) {
        auto &ghost = out.add(GizmoDrawList::Mesh, {{0.35f, 0.75f, 1.0f, v.mt.hide ? 0.85f : 0.45f}});
        ghost.mesh        = v.mt.ghost;
        ghost.depth_write = v.mt.hide;
    }
    if (v.mt.on) draw_operands(out, v.mt.f);
    try { v.tool.render(v.canvas); } catch (...) { s_out = nullptr; throw; }
    s_out = nullptr;
    v.publish();
}

bool section(Vec3d &normal, double &d)
{
    if (!GUI::s_section) return false;
    const double z = GUI::s_section_z;
    normal = GUI::s_section_upper ? Vec3d(-Vec3d::UnitZ()) : Vec3d(Vec3d::UnitZ());
    d      = GUI::s_section_upper ? -z : z;
    return true;
}

void volumes(std::vector<RenderVolume> &out)
{
    SketchView        &v   = GUI::view();
    const CadDocument &doc = design().m_doc;
    const bool faces = doc.display_tri_face.size() == doc.display_mesh.its.indices.size();
    size_t first = 0;
    for (size_t b = 0; b < v.meshes.size(); ++b) {
        if (!v.visible[b] || v.mt.hide) continue;   // the renderer greys hidden volumes; a hiding preview stands in for the bodies
        const TriangleMesh &m = *v.meshes[b];
        const size_t        n = m.its.indices.size();
        auto add = [&](std::shared_ptr<const TriangleMesh> mesh, const ColorRGBA &c) {
            if (mesh->its.indices.empty()) return;
            RenderVolume r{};
            r.matrix  = Transform3d::Identity();
            r.inst_matrix = Transform3d::Identity();
            r.color[0] = c.r(); r.color[1] = c.g(); r.color[2] = c.b(); r.color[3] = c.a();
            r.obj = -1000 - int(b); r.inst = r.vol = 0;   // no object of the plate
            r.model_part = r.printable = r.auto_drop = true;
            r.visible = true;
            r.bbox    = mesh->bounding_box();
            const float big = 1e6f;
            const float box[6] = {-big, -big, big, big, -big, big};
            std::copy(box, box + 6, r.print_volume);
            r.mesh = std::move(mesh);
            out.push_back(std::move(r));
        };
        ColorRGBA c(kPalette[b % 6][0], kPalette[b % 6][1], kPalette[b % 6][2], 1.f);
        if (b < doc.bodies.size() && doc.bodies[b].has_color) c = doc.bodies[b].color;
        if (v.mt.on && v.mt.f.type == CadFeatureType::Boolean) {   // set_operand_bodies
            if (int(b) == v.mt.f.target_body)         c = ColorRGBA(0.30f, 0.85f, 1.0f, 1.f);
            else if (int(b) == v.mt.f.bool_tool_body) c = ColorRGBA(1.0f, 0.40f, 0.90f, 1.f);
        }
        std::vector<char> on(n, 0);
        bool any = false;
        if (faces && first + n <= doc.display_tri_face.size())
            for (size_t t = 0; t < n; ++t)
                if (std::binary_search(v.lit.begin(), v.lit.end(), std::make_pair(int(b), doc.display_tri_face[first + t]))) { on[t] = 1; any = true; }
        if (any) {
            add(part_of(m, on, 0), c);
            add(part_of(m, on, 1), design_selection_color());
        } else
            add(v.meshes[b], c);
        first += n;
    }
}
}} // namespace orca::cad_view
