// The transform gizmos of the 3D view (GLGizmosManager): Move, Rotate, Scale and Lay on face, drawn and dragged
// natively like GLGizmoMove3D / GLGizmoRotate3D / GLGizmoScale3D / GLGizmoFlatten. Their input panels
// (GizmoObjectManipulation) are Compose; the commands they use are registered in GizmoCommands.cpp.
#pragma once
#include <mutex>
#include <string>
#include <vector>

#include <Eigen/Geometry>
#include <nlohmann/json.hpp>

#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/Point.hpp"
#include "libslic3r/ExPolygon.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/TriangleMesh.hpp"
#include <array>
#include <cfloat>
#include <functional>
#include <map>
#include <memory>

namespace orca {

struct Camera;
struct RenderVolume;

// round 5b: what Gizmos::render draws, as a list for the Metal renderer (the GLES build draws it at once). World
// points; the meshes with their matrices; and the depth clears the desktop's on_render() does, so the gizmos are drawn
// over the scene. Lines are segment pairs, triangles are triples.
struct GizmoDrawList
{
    // Ndc (round 6 T12): triangles already in GL normalized device coordinates (x, y; z ignored), drawn without depth,
    // as the desktop's screen-space overlays (GLGizmoMeasure's dimensioning, ss_to_ndc_matrix)
    // Shader (T64): a mesh drawn with one of Texture displacement's shaders (Painter::ShaderMesh), see ShaderDraw
    enum Kind { ClearDepth, Lines, Triangles, Mesh, Ndc, Shader };
    struct ShaderDraw
    {
        std::string                                      shader;     // texture_displacement_shaded, .._uvcheck, flat
        std::shared_ptr<const std::vector<float>>        data;       // P3N3T2, un-indexed triangles
        std::map<std::string, std::vector<float>>        uniforms;   // by GLSL name, the ints as floats
        struct Texture { std::shared_ptr<const std::vector<unsigned char>> rgba; int w{0}, h{0}; };
        std::map<int, Texture>                           textures;   // by texture unit
        int                                              wrap{0};    // the GL wrap mode of unit 0 (0: GL's default)
    };
    struct Item
    {
        Kind                                        kind{Lines};
        std::vector<Slic3r::Vec3f>                  pts;
        std::shared_ptr<const Slic3r::TriangleMesh> mesh;
        Slic3r::Transform3d                         matrix{Slic3r::Transform3d::Identity()};
        std::array<float, 4>                        color{{1, 1, 1, 1}};
        // round 6 T12, the tools drawn after the scene (Simplify, Mesh Boolean, Brim Ears, Measure):
        bool depth{true};    // false: glDisable(GL_DEPTH_TEST), neither tested nor written
        bool cull{true};     // Mesh: false draws the back faces too (glDisable(GL_CULL_FACE))
        bool wire{false};    // Mesh: its triangle edges as lines in `color`, depth LEQUAL (GLGizmoSimplify's wireframe)
        // round 6, the painting gizmos (Painter::render: mm_gouraud's uniforms and the GL state around each draw):
        size_t first{0}, count{0};                    // Mesh: triangles [first, first + count) only (count 0: all)
        float  bias{0.f};                             // Mesh: glPolygonOffset(bias, bias), pulled toward the eye when < 0
        bool   depth_write{true};                     // false: depth tested, not written (glDepthMask(GL_FALSE))
        bool   edges{false};                          // Mesh: mm_gouraud's show_wireframe, the edges over the shaded fill
        std::array<float, 4> clip{{0.f, 0.f, 1.f, FLT_MAX}};   // Mesh: clipping_plane (world), the default cuts nothing
        std::array<float, 2> slope{{0.f, 0.f}};                // Mesh: slope.actived, slope.normal_z
        std::shared_ptr<const ShaderDraw> shader;              // Shader: with matrix, clip, bias and depth_write above
    };
    std::vector<Item> items;
    Item &add(Kind k, const std::array<float, 4> &c)
    {
        items.emplace_back();
        items.back().kind  = k;
        items.back().color = c;
        return items.back();
    }
};

// GLGizmoCut3D::get_connector_mesh
indexed_triangle_set cut_connector_mesh(const Slic3r::CutConnectorAttributes &a, float space, float bulge);

class Gizmos
{
public:
    static Gizmos &get();

    void               set_active(const std::string &name);   // "", "move", "rotate", "scale", "flatten"
    std::string        active();
    // GizmoObjectManipulation::m_coordinates_type, which the Move arrows follow: "world", "instance" or "local"
    void               set_coords(const std::string &c);
    // GLGizmosManager::m_current: the name of any open tool (gizmo.set), "" when none; Selection::render draws the
    // selection box only then (!is_running())
    void               set_open(const std::string &n) { std::lock_guard<std::mutex> l(m_mutex); m_open = n; }
    bool               any_open() { std::lock_guard<std::mutex> l(m_mutex); return !m_open.empty(); }
    // the selection's box in the current reference system: its axes and centre (frame) and half size; false if empty
    bool               selection_frame(const std::vector<RenderVolume> &vols, unsigned revision, Slic3r::Transform3d &frame, Slic3r::Vec3d &half);
    std::string        coords() { std::lock_guard<std::mutex> l(m_mutex); return m_coords; }
    void               set_ui_scale(float s) { m_ui_scale = s; }
    float              ui_scale() const { return m_ui_scale; }
    double inv_zoom(const Camera &cam) const;   // GLGizmoBase::INV_ZOOM: world units per pixel at the target
    float  grabber_px() const { return 16.f * m_ui_scale; }   // Grabber::FixedGrabberSize (dp)
    float  touch_px() const { return 28.f * m_ui_scale; }     // how far from a grabber a finger still takes it

    // GLGizmoCut3D: the cut plane of the selected instance (world centre + rotation), set up by update_planes()
    struct CutPlane
    {
        bool                  valid{false};
        int                   obj{-1}, inst{0};
        Slic3r::Vec3d         center{0, 0, 0}, bb_center{0, 0, 0};
        Slic3r::Transform3d   rotation{Slic3r::Transform3d::Identity()};
        Slic3r::BoundingBoxf3 box;
        double                radius{0};
        std::shared_ptr<const std::vector<Slic3r::Vec3d>> hull;   // the solid parts' convex hull points in the world: how far the plane may move
        // dovetail mode: the groove plane mesh (GroovePlane), grey part colours, red when the groove is invalid
        bool                  groove{false}, valid_groove{true};
        std::shared_ptr<const Slic3r::TriangleMesh> groove_mesh;
    };
    void               set_cut_groove(bool groove, std::shared_ptr<const Slic3r::TriangleMesh> mesh, bool valid);
    // the cut connectors being edited (ModelObject::cut_connectors, copied for drawing) and the cross section
    struct CutEdit
    {
        bool                                editing{false};
        std::vector<Slic3r::CutConnector>   connectors;   // pos relative to the instance offset, like the desktop
        std::vector<bool>                   selected;
        std::vector<bool>                   invalid;      // m_invalid_connectors_idxs
        Slic3r::ExPolygons                  section;      // in the plane frame (scaled), for is_projection_inside_cut
        Slic3r::Transform3d                 to_plane{Slic3r::Transform3d::Identity()};
        Slic3r::Vec3d                       offset{0, 0, 0};   // instance offset
        float                               snap_space{0.3f}, snap_bulge{0.15f};
    };
    void               set_cut_edit(CutEdit e);
    // GLGizmoCut3D::PartSelection: the parts of the cut, drawn in the upper / lower colours in place of the object
    struct CutPart { std::shared_ptr<const Slic3r::TriangleMesh> mesh; Slic3r::Transform3d matrix; bool upper{true}, modifier{false}; };
    void               set_cut_parts(int obj, std::vector<CutPart> parts);
    bool               cut_parts_hide(int obj);
    CutEdit            cut_edit();
    CutPlane           cut_plane();
    void               set_cut_plane(const Slic3r::Vec3d &center, const Slic3r::Transform3d &rotation);
    void               reset_cut_plane();
    // GLGizmoCut3D::flip_cut_plane: the plane turned over (m_rotation_m * rotation about X by 180 degrees)
    void               flip_cut_plane();
    // the CutPlane raycaster: the ray (o, d) hits the drawn plate (its_make_frustum_dowel(1.5 * radius, ..., 4), a square
    // with its corners at 45 degrees) at distance t; not while connectors are edited (the plate is hidden)
    bool               cut_plane_hit(const Slic3r::Vec3d &o, const Slic3r::Vec3d &d, double &t);
    // GLGizmoCut3D::process_cut_line (Shift + drag on the desktop): a drag that does not take a grabber draws the line
    void               set_cut_line_mode(bool on) { std::lock_guard<std::mutex> l(m_mutex); m_cut_line_mode = on; }
    bool               cut_line_mode() { std::lock_guard<std::mutex> l(m_mutex); return m_cut_line_mode; }
    // the colour clip plane of the gouraud shader while cutting: normal (pointing down) + offset, for the cut object
    bool               color_clip(int obj, float plane[4]);
    // the clipping plane (hides what is above it) of the cut object while connectors are edited
    bool               clip(int obj, float plane[4]);

    // GLGizmoEmboss / GLGizmoSVG m_rotate_gizmo: the ring around the text / SVG volume's own Z axis (GLGizmoRotate in
    // local coordinates, grabber upward). frame: the volume's world rotation with the ring centre as translation.
    void               set_emboss_ring(bool on, const Slic3r::Transform3d &frame, double radius);
    void               set_emboss_ring_hidden(bool hidden) { std::lock_guard<std::mutex> l(m_mutex); m_ring.hidden = hidden; }
    bool               emboss_ring_drag_start(const Camera &cam, double px, double py);
    bool               emboss_ring_dragging() { std::lock_guard<std::mutex> l(m_mutex); return m_ring.dragging; }
    // iOS test hook (round 5b): the ring's grabber on screen (px); false while no ring is shown
    bool               emboss_ring_grabber(const Camera &cam, Slic3r::Vec2d &out);

    // GL thread, after the volumes, on top of them (the gizmos clear the depth buffer like on_render())
    // round 5b: with out, nothing is drawn; the draw calls are recorded for the Metal renderer
    void render(const std::vector<RenderVolume> &vols, unsigned revision, const Camera &cam, const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj,
                GizmoDrawList *out = nullptr);
    // round 5b, tests: the active Move / Rotate / Scale gizmo's grabbers as drag_start takes them (id, screen px)
    void grabbers(const std::vector<RenderVolume> &vols, unsigned revision, const Camera &cam, std::vector<std::pair<int, Slic3r::Vec2d>> &out);
    static Slic3r::Vec2d project_point(const Camera &cam, const Slic3r::Vec3d &world);   // screen px, as the hit tests
    // round 6: the Move / Rotate / Scale grabber a press at (px, py) would take (drag_start's choice, a Rotate circle
    // included), or -1; pick reports it as kind "gizmo"
    int  grabber_at(const std::vector<RenderVolume> &vols, unsigned revision, const Camera &cam, double px, double py);
    // the flatten planes of the selected instance, under the core lock (Viewport::snapshot)
    void update_planes();

    // UI thread
    bool           drag_start(const std::vector<RenderVolume> &vols, unsigned revision, const Camera &cam, double px, double py);
    void           drag_move(const Camera &cam, double px, double py);
    nlohmann::json drag_end();
    bool           dragging() { std::lock_guard<std::mutex> l(m_mutex); return m_drag.grabber >= 0; }
    // applied (premultiplied, world) to the selected volumes while a grabber is dragged
    Slic3r::Transform3d drag_transform();
    // Lay on face: the plane under the finger, {obj, inst, normal} or null
    nlohmann::json pick_plane(const Camera &cam, double px, double py);
    void           set_pressed_plane(int i) { std::lock_guard<std::mutex> l(m_mutex); m_pressed_plane = i; }

private:
    struct SelBox
    {
        bool                   valid{false};
        Slic3r::BoundingBoxf3  box;          // world
        Slic3r::Vec3d          center;
        double                 sphere{0};    // Selection::get_bounding_sphere radius
        // Selection::get_bounding_box_in_current_reference_system: the axes of the panel's coordinate system (World,
        // Object = the instance, Part = the volume; rotation only) with the centre of the box along them as the
        // translation, and the box's half size along those axes. World: identity axes, the world box.
        Slic3r::Transform3d    frame{Slic3r::Transform3d::Identity()};
        Slic3r::Vec3d          half{0, 0, 0};
    };
    SelBox selection_box(const std::vector<RenderVolume> &vols, unsigned revision);
    // the grabbers drag_start takes: id, world point, penalty (a grabber wins over the rotate circle, also a handle)
    void   each_grabber(const SelBox &box, double iz, const std::function<void(int, const Slic3r::Vec3d &, double)> &f) const;
    Slic3r::Transform3d transform_locked() const;

    struct Drag
    {
        int           grabber{-1};   // move: axis; rotate: axis; scale: 0..9 as GLGizmoScale3D
        SelBox        start;
        Slic3r::Vec3d start_pos{0, 0, 0};      // the dragged point at start (m_starting_drag_position)
        Slic3r::Vec3d plane_normal{0, 0, 1};
        double        start_angle{0};
        double        value{0};               // displacement, angle or ratio
        double        inv_zoom{1};
        bool          ctrl{false};            // scale: Control held as the drag started (single-sided)
        Slic3r::Transform3d cut_rotation{Slic3r::Transform3d::Identity()};
    };

    struct EmbossRing
    {
        bool                on{false}, hidden{false}, dragging{false};
        Slic3r::Transform3d frame{Slic3r::Transform3d::Identity()};
        double              radius{0};
        double              value{0};   // the angle dragged, from the upward grabber
    };
    EmbossRing   m_ring;

    std::mutex   m_mutex;
    std::string  m_active;
    float        m_ui_scale{1};
    Drag         m_drag;
    SelBox       m_box;          // cached for m_box_revision
    unsigned     m_box_revision{~0u};
    std::string  m_coords{"world"};
    std::string  m_open;

    struct Plane
    {
        Slic3r::Vec3d              normal;    // object coordinates
        std::vector<Slic3r::Vec3d> outline;   // mesh coordinates, convex, smoothed (update_planes)
    };
    CutPlane             m_cut;
    bool                 m_cut_line_mode{false};
    Slic3r::Vec3d        m_line_beg{0, 0, 0}, m_line_end{0, 0, 0}, m_line_dir{0, 0, 1};
    CutEdit              m_cut_edit;
    std::vector<CutPart> m_cut_parts;
    int                  m_cut_parts_obj{-1};
    int                  m_planes_obj{-1}, m_planes_inst{-1};
    Slic3r::Transform3d  m_planes_matrix{Slic3r::Transform3d::Identity()};   // instance matrix
    std::vector<Plane>   m_planes;
    int                  m_pressed_plane{-1};
};

} // namespace orca
