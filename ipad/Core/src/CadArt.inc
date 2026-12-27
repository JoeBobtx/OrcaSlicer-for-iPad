// The Design view's text and SVG art, Place on face and section view (DesignPanel::on_add_text, add_imported_sketch,
// on_transform_imported, on_place_on_face, toggle_section_view), included by CadSketch.cpp. T72.
// The desktop asks for the text in a dialog and places the art afterwards; here both are open together until they are
// confirmed, because the panel does not cover the view.

std::atomic<bool>   s_section{false}, s_section_upper{false};
std::atomic<double> s_section_z{0.0};

void regions_box(const ImportRegions &regions, Vec2d &lo, Vec2d &hi)
{
    lo = Vec2d(1e30, 1e30); hi = Vec2d(-1e30, -1e30);
    for (const auto &region : regions)
        for (const auto &contour : region)
            for (const Vec2d &p : contour) { lo = lo.cwiseMin(p); hi = hi.cwiseMax(p); }
    if (hi.x() < lo.x()) lo = hi = Vec2d::Zero();
}

// the placement handles around the art, where the feature has it now
void SketchView::art_gizmo()
{
    const CadFeature &f = design().m_doc.features[art.feature];
    tool.begin_imported_transform(art.feature, f.imported_regions, f.plane, f.import_offset, f.import_scale_x, f.import_scale_y);
    tool.on_imported_transform = [this](int i, Vec2d offset, double sx, double sy) {
        CadDocument &doc = design().m_doc;
        if (i != art.feature || i < 0 || i >= int(doc.features.size())) return;
        CadFeature &f    = doc.features[i];
        f.import_offset  = offset;
        f.import_scale_x = sx;
        f.import_scale_y = sy;
        art_show();
    };
}

// after a change: features built on the art follow it
void SketchView::art_show()
{
    CadDocument &doc = design().m_doc;
    if (!doc.recompute()) notice(format(_u8L("The model could not be rebuilt: %s"), doc.error), true);
    if (doc.bodies.empty()) { sync_sketches(); changed = true; orca::Viewport::get().request_redraw(); }
    else feed();
}

void SketchView::art_open(int index)   // Scale artwork, and a text's own words
{
    CadDocument &doc = design().m_doc;
    if (tool.is_active() || tool_busy()) throw std::runtime_error(_u8L("Finish or cancel what is open first"));
    if (index < 0 || index >= int(doc.features.size()) || doc.features[index].imported_regions.empty())
        throw std::runtime_error(_u8L("Pick a text or an imported drawing first"));
    drop_picks();
    choosing_plane = false;
    doc.checkpoint();
    art = {index, false};
    art_gizmo();
    feed();
    look_at(doc.features[index].plane);
    say(_u8L("Drag a corner to scale, the center to move"));
}

void SketchView::art_insert(const ImportRegions &regions, const std::string &name)
{
    CadDocument &doc = design().m_doc;
    if (tool.is_active() || tool_busy()) throw std::runtime_error(_u8L("Finish or cancel what is open first"));
    CadFeature f;
    f.type             = CadFeatureType::Sketch;
    f.name             = name + " " + std::to_string(doc.features.size() + 1);
    f.imported_regions = regions;
    const SketchPlane base = SketchPlane::XY();
    f.plane        = base;
    f.plane.origin += doc.modeling_origin;
    const TopoDS_Face face = body_at(sel_body) && sel_face >= 0 ? GeometryEngine::face_by_index(doc.bodies[sel_body].shape, sel_face) : TopoDS_Face();
    if (!face.IsNull()) {   // centred on the picked face
        Vec2d lo, hi;
        regions_box(regions, lo, hi);
        f.plane            = SketchPlane::from_face(face);
        f.import_offset    = f.plane.project(GeometryEngine::face_centroid_world(face), f.plane.normal) - 0.5 * (lo + hi);
        f.import_on_face   = true;
        f.import_face_body = sel_body;
    } else if (ref_plane >= 0)
        plane_target(f.plane);
    drop_picks();
    choosing_plane = false;
    doc.checkpoint();
    doc.features.push_back(f);
    art = {int(doc.features.size()) - 1, true};
    art_gizmo();
    art_show();
    scene_changed = true;
    look_at(f.plane);
}

void SketchView::art_close(bool keep)
{
    if (art.feature < 0) return;
    const bool fresh = art.fresh;
    const int  i     = art.feature;
    art = {};
    if (tool.is_active()) tool.cancel();
    CadDocument &doc = design().m_doc;
    if (!keep) doc.undo();
    design().after_edit();   // and feeds the view
    if (keep && i < int(doc.features.size())) { loop_feature = i; loop_region = loop_entity = -1; tool.set_display_pick(i, -1); }
    else if (!keep) say(fresh ? _u8L("Insert canceled") : _u8L("Edit canceled"));
}

// The words, font or height changed. With a sketch open the outlines join it once `add` is set.
void SketchView::art_text(const json &a, json &out)
{
    CadDocument &doc     = design().m_doc;
    const bool   drawing = tool.is_active() && art.feature < 0;
    if (!drawing && art.feature < 0 && a.contains("index")) art_open(a["index"].get<int>());
    CadFeature old;
    if (art.feature >= 0) old = doc.features[art.feature];
    if (art.feature >= 0 && old.text_string.empty() && !art.fresh) throw std::runtime_error(_u8L("This drawing has no text to edit"));
    const std::string text   = a.value("text", old.text_string);
    const std::string font   = a.value("font", old.text_font);
    const double      height = a.value("height", old.text_height > 0 ? old.text_height : 10.0);
    if (!(height > 0) || height > 1000) throw std::runtime_error(_u8L("The height must be between 0 and 1000 mm"));
    ImportRegions regions;
    if (!text.empty()) regions = text_to_regions(text, height, font);
    Vec2d lo, hi;
    regions_box(regions, lo, hi);
    const Vec2d size = hi - lo;
    out["size"]   = {size.x(), size.y()};
    out["status"] = text.empty()      ? _u8L("Type the text to see its size") :
                    regions.empty() ? _u8L("This font has no outline for this text") :
                                      text_of(_u8L("Size: %.1f × %.1f mm").c_str(), size.x(), size.y());
    out["ok"] = !regions.empty();
    if (regions.empty()) return;
    if (drawing) {
        if (!a.value("add", false)) return;
        if (!tool.add_imported_regions(regions)) throw std::runtime_error(_u8L("No importable geometry found"));
        say(text_of(_u8L("%s added to the sketch").c_str(), _u8L("Text").c_str()));
        return;
    }
    if (art.feature < 0) art_insert(regions, _u8L("Text"));
    CadFeature &f      = doc.features[art.feature];
    f.imported_regions = regions;
    f.text_string      = text;
    f.text_font        = font;
    f.text_height      = height;
    art_gizmo();
    art_show();
}

void SketchView::art_svg(const std::string &path)
{
    const ImportRegions regions = svg_to_regions(path);
    if (regions.empty()) throw std::runtime_error(_u8L("No importable geometry found"));
    if (tool.is_active() && art.feature < 0) {
        if (!tool.add_imported_regions(regions)) throw std::runtime_error(_u8L("No importable geometry found"));
        say(text_of(_u8L("%s added to the sketch").c_str(), "SVG"));
        return;
    }
    art_insert(regions, "SVG");
    say(_u8L("Drag a corner to scale, the center to move"));
}

json SketchView::art_json()
{
    const CadDocument &doc = design().m_doc;
    if (art.feature < 0 || art.feature >= int(doc.features.size())) return {{"on", false}};
    const CadFeature &f = doc.features[art.feature];
    Vec2d lo, hi;
    regions_box(f.imported_regions, lo, hi);
    return {{"on", true}, {"feature", art.feature}, {"new", art.fresh}, {"name", f.name}, {"text", f.text_string}, {"font", f.text_font},
            {"height", f.text_height}, {"offset", {f.import_offset.x(), f.import_offset.y()}}, {"scale", {f.import_scale_x, f.import_scale_y}},
            {"size", {(hi.x() - lo.x()) * f.import_scale_x, (hi.y() - lo.y()) * f.import_scale_y}}};
}

// the picked face goes flat on the bed; the body moves, the design does not change
void SketchView::place_on_face()
{
    if (tool.is_active() || tool_busy()) throw std::runtime_error(_u8L("Finish or cancel what is open first"));
    DesignPanel &p = design();
    const int    b = sel_body;
    if (!body_at(b) || sel_face < 0) throw std::runtime_error(_u8L("Pick a face of a body first"));
    const TopoDS_Face face = GeometryEngine::face_by_index(p.m_doc.bodies[b].shape, sel_face);
    if (face.IsNull()) throw std::runtime_error(_u8L("Pick a face of a body first"));
    const Transform3d  old  = pose_of(b);
    const Vec3d        n    = (old.linear() * GeometryEngine::face_normal_world(face)).normalized();
    const TriangleMesh &src = p.m_doc.display_body_meshes[b];
    const Vec3d        c    = old * src.bounding_box().center();
    Transform3d        now  = Eigen::Translation3d(c) * Eigen::Quaterniond::FromTwoVectors(n, -Vec3d::UnitZ()) * Eigen::Translation3d(-c) * old;
    TriangleMesh       m    = src;
    m.transform(now);
    now = Eigen::Translation3d(0, 0, -m.bounding_box().min.z()) * now;
    p.m_body_xform[b] = now;
    feed();
    scene_changed = true;
    say(_u8L("Placed on face — body laid flat on the bed"));
}

// ---- section view: a level cut through the bodies ----
BoundingBoxf3 SketchView::bodies_box()
{
    BoundingBoxf3 box;
    for (size_t b = 0; b < meshes.size(); ++b)
        if (visible[b] && meshes[b]) box.merge(meshes[b]->bounding_box());
    return box;
}

void SketchView::section(const json &a)
{
    const bool was = s_section;
    s_section = a.value("on", a.contains("upper") || a.contains("z") ? true : !was);
    if (a.contains("upper")) s_section_upper = a["upper"].get<bool>();
    const BoundingBoxf3 box = bodies_box();
    if (s_section && !was) {
        s_section_z = box.defined ? box.center().z() : 0.0;   // starts half way up
        if (!a.contains("upper")) s_section_upper = false;
    }
    if (a.contains("z")) s_section_z = a["z"].get<double>();
    if (s_section && box.defined) s_section_z = std::clamp(s_section_z.load(), box.min.z(), box.max.z());
    if (s_section != was) say(s_section ? _u8L("Section view on — hides half the model to see inside") : _u8L("Section view off"));
    else if (a.contains("upper")) say(s_section_upper ? _u8L("Section view — showing the upper half") : _u8L("Section view — showing the lower half"));
    changed = true;
    orca::Viewport::get().request_redraw();
}

json SketchView::section_json()
{
    const BoundingBoxf3 box = bodies_box();
    return {{"on", s_section.load()}, {"upper", s_section_upper.load()}, {"z", s_section_z.load()},
            {"min", box.defined ? box.min.z() : 0.0}, {"max", box.defined ? box.max.z() : 0.0}};
}

// A sketch tapped while a card is open becomes its profile (or path); Loft collects them in the order of the taps.
bool SketchView::tool_sketch(int f)
{
    using T = CadFeatureType;
    const CadDocument &doc = design().m_doc;
    if (f < 0 || f >= int(doc.features.size()) || doc.features[f].type != T::Sketch) return false;
    switch (mt.f.type) {
    case T::Extrude: case T::Revolve: case T::SurfaceExtrude: case T::SurfaceRevolve: case T::SurfaceFill: mt.f.sketch_ref = f; break;
    case T::Sweep: (mt.f.sketch_ref >= 0 && mt.f.sketch_ref != f ? mt.f.sweep_path_ref : mt.f.sketch_ref) = f; break;
    case T::Rib: mt.f.rib_sketch_ref = f; break;
    case T::Loft: case T::SurfaceLoft: {
        auto &refs = mt.f.loft_profile_refs;
        const auto it = std::find(refs.begin(), refs.end(), f);
        if (it == refs.end()) refs.push_back(f); else refs.erase(it);
        break;
    }
    default: return false;
    }
    tool_touched();
    changed = true;
    return true;
}
