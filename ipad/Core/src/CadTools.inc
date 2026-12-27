// T72: the Design tool's model tools (Extrude, Fillet, Hole, …) in the 3D view, part of CadSketch.cpp: the tool's card
// as a candidate feature, its live preview, the drag handles, and what a tap on the solid fills in. The desktop does
// this in DesignPanel (open_tool, build_candidate, refresh_preview, the update_*_gizmo functions, confirm_tool).

using FT = CadFeatureType;

const char *const kToolTitles[] = {L("Sketch"), L("Extrude"), L("Fillet"), L("Chamfer"), L("Hole"), L("Thread"), L("Shell"), L("Revolve"), L("Sweep"), L("Pattern"),
    L("Plane"), L("Loft"), L("Draft"), L("Import"), L("Boolean"), L("Cut"), L("Mirror"), L("Axis"), L("Coordinate system"), L("Helix"), L("Transform"), L("Thicken"),
    L("Project"), L("Delete Face"), L("Rib"), L("Surface Extrude"), L("Surface Revolve"), L("Thicken Surface"), L("Surface Offset"), L("Surface Loft"),
    L("Surface Fill"), L("Mate")};
static_assert(int(FT::Mate) + 1 == int(std::size(kToolTitles)), "one title for each feature type");

std::string text_of(const char *format, ...)
{
    char buf[512];
    va_list v; va_start(v, format); vsnprintf(buf, sizeof buf, format, v); va_end(v);
    return buf;
}

// a face's plane at its centre. Its normal points into the solid for a hole, out of it for the push/pull arrow
SketchPlane face_frame(const TopoDS_Face &face, bool inward)
{
    SketchPlane p;
    p.origin = GeometryEngine::face_centroid_world(face);
    p.normal = GeometryEngine::face_normal_world(face).normalized() * (inward ? -1. : 1.);
    Vec3d x(0, 0, 0); double best = 0;   // along the longest straight side, so x and y read as distances from the sides
    for (const TopoDS_Edge &e : GeometryEngine::edges_of_face(face)) {
        const std::vector<Vec3d> pts = GeometryEngine::sample_edge_world(e);
        if (pts.size() < 2) continue;
        Vec3d d = pts.back() - pts.front();
        d -= p.normal * d.dot(p.normal);
        if (const double len = d.norm(); len > best) { best = len; x = d / len; }
    }
    if (best < 1e-9) x = (std::abs(p.normal.z()) < 0.9 ? Vec3d(0, 0, 1) : Vec3d(1, 0, 0)).cross(p.normal).normalized();
    p.x_axis = x;
    p.y_axis = p.normal.cross(x).normalized();
    return p;
}

SketchPlane placed(SketchPlane p, const Transform3d &t)
{
    p.origin = t * p.origin;
    p.normal = (t.linear() * p.normal).normalized();
    p.x_axis = (t.linear() * p.x_axis).normalized();
    p.y_axis = (t.linear() * p.y_axis).normalized();
    return p;
}

// the matrix the kernel's Transform builds: the turn about the pivot, then the move
Transform3d xf_compose(const CadFeature &f)
{
    Transform3d r = Transform3d::Identity();
    if (std::abs(f.xf_angle_deg) > 1e-12 && f.xf_axis.norm() > 1e-9)
        r = Transform3d(Eigen::Translation3d(f.xf_pivot)) * Transform3d(Eigen::AngleAxisd(f.xf_angle_deg * M_PI / 180., f.xf_axis.normalized())) * Transform3d(Eigen::Translation3d(-f.xf_pivot));
    return Transform3d(Eigen::Translation3d(f.xf_translate)) * r;
}

Vec2d middle_of(const CadFeature &sk, bool construction)
{
    Vec2d sum(0, 0); int n = 0;
    for (const SketchEntity &e : sk.entities) {
        if (e.construction && !construction) continue;
        if (e.type == SketchEntity::Type::Line)         sum += 0.5 * (e.p0 + e.p1);
        else if (e.type == SketchEntity::Type::Point)   sum += e.p0;
        else if (e.type == SketchEntity::Type::BSpline) {
            if (e.ctrl.empty()) continue;
            Vec2d c(0, 0);
            for (const Vec2d &q : e.ctrl) c += q;
            sum += c / double(e.ctrl.size());
        } else                                          sum += e.center;
        ++n;
    }
    if (n == 0) for (const Vec2d &q : sk.profile.points) { sum += q; ++n; }
    return n ? Vec2d(sum / double(n)) : sum;
}

const CadFeature *sketch_at(int i)
{
    const CadDocument &doc = design().m_doc;
    return i >= 0 && i < int(doc.features.size()) && doc.features[i].type == FT::Sketch ? &doc.features[i] : nullptr;
}

bool body_at(int b) { return b >= 0 && b < int(design().m_doc.bodies.size()); }

TopoDS_Face face_at(int b, int face) { return body_at(b) && face >= 0 ? GeometryEngine::face_by_index(design().m_doc.bodies[b].shape, face) : TopoDS_Face(); }

Transform3d pose_of(int b)
{
    const auto &x = design().m_body_xform;
    return b >= 0 && b < int(x.size()) ? x[b] : Transform3d::Identity();
}

BoundingBoxf3 box_of(int b)
{
    const auto &m = design().m_doc.display_body_meshes;
    return b >= 0 && b < int(m.size()) ? m[b].transformed_bounding_box(pose_of(b)) : BoundingBoxf3();
}

// a thread on a hole or a boss: the nearest standard size, by the drilled or the outer diameter
void thread_on(CadFeature &f, const GeometryEngine::CylinderFace &c, int body)
{
    f.plane.origin = c.base;
    f.plane.normal = c.axis.normalized();
    f.plane.x_axis = (std::abs(f.plane.normal.z()) < 0.9 ? Vec3d(0, 0, 1) : Vec3d(1, 0, 0)).cross(f.plane.normal).normalized();
    f.plane.y_axis = f.plane.normal.cross(f.plane.x_axis).normalized();
    f.thread_x = f.thread_y = 0;
    f.thread_internal = c.internal;
    if (c.height > 0) f.thread_height = c.height;
    f.target_body = body;
    const ThreadSpec *best = nullptr; double off = 1e30;
    for (const ThreadSpec &s : thread_standards())
        if (const double e = std::abs((c.internal ? s.minor_diameter_mm() : s.major_diameter_mm) - 2 * c.radius); e < off) { off = e; best = &s; }
    f.thread_radius = best ? 0.5 * best->major_diameter_mm : c.radius;
    if (best) { f.thread_pitch = best->pitch_mm; f.thread_depth = c.internal ? best->internal_depth_mm() : best->thread_depth_mm(); }
}

// the tools a tap on a reference plane gives their plane
bool takes_plane(FT t) { return t == FT::Plane || t == FT::Cut || t == FT::Mirror || t == FT::Helix || t == FT::Hole || t == FT::Thread || t == FT::Pattern; }

// ---- opening: what the picks and the document say (open_tool, build_candidate) ----
void SketchView::tool_defaults(CadFeature &f)
{
    const CadDocument &doc = design().m_doc;
    const int  n    = int(doc.features.size());
    const bool face = sel_body >= 0 && sel_face >= 0;
    std::vector<int> sketches;
    for (int i = 0; i < n; ++i) if (sketch_at(i) && doc.features[i].enabled) sketches.push_back(i);
    const int sk = sketch_at(loop_feature) ? loop_feature : sketch_at(highlight) ? highlight : sketches.empty() ? -1 : sketches.back();
    SketchPlane base = SketchPlane::XY();
    base.origin += doc.modeling_origin;
    if (ref_plane >= 0) plane_target(base);

    f.plane       = base;
    f.target_body = sel_body;
    switch (f.type) {
    case FT::Extrude: {
        f.symmetric = false;
        if (face && loop_feature < 0) { f.sketch_ref = -1; f.extrude_src_face = sel_face; f.mode = BooleanMode::Add; break; }   // push/pull
        f.sketch_ref = sk;
        if (sk < 0) break;
        const CadFeature &s   = doc.features[sk];
        const int         on  = doc.body_touching_sketch(sk);
        if (s.import_on_face)  { f.mode = BooleanMode::Cut; f.flip = true; f.target_body = s.import_face_body; }
        else                   { f.mode = on >= 0 ? BooleanMode::Add : BooleanMode::New; if (f.target_body < 0) f.target_body = on; }
        if (loop_region >= 0 && loop_feature == sk)
            if (auto loop = tool.selected_loop_entities(); !loop.empty()) { f.sketch_ref = -1; f.entities = std::move(loop); f.plane = s.plane; }
        break;
    }
    case FT::Fillet: case FT::Chamfer:
        f.dressup_edge = sel_edges.empty() ? -1 : sel_edges.front();
        f.dressup_edges = sel_edges.size() > 1 ? sel_edges : std::vector<int>{};
        break;
    case FT::Hole:   if (face) hole_on(f, sel_body, sel_face); break;
    case FT::Thread:
        f.thread_major_nominal = true;
        if (body_at(sel_body)) {
            GeometryEngine::CylinderFace c;
            if (face) c = GeometryEngine::cylinder_of_face(face_at(sel_body, sel_face));
            else if (sel_edge >= 0) c = GeometryEngine::circle_of_edge(GeometryEngine::edge_by_index(doc.bodies[sel_body].shape, sel_edge));
            if (c.ok) thread_on(f, c, sel_body);
        }
        break;
    case FT::Shell:  f.shell_face = sel_face; break;
    case FT::Draft:  f.draft_face = sel_face; break;
    case FT::Revolve: case FT::SurfaceRevolve: {
        f.sketch_ref = sk;
        if (sk < 0) break;
        const auto &es = doc.features[sk].entities;   // a lone centerline is the axis
        int axis = -1, lines = 0;
        for (size_t i = 0; i < es.size(); ++i) if (es[i].construction && es[i].type == SketchEntity::Type::Line) { axis = int(i); ++lines; }
        if (lines == 1) f.revolve_axis_entity = axis;
        break;
    }
    case FT::Sweep:
        f.sketch_ref = sk;
        for (int s : sketches) if (s != sk) { f.sweep_path_ref = s; break; }
        break;
    case FT::Loft: case FT::SurfaceLoft: f.loft_profile_refs = sketches; break;
    case FT::SurfaceExtrude: case FT::SurfaceFill: f.sketch_ref = sk; break;
    case FT::Rib: {
        f.rib_sketch_ref = f.sketch_ref = sk;
        if (sk < 0) break;
        const auto &es = doc.features[sk].entities;
        f.rib_entity = loop_feature == sk && loop_entity >= 0 ? loop_entity : 0;
        if (loop_entity < 0) for (size_t i = 0; i < es.size(); ++i) if (!es[i].construction) { f.rib_entity = int(i); break; }
        if (f.target_body < 0) f.target_body = std::max(0, doc.body_touching_sketch(sk));
        break;
    }
    case FT::Pattern: f.pattern_inclusive = true; break;
    case FT::Plane:
        f.plane_base = std::clamp(ref_plane, 0, 2);
        if (face) { f.plane_face_body = sel_body; f.plane_face = sel_face; }
        break;
    case FT::Boolean:
        f.mode = BooleanMode::Add;
        f.target_body = sel_body >= 0 ? sel_body : 0;
        for (int b = 0; b < int(doc.bodies.size()); ++b) if (b != f.target_body) { f.bool_tool_body = b; break; }
        mt.slot = sel_body >= 0 ? 1 : 0;
        break;
    case FT::Cut: {
        f.cut_flip = false;
        f.cut_keep_upper = f.cut_keep_lower = true;
        if (f.target_body < 0) f.target_body = 0;
        const BoundingBoxf3 bb = box_of(f.target_body);
        f.cut_offset = bb.defined ? (bb.center() - f.plane.origin).dot(f.plane.normal) : 0.;   // through the middle
        break;
    }
    case FT::Mirror: case FT::Thicken: case FT::DeleteFace: case FT::Transform: case FT::SurfaceOffset: case FT::ThickenSurface: case FT::Project:
        if (f.target_body < 0 && f.type != FT::Project) f.target_body = 0;
        if (f.type == FT::Thicken || f.type == FT::SurfaceOffset || f.type == FT::ThickenSurface) f.thicken_face = sel_face;
        if (f.type == FT::DeleteFace && face) f.delete_faces = {sel_face};
        if (f.type == FT::Transform && box_of(f.target_body).defined) f.xf_pivot = box_of(f.target_body).center();
        if (f.type == FT::Mirror && ref_plane < 0) { f.plane = SketchPlane::YZ(); f.plane.origin += doc.modeling_origin; }
        if (f.type == FT::Project) { f.project_source_body = std::max(0, sel_body); f.project_face = sel_face; f.project_edges = sel_edges; }
        break;
    case FT::Axis:
        if (face) {
            f.axis_type = GeometryEngine::cylinder_of_face(face_at(sel_body, sel_face)).ok ? AxisType::CylinderCenterline : AxisType::FaceNormal;
            f.axis_body = sel_body; f.axis_face = sel_face;
        } else if (sel_edge >= 0) { f.axis_type = AxisType::AlongEdge; f.axis_body = sel_body; f.axis_edge = sel_edge; }
        break;
    case FT::CoordSys:
        f.coordsys_point = doc.modeling_origin;
        if (face) { f.coordsys_type = CoordSysType::FaceAndDirection; f.coordsys_body = sel_body; f.coordsys_face = sel_face; }
        break;
    case FT::Mate: {
        std::vector<int> cs;
        for (int i = 0; i < n; ++i) if (doc.features[i].type == FT::CoordSys) cs.push_back(i);
        if (!cs.empty())   f.mate_cs_a = cs[0];
        if (cs.size() > 1) f.mate_cs_b = cs[1];
        break;
    }
    default: break;
    }
}

void SketchView::hole_on(CadFeature &f, int body, int face)
{
    const TopoDS_Face fc = face_at(body, face);
    if (fc.IsNull()) return;
    f.plane       = face_frame(fc, true);
    f.target_body = body;
    f.hole_x = f.hole_y = 0;
    mt.bounded = GeometryEngine::face_plane_bounds(fc, f.plane.origin, f.plane.x_axis, f.plane.y_axis, mt.bounds[0], mt.bounds[1], mt.bounds[2], mt.bounds[3]);
}

void SketchView::tool_open(FT type, int index)
{
    if (tool.is_active()) throw std::runtime_error(_u8L("Finish or cancel the sketch first"));
    if (type == FT::Sketch || type == FT::Import) throw std::runtime_error(_u8L("This feature has no tool"));
    if (mt.on || mt.move >= 0) tool_close();
    choosing_plane = false;
    const CadDocument &doc = design().m_doc;
    CadFeature f;
    if (index >= 0) f = doc.features[index];
    else {
        f.type = type;
        tool_defaults(f);
        f.name = _u8L(kToolTitles[int(type)]) + " " + std::to_string(doc.features.size() + 1);
    }
    mt.on = true; mt.index = index; mt.f = std::move(f);
    if (mt.f.type == FT::Transform && body_at(mt.f.target_body)) { mt.posed = mt.f.target_body; mt.base = pose_of(mt.posed); }
    sync_planes();
}

void SketchView::tool_close()
{
    if (mt.posed >= 0 && mt.posed < int(design().m_body_xform.size())) { design().m_body_xform[mt.posed] = mt.base; pose_mesh(mt.posed); }
    mt = ModelTool{};
    tool.clear_move_gizmo();  tool.clear_extrude_gizmo(); tool.clear_datum_gizmo();  tool.clear_helix_gizmo(); tool.clear_rib_gizmo();
    tool.clear_fillet_gizmo(); tool.clear_hole_gizmo();   tool.clear_thread_gizmo(); tool.clear_shell_gizmo(); tool.clear_revolve_gizmo();
    tool.clear_draft_gizmo(); tool.clear_cut_gizmo();     tool.clear_pattern_gizmo();
    tool.set_body_edges_hidden(false);
    sync_planes();
    ++revision;
    changed = true;
    orca::Viewport::get().request_redraw();
}

void SketchView::move_open(int body)   // Move body: placed in the design, no feature
{
    if (tool.is_active()) throw std::runtime_error(_u8L("Finish or cancel the sketch first"));
    if (!body_at(body)) throw std::runtime_error(_u8L("Pick a body first"));
    if (tool_busy()) tool_close();
    mt.move = mt.posed = body;
    mt.base = pose_of(body);
    const BoundingBoxf3 bb = box_of(body);
    tool.set_move_gizmo(body, bb.center(), mt.base, 0.5 * bb.size().norm());
    mt.status = _u8L("Drag arrows to move, rings to rotate");
    changed = true;
    orca::Viewport::get().request_redraw();
}

// ---- the preview (refresh_preview) ----
void SketchView::tool_pose()   // the Transform tool moves the body itself
{
    if (mt.f.target_body != mt.posed) {
        if (mt.posed >= 0 && body_at(mt.posed)) { design().m_body_xform[mt.posed] = mt.base; pose_mesh(mt.posed); }
        mt.posed = body_at(mt.f.target_body) ? mt.f.target_body : -1;
        if (mt.posed >= 0) mt.base = pose_of(mt.posed);
    }
    if (mt.posed < 0) return;
    Transform3d t = mt.base;
    if (!mt.f.xf_copy) t = xf_compose(mt.f) * tool_undo() * mt.base;
    design().m_body_xform[mt.posed] = t;
    pose_mesh(mt.posed);
}

Transform3d SketchView::tool_undo() const   // the edited Transform is already in the body's shape
{
    const CadDocument &doc = design().m_doc;
    if (mt.index < 0 || mt.index >= int(doc.features.size()) || doc.features[mt.index].xf_copy) return Transform3d::Identity();
    return Transform3d(xf_compose(doc.features[mt.index]).inverse());
}

void SketchView::tool_preview()
{
    if (!mt.on) return;
    const CadDocument &doc = design().m_doc;
    CadFeature        &f   = mt.f;
    mt.due  = false;
    mt.ok   = false;
    mt.hide = false;
    mt.ghost.reset();
    mt.status.clear();
    if (f.type == FT::Mirror) f.mode = f.mirror_keep_original ? BooleanMode::New : BooleanMode::Add;
    auto ready = [&](const std::string &s) { mt.ok = true; mt.status = s; };
    auto wants = [&](const std::string &s) { mt.status = s; };
    switch (f.type) {
    case FT::Transform:
        tool_pose();
        if (mt.posed < 0) wants(_u8L("Tap a body to move"));
        else ready(text_of("%.2f, %.2f, %.2f mm, %.2f°", f.xf_translate.x(), f.xf_translate.y(), f.xf_translate.z(), f.xf_angle_deg));
        break;
    case FT::Plane:    ready(_u8L("Plane ready")); break;
    case FT::Axis:     ready(_u8L("Axis ready")); break;
    case FT::CoordSys: ready(_u8L("Coordinate system ready")); break;
    case FT::Helix:    ready(_u8L("Helix ready")); break;
    case FT::Project:
        if (!body_at(f.project_source_body)) wants(_u8L("Tap a face or an edge of a solid"));
        else ready(_u8L("Project ready"));
        break;
    default: {
        if (f.type == FT::Mate) {
            const int cs = int(std::count_if(doc.features.begin(), doc.features.end(), [](const CadFeature &x) { return x.type == FT::CoordSys; }));
            if (cs < 2)                     { wants(_u8L("Mate needs two coordinate systems — create them first")); break; }
            if (f.mate_cs_a == f.mate_cs_b) { wants(_u8L("Mate: A and B must be different coordinate systems")); break; }
        }
        std::string err;
        std::vector<TriangleMesh> bodies;
        bool ok;
        if (mt.index >= 0) {
            CadDocument tmp = doc;
            ok = tmp.replace_feature(mt.index, f);
            if (ok) bodies = std::move(tmp.display_body_meshes); else err = tmp.error;
        } else {
            TriangleMesh all;
            ok = doc.preview(f, all, bodies, err);
        }
        if (!ok) { mt.status = text_of(_u8L("Invalid: %s").c_str(), err.c_str()); break; }
        TriangleMesh ghost;
        for (size_t b = 0; b < bodies.size(); ++b) { bodies[b].transform(pose_of(int(b))); ghost.merge(bodies[b]); }
        ready(text_of(_u8L("Preview — %zu triangle(s)").c_str(), ghost.its.indices.size()));
        mt.hide = f.type == FT::Fillet || f.type == FT::Chamfer || f.type == FT::Draft || f.type == FT::Hole || f.type == FT::Mate ||
                  mt.index >= 0;   // an edit: the ghost is the whole design as it would be, a smaller one would lie unseen inside the old
        if (!ghost.empty()) mt.ghost = std::make_shared<const TriangleMesh>(std::move(ghost));
    }
    }
    tool.set_body_edges_hidden(mt.hide);
    tool_gizmo();
    ++revision;
    changed = true;
    orca::Viewport::get().request_redraw();
}

// a handle moved or a tap changed the card: the kernel builds the preview on the engine's thread, once for all the
// moves that came meanwhile
void SketchView::tool_touched()
{
    changed = true;
    mt.due  = true;
    if (posted) return;
    posted = true;
    orca::Core::call_after([] {
        std::lock_guard<std::recursive_mutex> l(orca::Core::get().mutex);
        SketchView &v = view();
        v.posted = false;
        if (!v.mt.on || !v.mt.due) return;
        try { v.tool_preview(); } catch (const std::exception &e) { v.mt.ok = false; v.mt.status = e.what(); }
        v.publish();
    });
}

// ---- the handles (update_*_gizmo) ----
void SketchView::tool_gizmo()
{
    const CadDocument &doc = design().m_doc;
    const CadFeature  &f   = mt.f;
    const CadFeature  *sk  = sketch_at(f.sketch_ref);
    const BoundingBoxf3 bb = box_of(f.target_body);
    switch (f.type) {
    case FT::Extrude: case FT::SurfaceExtrude: {
        SketchPlane pl; Vec2d c(0, 0);
        if (sk)                              { pl = sk->plane; c = middle_of(*sk, true); }
        else if (!f.entities.empty())        { pl = f.plane;   c = middle_of(f, true); }
        else if (f.extrude_src_face >= 0) {
            const int         b  = f.target_body >= 0 ? f.target_body : int(doc.bodies.size()) - 1;
            const TopoDS_Face fc = face_at(b, f.extrude_src_face);
            if (fc.IsNull()) { tool.clear_extrude_gizmo(); break; }
            pl = placed(face_frame(fc, false), pose_of(b));
        } else { tool.clear_extrude_gizmo(); break; }
        tool.set_extrude_gizmo(pl, c, f.distance, f.distance2, f.type == FT::Extrude && f.extrude_end == ExtrudeEnd::TwoSided, f.flip);
        break;
    }
    case FT::Fillet: case FT::Chamfer:
        if (f.dressup_edge >= 0 && bb.defined) tool.set_fillet_gizmo(bb.center(), f.dressup_size); else tool.clear_fillet_gizmo();
        break;
    case FT::Hole:
        tool.set_hole_face_bounds(mt.bounded, mt.bounds[0], mt.bounds[1], mt.bounds[2], mt.bounds[3]);
        tool.set_hole_gizmo(f.plane, f.hole_x, f.hole_y, f.hole_diameter, f.hole_depth, f.hole_through);
        break;
    case FT::Thread: tool.set_thread_gizmo(f.plane, f.thread_x, f.thread_y, f.thread_radius, f.thread_height); break;
    case FT::Shell: case FT::Draft: case FT::Thicken: case FT::SurfaceOffset: case FT::ThickenSurface: {
        const int         face = f.type == FT::Shell ? f.shell_face : f.type == FT::Draft ? f.draft_face : f.thicken_face;
        const TopoDS_Face fc   = face_at(f.target_body, face);
        if (fc.IsNull()) { tool.clear_shell_gizmo(); tool.clear_draft_gizmo(); tool.clear_extrude_gizmo(); break; }
        const SketchPlane pl = placed(face_frame(fc, false), pose_of(f.target_body));
        if (f.type == FT::Shell)      tool.set_shell_gizmo(pl.origin, -pl.normal, f.shell_thickness);
        else if (f.type == FT::Draft) tool.set_draft_gizmo(pl.origin, pl.normal, f.draft_angle);
        else tool.set_extrude_gizmo(pl, Vec2d(0, 0), f.type == FT::SurfaceOffset ? f.plane_offset : f.thicken_thickness, 0, false, f.type != FT::SurfaceOffset && f.thicken_flip);
        break;
    }
    case FT::Revolve: case FT::SurfaceRevolve: {
        if (!sk) { tool.clear_revolve_gizmo(); break; }
        Vec3d o = sk->plane.origin, d = f.revolve_axis == 1 ? sk->plane.y_axis : sk->plane.x_axis;
        if (f.revolve_axis_entity >= 0 && f.revolve_axis_entity < int(sk->entities.size())) {
            const SketchEntity &e = sk->entities[f.revolve_axis_entity];
            const Vec2d         v = e.p1 - e.p0;
            o = sk->plane.origin + e.p0.x() * sk->plane.x_axis + e.p0.y() * sk->plane.y_axis;
            if (v.norm() > 1e-9) d = v.x() * sk->plane.x_axis + v.y() * sk->plane.y_axis;
        }
        tool.set_revolve_gizmo(sk->plane, middle_of(*sk, false), o, d.normalized(), f.revolve_angle, f.flip);
        break;
    }
    case FT::Cut:
        if (bb.defined) tool.set_cut_gizmo(f.plane, f.cut_offset, bb.center(), std::max(0.5 * bb.size().norm(), 10.)); else tool.clear_cut_gizmo();
        break;
    case FT::Pattern: {
        const int           b  = f.target_body >= 0 ? f.target_body : int(doc.bodies.size()) - 1;
        const BoundingBoxf3 pb = box_of(b);
        SketchPlane pl;
        pl.origin = pose_of(b).translation();
        if (pb.defined) tool.set_pattern_gizmo(pl, pb.center(), f.pattern_circular, f.pattern_count, f.pattern_dir, f.pattern_spacing, f.pattern_angle); else tool.clear_pattern_gizmo();
        break;
    }
    case FT::Rib: {
        const CadFeature *r = sketch_at(f.rib_sketch_ref);
        if (!r || f.rib_entity < 0 || f.rib_entity >= int(r->entities.size())) { tool.clear_extrude_gizmo(); tool.clear_rib_gizmo(); break; }
        const SketchEntity &e    = r->entities[f.rib_entity];
        const bool          line = e.type == SketchEntity::Type::Line;
        tool.set_extrude_gizmo(r->plane, line ? Vec2d(0.5 * (e.p0 + e.p1)) : e.center, f.rib_depth, 0, false, false);
        if (line) tool.set_rib_gizmo(r->plane, e.p0, e.p1, f.rib_thickness); else tool.clear_rib_gizmo();
        break;
    }
    case FT::Plane: {
        CadDocument tmp = doc;   // the frame as the document would build it
        int nth = 0, at = mt.index;
        if (at >= 0) tmp.features[at] = f; else { at = int(tmp.features.size()); tmp.features.push_back(f); }
        for (int i = 0; i < at; ++i) if (tmp.features[i].type == FT::Plane) ++nth;
        const auto frames = tmp.resolve_datum_planes();
        if (nth >= int(frames.size())) { tool.clear_datum_gizmo(); break; }
        const SketchPlane &pl = frames[nth].second;
        tool.set_datum_gizmo(pl, f.plane_u_size, f.plane_v_size, pl.origin - pl.normal * f.plane_offset, pl.normal, f.plane_offset, f.plane_type == PlaneType::Offset);
        break;
    }
    case FT::Helix: tool.set_helix_gizmo(f.plane, f.helix_radius, f.helix_pitch, f.helix_height, f.helix_taper_deg, f.helix_left_handed); break;
    case FT::Transform:
        if (mt.dragging) break;   // the handle follows the finger by itself
        if (mt.posed >= 0 && !f.xf_copy && bb.defined) tool.set_move_gizmo(mt.posed, bb.center(), pose_of(mt.posed), 0.5 * bb.size().norm()); else tool.clear_move_gizmo();
        break;
    default: break;
    }
}

void SketchView::tool_hooks()
{
    auto set = [this](auto write) { if (!mt.on) return; write(mt.f); tool_touched(); };
    tool.on_extrude_depth_changed = [set](double d, bool second) {
        set([&](CadFeature &f) {
            if (second) f.distance2 = d;
            else if (f.type == FT::Rib) f.rib_depth = d;
            else if (f.type == FT::SurfaceOffset) f.plane_offset = d;
            else if (f.type == FT::Thicken || f.type == FT::ThickenSurface) f.thicken_thickness = d;
            else f.distance = d;
        });
    };
    tool.on_datum_size_changed      = [set](double u, double v) { set([&](CadFeature &f) { f.plane_u_size = u; f.plane_v_size = v; }); };
    tool.on_datum_offset_changed    = [set](double d) { set([&](CadFeature &f) { f.plane_offset = d; }); };
    tool.on_helix_changed           = [set](double r, double p, double h) { set([&](CadFeature &f) { f.helix_radius = r; f.helix_pitch = p; f.helix_height = h; }); };
    tool.on_rib_thickness_changed   = [set](double d) { set([&](CadFeature &f) { f.rib_thickness = d; }); };
    tool.on_fillet_radius_changed   = [set](double d) { set([&](CadFeature &f) { f.dressup_size = d; }); };
    tool.on_hole_changed            = [set](double x, double y, double dia, double depth) { set([&](CadFeature &f) { f.hole_x = x; f.hole_y = y; f.hole_diameter = dia; f.hole_depth = depth; }); };
    tool.on_thread_changed          = [set](double x, double y, double r, double h) { set([&](CadFeature &f) { f.thread_x = x; f.thread_y = y; f.thread_radius = r; f.thread_height = h; }); };
    tool.on_shell_thickness_changed = [set](double d) { set([&](CadFeature &f) { f.shell_thickness = d; }); };
    tool.on_revolve_angle_changed   = [set](double d) { set([&](CadFeature &f) { f.revolve_angle = d; }); };
    tool.set_on_draft_angle_changed([set](double d) { set([&](CadFeature &f) { f.draft_angle = d; }); });
    tool.set_on_cut_offset_changed([set](double d) { set([&](CadFeature &f) { f.cut_offset = d; }); });
    tool.on_pattern_changed         = [set](double d) { set([&](CadFeature &f) { (f.pattern_circular ? f.pattern_angle : f.pattern_spacing) = d; }); };
    tool.on_body_move_changed       = [this](int body, const Transform3d &t) {
        auto &poses = design().m_body_xform;
        if (body < 0 || body >= int(poses.size())) return;
        if (mt.on && mt.f.type == FT::Transform && body == mt.posed) {
            CadFeature       &f = mt.f;
            const Transform3d c = Transform3d(t * mt.base.inverse() * tool_undo().inverse());
            const Eigen::AngleAxisd turn(Eigen::Matrix3d(c.linear()));
            f.xf_angle_deg = turn.angle() * 180. / M_PI;
            if (std::abs(f.xf_angle_deg) < 1e-6) f.xf_angle_deg = 0;
            else {
                f.xf_axis = turn.axis();
                Vec3d::Index k; f.xf_axis.cwiseAbs().maxCoeff(&k);
                if (f.xf_axis[k] < 0) { f.xf_axis = -f.xf_axis; f.xf_angle_deg = -f.xf_angle_deg; }
                if (f.xf_axis[k] > 1. - 1e-6) f.xf_axis = Vec3d::Unit(k);
            }
            f.xf_translate = c * f.xf_pivot - f.xf_pivot;
            mt.dragging = true;
            tool_preview();   // no kernel work
            mt.dragging = false;
            return;
        }
        if (body != mt.move) return;
        poses[body] = t;
        pose_mesh(body);
        const Vec3d at = t.translation();
        mt.status = text_of(_u8L("Body %d placed at (%.1f, %.1f, %.1f) mm — drag arrows to move, rings to rotate").c_str(), body + 1, at.x(), at.y(), at.z());
        ++revision;
        changed = true;
        orca::Viewport::get().request_redraw();
    };
}

// ---- a tap on the solid while a tool is open ----
void SketchView::tool_pick(int level, int body, int face, int edge)
{
    if (!mt.on || level < 1) return;
    CadFeature        &f   = mt.f;
    const CadDocument &doc = design().m_doc;
    const bool is_face = level == 2 && face >= 0, is_edge = level == 3 && edge >= 0;
    switch (f.type) {
    case FT::Fillet: case FT::Chamfer:
        if (!is_edge) return;
        f.target_body   = body;
        f.dressup_edge  = sel_edges.empty() ? edge : sel_edges.front();
        f.dressup_edges = sel_edges.size() > 1 ? sel_edges : std::vector<int>{};
        break;
    case FT::Extrude:
        if (!is_face) { f.target_body = body; break; }
        if (f.extrude_end == ExtrudeEnd::UpToFace) f.up_to_face = face;
        else if (f.extrude_src_face >= 0) { f.extrude_src_face = face; f.target_body = body; }
        else f.target_body = body;
        break;
    case FT::Boolean: {
        int &mine = mt.slot == 0 ? f.target_body : f.bool_tool_body, &other = mt.slot == 0 ? f.bool_tool_body : f.target_body;
        if (other == body) other = mine;
        mine    = body;
        mt.slot = 1 - mt.slot;
        break;
    }
    case FT::Hole:   if (!is_face) return; hole_on(f, body, face); break;
    case FT::Thread: {
        GeometryEngine::CylinderFace c;
        if (is_face)      c = GeometryEngine::cylinder_of_face(face_at(body, face));
        else if (is_edge) c = GeometryEngine::circle_of_edge(GeometryEngine::edge_by_index(doc.bodies[body].shape, edge));
        if (!c.ok) { notice(_u8L("Tap a round face or a round edge."), false); return; }
        thread_on(f, c, body);
        break;
    }
    case FT::Shell: case FT::Draft: case FT::Thicken: case FT::SurfaceOffset: case FT::ThickenSurface:
        f.target_body = body;
        if (is_face) (f.type == FT::Shell ? f.shell_face : f.type == FT::Draft ? f.draft_face : f.thicken_face) = face;
        break;
    case FT::DeleteFace: {
        if (!is_face) return;
        if (f.target_body != body) f.delete_faces.clear();
        f.target_body = body;
        const auto at = std::find(f.delete_faces.begin(), f.delete_faces.end(), face);
        if (at == f.delete_faces.end()) f.delete_faces.push_back(face); else f.delete_faces.erase(at);
        break;
    }
    case FT::Plane: {
        const bool second = mt.arm == "face2" || mt.arm == "edge2";
        if (is_face)      { (second ? f.plane_face2_body : f.plane_face_body) = body; (second ? f.plane_face2 : f.plane_face) = face; }
        else if (is_edge) { (second ? f.plane_edge2_body : f.plane_edge_body) = body; (second ? f.plane_edge2 : f.plane_edge) = edge; }
        else return;
        mt.arm.clear();
        break;
    }
    case FT::Axis:
        if (is_face) {
            const bool round = GeometryEngine::cylinder_of_face(face_at(body, face)).ok;
            f.axis_type = round ? AxisType::CylinderCenterline : AxisType::FaceNormal;
            f.axis_face = face;
        } else if (is_edge) { f.axis_type = AxisType::AlongEdge; f.axis_edge = edge; }
        else return;
        f.axis_body = body;
        break;
    case FT::CoordSys:
        if (is_face)      { f.coordsys_type = CoordSysType::FaceAndDirection; f.coordsys_face = face; }
        else if (is_edge) f.coordsys_edge = edge;
        else return;
        f.coordsys_body = body;
        break;
    case FT::Project:
        f.project_source_body = body;
        f.project_face  = is_face ? face : -1;
        f.project_edges = is_edge ? (sel_edges.empty() ? std::vector<int>{edge} : sel_edges) : std::vector<int>{};
        break;
    case FT::Transform:
        if (body == f.target_body) return;
        f.target_body = body;
        f.xf_translate = Vec3d(0, 0, 0); f.xf_angle_deg = 0;
        f.xf_pivot = box_of(body).center();
        break;
    default: f.target_body = body; break;   // Cut, Mirror, Pattern, Rib, …
    }
    tool_touched();
}

void SketchView::tool_plane(int base)   // a tap on a reference plane
{
    if (!mt.on || !takes_plane(mt.f.type)) return;
    sel_body = sel_face = sel_edge = -1;
    SketchPlane plane;
    if (!plane_target(plane)) return;
    CadFeature &f = mt.f;
    if (f.type == FT::Plane) {
        if (base > 2) return;
        f.plane_base = base;
        f.plane_face = f.plane_face_body = -1;
    } else {
        f.plane = plane;
        if (f.type == FT::Hole) { mt.bounded = false; f.hole_x = f.hole_y = 0; }
    }
    tool_touched();
}

// ---- done ----
bool SketchView::tool_confirm()
{
    DesignPanel &p = design();
    CadDocument &doc = p.m_doc;
    if (mt.move >= 0) {   // the body stays where it was put
        const Vec3d at = pose_of(mt.move).translation();
        mt.posed = -1;
        tool_close();
        feed();
        say(text_of(_u8L("Placed at (%.1f, %.1f, %.1f) mm").c_str(), at.x(), at.y(), at.z()));
        return true;
    }
    if (!mt.on) throw std::runtime_error(_u8L("No tool is open"));
    const CadFeature  f    = mt.f;
    const int         i    = mt.index;
    const Transform3d pose = mt.posed >= 0 ? pose_of(mt.posed) : Transform3d::Identity();
    if (mt.posed >= 0) p.m_body_xform[mt.posed] = mt.base;
    doc.checkpoint();
    bool ok;
    if (i >= 0) { ok = doc.replace_feature(i, f); if (!ok) doc.abandon_checkpoint(); }
    else {
        doc.features.push_back(f);
        ok = doc.recompute();
        if (!ok) { const std::string why = doc.error; doc.undo(); doc.error = why; }
    }
    if (ok) { mt.posed = -1; tool_close(); drop_picks(); return true; }
    mt.ok     = false;   // the card stays, with the reason
    mt.status = text_of(i >= 0 ? _u8L("Edit rejected: %s").c_str() : _u8L("The model could not be rebuilt: %s").c_str(), doc.error.c_str());
    if (mt.posed >= 0 && mt.posed < int(p.m_body_xform.size())) p.m_body_xform[mt.posed] = pose;
    return false;
}

json SketchView::tool_json()
{
    if (mt.move >= 0) return {{"on", true}, {"type", "Move"}, {"title", _u8L("Move body")}, {"body", mt.move}, {"index", -1}, {"ok", true}, {"status", mt.status}};
    if (!mt.on) return {{"on", false}};
    json f = cad::feature_json(mt.f);
    return {{"on", true}, {"type", f["type"]}, {"title", _u8L(kToolTitles[int(mt.f.type)])}, {"index", mt.index}, {"fields", f}, {"ok", mt.ok}, {"status", mt.status},
            {"slot", mt.slot}, {"arm", mt.arm}, {"preview", mt.ghost != nullptr}, {"on_face", mt.bounded}};
}
