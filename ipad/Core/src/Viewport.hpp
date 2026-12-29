// The 3D view: plates, objects, camera, picking; the G-code preview is drawn by libvgcode (Preview.cpp).
#pragma once
#include "ImexPlate.hpp"
#include <atomic>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include <nlohmann/json.hpp>

#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/Color.hpp"
#include "libslic3r/Point.hpp"
#include "libslic3r/Polygon.hpp"
#include "libslic3r/Polyline.hpp"
#include "libslic3r/TriangleMesh.hpp"

namespace orca {

struct GizmoDrawList;   // Gizmos.hpp


struct Camera
{
    Slic3r::Vec3d target{100, 100, 0};
    double        distance{450};    // the zoom: half the view's height on the target's plane is distance * tan(fov / 2); the eye is at eye_distance()
    double        azimuth{-45};     // degrees, around Z (0 = looking along +Y); default: iso (set_default_orientation)
    double        elevation{45};    // degrees above the bed plane
    double        roll{0};          // degrees about the view direction; only the free camera (Preferences use_free_camera) rolls
    double        fov{30};
    bool          ortho{true};      // Orthographic by default on mobile (app config use_perspective_camera)
    int           width{1}, height{1};

    Slic3r::BoundingBoxf3 scene;    // GLCanvas3D::_max_bounding_box: the volumes and every plate (Viewport::snapshot)

    Eigen::Matrix4d view() const;
    // Camera::set_rotation: azimuth / elevation / roll from a world-to-camera rotation (rows right, up, target -> eye)
    void            set_rotation(const Eigen::Matrix3d &r);
    Eigen::Matrix4d projection(double near_z, double far_z) const;
    Slic3r::Vec3d   eye() const;
    Slic3r::Vec3d   to_eye() const;   // unit, from the target toward the eye
    // D58: as on the desktop, zooming in narrows the view and never moves the eye in, so nothing in front of the target is
    // cut. Zoomed out past the desktop's distance (it stops at 5 times the scene) the eye backs off, so that a perspective
    // view zoomed out off the centre stays above the bed
    double          eye_distance() const;   // from the target: Camera::DefaultDistance (1000) or more
    // the clipping planes the core draws with: around the scene, with room for what is not in it (gizmos, toolpaths, the bed)
    double          near_z() const;
    double          far_z() const;
    // Camera::calc_tight_frustrum_zs_around(scene): the desktop's own planes and eye distance
    struct Frustrum { double near_z, far_z, distance; };
    Frustrum        desktop_frustrum() const;
    Frustrum        frustrum() const;   // the same with the eye at eye_distance()
    // ray through a pixel (top-left origin); CameraUtils::ray_from_screen_pos: a perspective ray starts on the near plane
    void ray(double px, double py, Slic3r::Vec3d &origin, Slic3r::Vec3d &dir) const;
};

// what one frame draws, copied out of the model under the core lock
struct RenderVolume
{
    std::shared_ptr<const Slic3r::TriangleMesh> mesh;
    Slic3r::Transform3d                         matrix;     // world
    float                                       color[4];   // GLVolume::color (color_from_model_volume / extruder colour)
    int                                         obj, inst, vol;   // a prime tower: obj = 1000 + plate (GLVolume composite id)
    bool                                        wipe_tower{false};
    bool                                        selected, outside, model_part, printable;
    Slic3r::BoundingBoxf3                       bbox;       // world
    Slic3r::Vec3d                               inst_offset{0, 0, 0};   // ObjectClipper: the instance's offset
    Slic3r::Transform3d                         inst_matrix{Slic3r::Transform3d::Identity()};   // the instance (assemble) transformation
    bool                                        inst_selected{false};   // the whole instance is selected (Selection::Instance mode)
    bool                                        auto_drop{true};        // ModelObject::auto_drop (the selection box's arrows when off)
    bool                                        visible{true};          // GLVolume::visible: off when hidden in the Assembly view
    double                                      inst_radius{0};          // and its bounding box radius
    float                                       print_volume[6];   // plate rect min x/y, max x/y, z min/max (partly outside)
};

// GL helpers shared with the gizmos (GL thread)
// resources/images/<name>.svg as a GL texture (GL thread, kept for the context)
unsigned gl_icon_texture(const std::string &name);
// round 6 (Metal): RGBA pixels of a PNG or an SVG (rasterized to max_side on its longer side), as the bed texture uses
bool load_rgba(const std::string &path, std::vector<unsigned char> &rgba, int &w, int &h, int max_side = 2048);
void gl_draw_flat(const std::vector<float> &xyz, unsigned mode, const Eigen::Matrix4f &mvp, const Slic3r::ColorRGBA &c, float width = 1.f);
void gl_draw_lit(const std::shared_ptr<const Slic3r::TriangleMesh> &mesh, const Eigen::Matrix4f &model, const float color[4],
                 const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj);

class MetalRenderer;
class Viewport
{
    friend class MetalRenderer;   // iOS: Core/Metal draws what draw() drew with GL
public:
    static Viewport &get();
    Viewport();

    // File > New Window: several canvases show the one project. What a window keeps for itself is here (its tab, camera and
    // size); the scene, the plates and the open tool are the project's and shared.
    struct Window
    {
        Camera             cam;                         // under m_cam_mutex
        Camera             cam_saved;                   // the other view's camera (Assembly view <-> 3D view), under m_cam_mutex
        bool               prevent_auto_type{false};    // Camera::m_prevent_auto_type, under m_cam_mutex
        std::atomic<bool>  preview{false};              // draws the toolpaths
        std::atomic<bool>  preview_shown{false};        // its Preview tab shows
        std::atomic<bool>  zoom_to_bed{false};          // the bed's shape changed: the next frame zooms to it
        std::atomic<float> inset[4]{{0.f}, {0.f}, {0.f}, {0.f}};
        std::atomic<float> points_k{1.f};
        std::atomic<float> ui_scale{1.f};               // Gizmos::ui_scale: the density of its display
        // IP.4 (PartPlate::render_icons' hover_id): the plate icon under a hovering pointer, plate * 16 + icon (0..5 the
        // plate_icon()'s numbers), -1 none
        std::atomic<int>   hover_icon{-1};
        bool               used{false};                 // under m_windows_mutex
    };
    // a canvas opens: the first takes the view as it is, the next ones start as a copy of the active one. Never null.
    Window *open_window();
    void    close_window(Window *w);
    // the window the user works in: commands from the engine thread (they name no window) use its camera and tab
    void    activate(Window *w);
    float       ui_scale() const { return win().ui_scale; }
    void        set_ui_scale(float s) { win().ui_scale = s; }
    const void *window_id() const { return &win(); }   // the ImGui overlay's key: a context per window
    // while it lives, this thread's calls are for one window (each call of the bridge's OCViewport)
    class Use
    {
        Window *m_before;
    public:
        explicit Use(Window *w);
        ~Use();
        Use(const Use &) = delete;
        Use &operator=(const Use &) = delete;
    };

    // bumped by each new EGL context: GL names cached before it are gone
    static unsigned gl_generation();

    void gl_created();
    void resize(int w, int h);
    bool draw();      // true: keep animating

    // gestures (UI thread)
    void orbit(double dx, double dy);
    void pan(double dx, double dy);
    // T77: move the view (and back, for a selection larger than that) until the selection lies between the two heights
    // of the canvas (pixels), as a tool's panel at the bottom covers the rest; `share` of the way, for an animation.
    // False: it already does, or nothing is selected.
    bool reveal_selection(double top, double bottom, double share);
    void zoom(double factor, double px, double py);
    // wait: busy engine lock with a copy older than the model (Plater::revision), wait for the lock up to kPickWaitMs
    // first (taps, drags); false: answer at once (hover). Still busy then: {"hit": false, "kind": "busy"}, never the old copy
    nlohmann::json pick(double px, double py, bool wait = true);
    static constexpr int kPickWaitMs = 100;
    // T7: GLCanvas3D's rectangle picking pass over a pixel rectangle (top-left origin): the volumes left visible in it
    struct RectHit { int obj, inst, vol; bool model_part; };
    std::vector<RectHit> rect_pick(double left, double top, double right, double bottom);
    bool drag_start(double px, double py);   // starts moving the selection when the finger is on it
    void drag_move(double px, double py);
    nlohmann::json drag_end();
    // round 5: the drag under way takes the engine lock to move or end (painting, text, SVG, brim ears, texture)
    bool drag_takes_core_lock() const { return m_tex_adjust || m_painting || m_text_drag != 0 || m_ear_drag; }
    // round 5b: ending it takes the lock (the above, and the Text / SVG rotation ring, which commits its angle)
    bool drag_end_takes_core_lock() const { return drag_takes_core_lock() || (m_gizmo_drag && m_ring_kind != 0); }
    bool paint_tap(double px, double py);
    // round 6: the canvas edges the app's bars cover (pixels): the edge-anchored overlays (navigator, Assembly panels and
    // Return) are laid out inside them, as the desktop's canvas has its toolbars outside the GL area
    void  set_safe_insets(float top, float left, float bottom, float right) { win().inset[0] = top; win().inset[1] = left; win().inset[2] = bottom; win().inset[3] = right; m_dirty = true; }
    float inset(int edge) const { return win().inset[edge]; }   // 0 top, 1 left, 2 bottom, 3 right
    // the camera's pixels per app point (the view's contents scale): replies that name places on the canvas use points
    void  set_points_scale(float k) { win().points_k = k > 0.f ? k : 1.f; }
    float points_scale() const { return win().points_k; }
    void set_view(const std::string &name);  // iso, top, bottom, front, rear, left, right
    // plate, selection, all. wait false (round 5b, the main thread): returns false, and does nothing, when it needs
    // the engine lock (the plate's box) and another thread holds it
    bool zoom_to(const std::string &what, bool wait = true);
    // on: the view draws the Preview (toolpaths); preview_shown: the Preview tab shows (Plater::priv's preview state,
    // the auto re-slice's condition). Round 6 (T26/T34): a Preview tab drawing the model of an unsliced plate passes
    // on = false, preview_shown = true. The one-argument form keeps preview_shown = on.
    void set_preview(bool on) { set_preview(on, on); }
    void set_preview(bool on, bool preview_shown);
    nlohmann::json overlay();
    // round 6: GLCanvas3D::Labels' list: each instance on the current plate, its label and screen point (px) and whether
    // it is selected, unselected first then by eye depth; empty when labels are off (core lock held by the caller)
    struct ObjectLabel { std::string text; Slic3r::Vec2d at; bool selected; int obj, inst; std::string order; };   // order: "Sequence#: n"
    std::vector<ObjectLabel> object_labels(const Camera &cam);
    void set_pressed_icon(int plate, int icon);
    bool preview() const { return win().preview; }
    // the canvas menu / View menu toggles (GLCanvas3D, Plater::priv: overhang slope, labels, wireframe, X-Ray; the rest
    // are app config keys: show_axes, show_plate_gridlines, focus_mode, ...)
    nlohmann::json view_options();
    void           set_view_option(const std::string &key, bool on);
    // the preset values the view options use (overhang angle, plate tilt), refreshed when presets change
    void           update_view_presets();
    bool           fxaa() const { return m_fxaa; }   // T29: GLCanvas3D::_render_fxaa runs on the finished frame
    // a touch for the 3D navigator (0 down, 1 move, 2 up): true when it takes it
    bool           navigator_touch(float x, float y, int action);
    // iOS (round 5): the navigator's touch zone; off while the Metal renderer does not draw the navigator
    void           set_navigator_touch(bool on) { m_navigator_touch = on; }
    // GLCanvas3D::CenterOfMass::on_left_down: a tap on a marker shows its details
    bool           center_of_mass_tap(double x, double y);
    // the Assembly view (Plater::select_view_3D("Assemble") / "3D"), and a reload of the scene (explosion ratio)
    void           set_assemble(bool on);
    // PartPlateList::select_plate (2.5.1): in focus mode (the other plates hidden) the 3D view follows the selected plate:
    // the camera target's XY moves to the plate's centre (Camera::set_target: the view translates, angles and zoom stay).
    // Not in Preview or the Assembly view (is_view3D_shown). Core lock held (plate_box).
    void           follow_plate(int plate);
    void           reload();
    // the box of the selected volumes as drawn (Selection::get_bounding_box)
    Slic3r::BoundingBoxf3 selection_box();
    Camera camera() { std::lock_guard<std::mutex> l(m_cam_mutex); return win().cam; }
    void   set_camera(const Camera &c) { std::lock_guard<std::mutex> l(m_cam_mutex); win().cam = c; m_dirty = true; }
    void request_redraw() { m_dirty = true; }
    bool set_hover_icon(int icon) { return win().hover_icon.exchange(icon) != icon; }   // IP.4: true when it changed
    bool labels_shown() const { return m_show_labels; }   // GLCanvas3D::m_labels.is_shown()
    // round 5b, tests: the active gizmo's grabbers on screen (px), as a finger takes them
    std::vector<std::pair<int, Slic3r::Vec2d>> gizmo_grabbers();
    void request_snapshot() { m_revision = ~0u; m_dirty = true; }   // the gizmo changed: planes / boxes again
    // GLCanvas3D's section view, shared by Prepare and Preview (the canvas toolbar's button and panel)
    nlohmann::json section_view();
    void           set_section_ratio(double ratio);
    void           toggle_section_view();
    void           align_section_view();
    // the frame's cut (_get_volumes_clipping_plane: a painter's object clipper or the section view): a point p is
    // cut away when n.p > d; false when nothing is cut
    bool           clipping_plane(Slic3r::Vec3d &n, double &d);

private:
    bool              m_bed_stale{false};
    bool              m_bed_model_bbl{false};  // a Bambu bed model (bbl-3dp-*.stl): offset as Bed3D does     // the frame could not read the bed (engine busy)
    void snapshot();
    // InstancesHider: the painting tools, Brim ears, Mesh boolean and Cut show the edited instance only. True: some went
    static bool hide_for_tool(std::vector<RenderVolume> &vols);
    // round 6: the engine lock for a pick. Free: taken (the copy then follows the model). Busy and the copy as new as the
    // model: not taken, the copy answers. Busy and the copy older: waited for (wait), at most kPickWaitMs; stale = true
    // when it is still busy then (the caller answers busy)
    std::unique_lock<std::recursive_mutex> pick_lock(bool wait, bool &stale);
    void upload();
    void draw_bed(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj);
    void update_bed_assets();
    void update_imex();
    void update_plate_flags();   // PartPlate's lock and has_plate_settings, for the icons (under the core lock)
public:
    // round 6 (Metal): PartPlate::calc_vertex_for_icons' slot rectangles, the icon file of a slot, Bed_2D's grid
    // icons: 0 delete, 1 orient, 2 arrange, 3 lock, 4 settings, 5 move to front, 6 the IDEX mode, 7 the name's edit icon,
    // 8 the filament grouping of a two-nozzle Bambu printer (dual): it takes the slot before "move to front"
    static constexpr int PLATE_ICON_GROUPING = 8;
    static int                  plate_icon_slot(int icon, bool dual) { return icon == PLATE_ICON_GROUPING ? 5 : dual && (icon == 5 || icon == 6) ? icon + 1 : icon; }
    static Slic3r::BoundingBoxf plate_icon_rect(const Slic3r::BoundingBoxf &bed, int icon, bool dual);
    static const char          *plate_icon(int icon);
    bool                        plates_have_grouping() const { return m_plate_grouping; }
    static void                 plate_grid(const Slic3r::Pointfs &shape, Slic3r::Polylines &thin, Slic3r::Polylines &bold);
    // PartPlate::generate_plate_name_texture / calc_vertex_for_plate_name_edit_icon: the plate's name label above its
    // top-left corner (aspect: the label's width over its height) and the edit icon right after it, on the bed plane
    static Slic3r::BoundingBoxf plate_name_rect(const Slic3r::BoundingBoxf &bed, float aspect);
    static Slic3r::BoundingBoxf plate_number_rect(const Slic3r::BoundingBoxf &bed);   // PartPlate::calc_vertex_for_number
    static Slic3r::BoundingBoxf plate_name_edit_rect(const Slic3r::BoundingBoxf &bed, float aspect);
    // the renderer reports each label's aspect once it has drawn it; picking finds the label from then on
    void set_plate_name_aspect(size_t plate, float aspect);
private:
    void draw_imex_ghosts(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj);
    std::mutex                m_imex_mutex;
    std::vector<ImexOverlay>  m_imex;          // per plate
    std::vector<std::string>  m_imex_kind;           // the mode icon of each plate
    std::string               m_imex_key;
    std::vector<ImexMarkers>  m_imex_markers;          // per plate (under m_imex_mutex)
    std::string               m_marker_file;
    std::shared_ptr<const Slic3r::TriangleMesh> m_marker_mesh;   // the tool marker (under m_imex_mutex)
    std::shared_ptr<const Slic3r::TriangleMesh> m_box_mesh;      // the IDEX/IQEX toolhead box
    Slic3r::Vec2f             m_box_size{0, 0};
    std::atomic<bool>         m_show_toolhead_boxes{true};
    std::atomic<bool>         m_free_camera{false};      // Preferences > Control "Use free camera" (use_free_camera)
    std::atomic<bool>         m_fxaa{false};             // T29: Preferences > Graphics "FXAA" (opengl_fxaa_enabled)
    void draw_tool_markers(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj);
public:
    // T34: the tool marker(s) and toolhead boxes as Mesh items (render thread; empty unless the Preview shows a marker)
    void record_tool_markers(GizmoDrawList &out);
private:
    void draw_volumes(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj);
    void draw_shadows(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj);
    void update_clipping_plane();
    void draw_section_caps(const std::vector<RenderVolume> &vols, unsigned revision, const Slic3r::Transform3d &gizmo, const Eigen::Matrix4f &vp);
    // the collision volumes' prisms and the object parts inside a keep-out region, world triangles (engine lock held)
    void collision_previews(std::vector<float> &prisms, std::vector<float> &hits);
    const std::vector<float> &section_caps(const std::vector<RenderVolume> &vols, unsigned revision, const Slic3r::Transform3d &gizmo);
    // GLVolume::SinkingContours: the white band where each sinking model part meets the bed, world triangles (render thread)
    const std::vector<float> &sinking_contours(const std::vector<RenderVolume> &vols, unsigned revision);
    // GLCanvas3D::SequentialPrintClearance (Validation.cpp): world triangles and line segments to draw (render thread)
    void sequential_clearance(const std::vector<RenderVolume> &vols, unsigned revision, const Slic3r::Transform3d &gizmo, std::vector<float> &fill,
                              std::vector<float> &lines, std::vector<float> &heights, bool &filled);
    std::mutex                m_section_mutex;
    double                    m_section_ratio{0}, m_section_last{0};
    Slic3r::Vec3d             m_section_normal{Slic3r::Vec3d::Zero()};   // zero until first aimed
    bool                      m_clp_on{false}, m_clp_section{false};       // the cut, and whether it is the section view's
    Slic3r::Vec3d             m_clp_n{0, 0, 1};
    double                    m_clp_d{0};
    std::string               m_caps_key;
    std::vector<float>        m_caps;   // the section view's cut faces (MeshClipper::render_cut), world triangles
    std::vector<float>        m_sink_tris;   // sinking_contours, for m_sink_rev
    unsigned                  m_sink_rev{~0u};
    unsigned                  m_clear_rev{~0u};   // sequential_clearance's instance hulls (and tops) for this revision
    std::map<std::pair<int, int>, std::pair<Slic3r::Polygon, double>> m_clear_hulls;
    Slic3r::Transform3d drawn_matrix(const RenderVolume &r, unsigned revision, const Slic3r::Transform3d &gizmo) const;
    std::vector<float>        m_plate_mask;   // the shown plates' triangles at z = 0 (the plate shadow)
    Slic3r::BoundingBoxf3     m_plates_box;

    std::mutex                m_cam_mutex;       // every window's camera
    std::deque<Window>        m_windows;         // never shrinks: a closed window's place is taken by the next one
    std::mutex                m_windows_mutex;   // the list and Window::used; taken alone or inside m_cam_mutex
    std::atomic<Window *>     m_active{nullptr};
    Window                   &win() const;       // the window this thread is bound to (Use), else the active one
    std::vector<Window *>     windows();         // the open ones
    void                      update_preview_shown();
    std::mutex                m_scene_mutex;
    std::vector<RenderVolume> m_volumes;
    unsigned                  m_volumes_revision{0};
    std::atomic<unsigned>     m_revision{~0u};
    std::atomic<unsigned>     m_cad_revision{0};   // T72: the Design view's bodies are shown (cad_view::revision()), 0 the plates
    bool                      m_dirty{true};
    std::atomic<bool>         m_show_overhang{false}, m_show_labels{false}, m_show_wireframe{false}, m_show_xray{false};
    std::atomic<bool>         m_show_navigator{true}, m_show_outline{false};
    std::atomic<bool>         m_navigator_touch{true};   // round 6: Metal draws the navigator, so its zone takes touches
    std::atomic<bool>         m_show_axes{true}, m_show_gridlines{true}, m_focus_mode{false}, m_auto_perspective{false};
    bool                      m_assemble_first{true};
    void                      set_type(bool ortho);         // under m_cam_mutex
    void                      auto_type(bool ortho);
    std::atomic<float>        m_overhang_normal_z{-0.5f};
    Slic3r::BoundingBoxf3     m_current_plate_box;
    Slic3r::Vec3f             m_up_direction{0.f, 0.f, 1.f};   // build_plate_tilt_up_direction, cached by update_view_presets
    bool                      m_gl_ready{false};
    std::string               m_bed_key;
    unsigned                  m_bed_texture{0};
    std::shared_ptr<const Slic3r::TriangleMesh> m_bed_model;
    std::atomic<bool>         m_plate_grouping{false};   // PartPlate's dual_bbl: the plates show the filament grouping icon
    std::vector<bool>         m_plate_locked, m_plate_has_settings;
    std::vector<std::string>  m_plate_names;          // the label's text ("Untitled" for an unnamed plate)
    std::vector<float>        m_plate_name_aspect;    // under m_imex_mutex
    // round 6 (Metal): the bed texture's pixels as update_bed_assets loaded them (the GLES texture is GL's), and their revision
    std::vector<unsigned char> m_bed_rgba;
    int                       m_bed_rgba_w{0}, m_bed_rgba_h{0};
    unsigned                  m_bed_rgba_rev{0};
    std::pair<int, int>       m_pressed_icon{-1, -1};
    // drag
    bool                      m_dragging{false};
    bool                      m_gizmo_drag{false};
    int                       m_ring_kind{0};   // the emboss ring dragged: 1 text, 2 SVG
    bool                      m_painting{false};
    bool                      m_tex_adjust{false};   // a drag of the texture displacement's placement handle
    bool                      m_ear_drag{false};
    int                       m_text_drag{0};   // 1: the Text gizmo's volume, 2: the SVG gizmo's
    // a finished drag stays applied until the engine's commit changes the model revision
    Slic3r::Transform3d       m_pending{Slic3r::Transform3d::Identity()};
    unsigned                  m_pending_revision{~0u};
    Slic3r::Vec3d             m_drag_start_world, m_drag_delta{0, 0, 0};
    int                       m_tower_drag{-1};        // the plate whose prime tower the finger moves
    int                       m_pending_tower{-1};
    double                    m_drag_z{0};
};

// T7: the rectangle selection's dashed outline (selection.rect_preview) in the ImGui frame (RectSelection.cpp)
void selection_rectangle_content(int width, int height);

} // namespace orca
