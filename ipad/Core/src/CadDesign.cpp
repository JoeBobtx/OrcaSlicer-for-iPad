// OrcaSlicer for iPad (T72): the experimental Design tool (OrcaSlicer 2.5.4, Preferences > "enable_cad_feature").
//
// The document, the sketches and the geometry are upstream's libslic3r/CAD, compiled as they are (Core/CMakeLists.txt).
// The queries and actions below come from the desktop's own control socket (slic3r/GUI/CAD/McpControl.cpp, extracted at
// build time into CadActions.inc); DesignPanel here is a stand-in with the part of the desktop's panel they use: the
// document, and what happens after an edit (DesignPanel::after_tree_edit, sync_recipe_to_model, hydrate_from_model).
// Contract: Docs/contracts/cad.md.
#include "slic3r/GUI/format.hpp"
#include "CadDesign.hpp"
#include "Plater.hpp"

#include "libslic3r/CAD/CadDocument.hpp"
#include "libslic3r/CAD/SketchEngine.hpp"
#include "libslic3r/CAD/GeometryEngine.hpp"
#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/Format/OBJ.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/Point.hpp"
#include "libslic3r/TriangleMesh.hpp"
#include "slic3r/GUI/CAD/DesignOffer.hpp"

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/filesystem/path.hpp>

#include <BRepAlgoAPI_Section.hxx>
#include <BRepBndLib.hxx>
#include <BRepGProp.hxx>
#include <BRep_Builder.hxx>
#include <Bnd_Box.hxx>
#include <GProp_GProps.hxx>
#include <Standard_Failure.hxx>
#include <Standard_TypeDef.hxx>
#include <TopAbs_ShapeEnum.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Edge.hxx>
#include <gp_Pln.hxx>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <set>
#include <type_traits>

using namespace Slic3r;

namespace Slic3r { namespace GUI {
DesignPanel &design()
{
    static DesignPanel panel;
    return panel;
}

namespace {

using json = nlohmann::json;

#include "slic3r/GUI/CadActions.inc"

Model &project_model() { return orca::Plater::get().model(); }

} // namespace

// DesignPanel::sync_recipe_to_model
void DesignPanel::sync_recipe_to_model()
{
    const std::string recipe = m_doc.features.empty() ? std::string() : m_doc.serialize_recipe();
    if (recipe == project_model().cad_recipe) return;
    project_model().cad_recipe = recipe;
    orca::Plater::get().put_other_changes();
}

void DesignPanel::after_edit()
{
    m_body_xform.resize(m_doc.bodies.size(), Transform3d::Identity());
    for (auto it = m_hidden.begin(); it != m_hidden.end();) it = *it >= int(m_doc.bodies.size()) ? m_hidden.erase(it) : std::next(it);
    sync_recipe_to_model();
    cad::view_changed();
}

// DesignPanel::hydrate_from_model: the project's recipe becomes the document when the tool is first used in it
void DesignPanel::hydrate_from_model()
{
    if (!m_doc.features.empty()) return;
    if (!m_doc.origin_from_recipe) {
        const Vec2d c        = orca::Plater::get().bed_box().center();
        m_doc.modeling_origin = Vec3d(c.x(), c.y(), 0);
        m_doc.auto_close_loops = orca::Core::get().app_config->get_bool("auto_close_sketch_loops");
        set_sketch_auto_close(m_doc.auto_close_loops);
    }
    const std::string &recipe = project_model().cad_recipe;
    if (recipe.empty()) return;
    if (!m_doc.deserialize_recipe(recipe)) {
        const std::string why = m_doc.error;
        throw orca::CommandError(why.empty() ? _u8L("Could not restore the CAD model from this project") :
                                               format(_u8L("Could not restore the CAD model: %1%"), why));
    }
    m_body_xform.assign(m_doc.bodies.size(), Transform3d::Identity());
    m_hidden.clear();
}

void DesignPanel::clear()
{
    m_doc = CadDocument();
    m_body_xform.clear();
    m_hidden.clear();
    m_selection = 0;
    cad::view_cleared();
}

namespace {

// ---- a feature as JSON: every field of CadFeature by its own name (enums as their number)
template<class T> struct is_vector : std::false_type {};
template<class T> struct is_vector<std::vector<T>> : std::true_type {};

template<class T> json field_to(const T &v)
{
    if constexpr (std::is_enum_v<T>) return int(v);
    else if constexpr (std::is_same_v<T, Vec2d>) return json::array({v.x(), v.y()});
    else if constexpr (std::is_same_v<T, Vec3d>) return json::array({v.x(), v.y(), v.z()});
    else if constexpr (std::is_same_v<T, SketchPlane>)
        return json{{"origin", field_to(v.origin)}, {"normal", field_to(v.normal)}, {"x_axis", field_to(v.x_axis)}, {"y_axis", field_to(v.y_axis)}};
    else if constexpr (std::is_same_v<T, SketchEntityConstraintDef>)
        return json{{"type", int(v.type)}, {"ea", v.ea}, {"eb", v.eb}, {"ec", v.ec}, {"ra", int(v.ra)}, {"rb", int(v.rb)}, {"rc", int(v.rc)}, {"value", v.value}};
    else if constexpr (std::is_same_v<T, SketchEntity>) return sketch_entity_to(v, 0);
    else if constexpr (is_vector<T>::value) {
        json out = json::array();
        for (const auto &e : v) out.push_back(field_to(e));
        if constexpr (std::is_same_v<T, std::vector<SketchEntity>>)
            for (size_t i = 0; i < out.size(); ++i) out[i]["index"] = int(i);
        return out;
    } else return json(v);
}

template<class T> void field_from(const json &j, T &v)
{
    if constexpr (std::is_enum_v<T>) v = T(j.get<int>());
    else if constexpr (std::is_same_v<T, Vec2d>) v = Vec2d(j.at(0).get<double>(), j.at(1).get<double>());
    else if constexpr (std::is_same_v<T, Vec3d>) v = Vec3d(j.at(0).get<double>(), j.at(1).get<double>(), j.at(2).get<double>());
    else if constexpr (std::is_same_v<T, SketchPlane>) {
        field_from(j.at("origin"), v.origin); field_from(j.at("normal"), v.normal);
        field_from(j.at("x_axis"), v.x_axis); field_from(j.at("y_axis"), v.y_axis);
    } else if constexpr (std::is_same_v<T, SketchEntityConstraintDef>) {
        v.type = SketchConstraintType(j.at("type").get<int>());
        v.ea = j.value("ea", -1); v.eb = j.value("eb", -1); v.ec = j.value("ec", -1);
        v.ra = SketchPointRole(j.value("ra", 0)); v.rb = SketchPointRole(j.value("rb", 0)); v.rc = SketchPointRole(j.value("rc", 0));
        v.value = j.value("value", 0.0);
    } else if constexpr (std::is_same_v<T, SketchEntity>) v = sketch_entity_from(j);
    else if constexpr (is_vector<T>::value) {
        v.clear();
        for (const json &e : j) { typename T::value_type x{}; field_from(e, x); v.push_back(x); }
    } else v = j.get<T>();
}

#define CAD_FEATURE_FIELDS \
    F(name) F(enabled) F(shape) F(plane) F(width) F(height) F(radius) F(entities) F(entity_constraints) \
    F(imported_regions) F(import_offset) F(import_scale_x) F(import_scale_y) F(import_on_face) F(import_face_body) \
    F(sketch_ref) F(distance) F(symmetric) F(mode) F(extrude_end) F(distance2) F(taper_deg) F(flip) F(up_to_face) \
    F(extrude_src_face) F(up_to_point) F(target_body) F(dressup_size) F(face_group) F(dressup_edge) F(dressup_edges) \
    F(text_string) F(text_font) F(text_height) F(hole_diameter) F(hole_depth) F(hole_through) F(hole_x) F(hole_y) \
    F(hole_style) F(hole_cbore_diameter) F(hole_cbore_depth) F(hole_csink_diameter) F(hole_csink_angle) \
    F(hole_standard) F(thread_radius) F(thread_pitch) F(thread_height) F(thread_depth) F(thread_internal) \
    F(thread_major_nominal) F(thread_x) F(thread_y) F(shell_thickness) F(shell_face) F(draft_face) F(draft_angle) \
    F(revolve_angle) F(revolve_axis) F(revolve_axis_entity) F(sweep_path_ref) F(loft_profile_refs) F(loft_ruled) \
    F(pattern_circular) F(pattern_count) F(pattern_spacing) F(pattern_dir) F(pattern_angle) F(pattern_inclusive) \
    F(pattern_curve_sketch) F(pattern_curve_entity) F(expr) F(plane_base) F(plane_offset) F(plane_angle_tilt) \
    F(plane_axis) F(plane_type) F(plane_face_body) F(plane_face) F(plane_face2_body) F(plane_face2) \
    F(plane_edge_body) F(plane_edge) F(plane_edge2_body) F(plane_edge2) F(plane_u_size) F(plane_v_size) \
    F(bool_tool_body) F(bool_keep_tool) F(bool_tolerance) F(bool_target_face) F(bool_tool_face) F(cut_offset) \
    F(cut_flip) F(cut_keep_upper) F(cut_keep_lower) F(mirror_keep_original) F(axis_type) F(axis_p1) F(axis_p2) \
    F(axis_body) F(axis_face) F(axis_edge) F(axis_plane_a) F(axis_plane_b) F(coordsys_type) F(coordsys_point) \
    F(coordsys_body) F(coordsys_face) F(coordsys_edge) F(coordsys_x_hint) F(coordsys_face_kind) \
    F(coordsys_face_edges) F(helix_radius) F(helix_pitch) F(helix_height) F(helix_left_handed) F(helix_taper_deg) \
    F(xf_translate) F(xf_axis) F(xf_pivot) F(xf_angle_deg) F(xf_copy) F(thicken_face) F(thicken_thickness) \
    F(thicken_flip) F(cut_face_body) F(cut_face) F(project_source_body) F(project_edges) F(project_face) \
    F(delete_faces) F(rib_sketch_ref) F(rib_entity) F(rib_thickness) F(rib_depth) F(mate_kind) F(mate_cs_a) \
    F(mate_cs_b) F(mate_offset) F(mate_angle) F(mate_flip)


json feature_to(const CadFeature &f)
{
    json out{{"type", feature_type_name(f.type)}};
#define F(x) out[#x] = field_to(f.x);
    CAD_FEATURE_FIELDS
#undef F
    return out;
}

void feature_from(const json &j, CadFeature &f)
{
#define F(x) if (j.contains(#x)) field_from(j.at(#x), f.x);
    CAD_FEATURE_FIELDS
#undef F
}

CadFeatureType feature_type(const std::string &name)
{
    for (int i = 0; i <= int(CadFeatureType::Mate); ++i)
        if (name == feature_type_name(CadFeatureType(i))) return CadFeatureType(i);
    throw std::runtime_error("unknown feature type '" + name + "'");
}

int index_arg(const json &a, size_t count, const char *key = "index")
{
    const int i = a.at(key).get<int>();
    if (i < 0 || i >= int(count)) throw std::runtime_error(std::string(key) + " out of range");
    return i;
}

} // namespace

// the document as the app draws it: McpControl's scene with what the tree, the toolbar and the plate button need
json cad::scene(DesignPanel *p)
{
    CadDocument &doc = p->m_doc;
    json         s   = describe_scene(p);
    s["bodies_hidden"] = json(p->m_hidden);
    s["variables"]     = doc.variables;
    for (size_t i = 0; i < doc.features.size() && i < s["features"].size(); ++i) {   // a revolve's axis choices (fill_revolve_axes)
        if (doc.features[i].type != CadFeatureType::Sketch) continue;
        json lines = json::array();
        for (size_t e = 0; e < doc.features[i].entities.size(); ++e)
            if (const SketchEntity &l = doc.features[i].entities[e]; l.type == SketchEntity::Type::Line)
                lines.push_back({{"entity", e}, {"construction", l.construction}});
        s["features"][i]["lines"] = std::move(lines);
    }
    s["undo"]          = doc.undo_depth();
    s["redo"]          = doc.redo_depth();
    s["conflicts"]     = json::array();
    for (auto &c : doc.mate_conflicts) s["conflicts"].push_back({{"feature", c.first}, {"text", c.second}});
    for (size_t i = 0; i < doc.bodies.size(); ++i) {
        s["bodies"][i]["sheet"] = CadDocument::is_sheet_shape(doc.bodies[i].shape);
        s["bodies"][i]["feature"] = doc.bodies[i].source_feature;   // the feature "Delete body" removes
        if (doc.bodies[i].has_color) {
            const ColorRGBA &c = doc.bodies[i].color;
            s["bodies"][i]["color"] = {c.r(), c.g(), c.b(), c.a()};
        }
    }
    return s;
}

// what an edit of the tree answers: rejected edits leave the document as it was, with the reason
json cad::edited(DesignPanel *p, bool ok, json out)
{
    const std::string why = p->m_doc.error;
    p->after_edit();
    out["ok"]    = ok;
    out["error"] = ok ? std::string() : why;
    return out;
}

json           cad::entity_json(const SketchEntity &e, int index) { return sketch_entity_to(e, index); }
SketchEntity   cad::entity_from_json(const json &j) { return sketch_entity_from(j); }
json           cad::constraint_json(const SketchEntityConstraintDef &c) { return field_to(c); }
json           cad::feature_json(const CadFeature &f) { return feature_to(f); }
void           cad::feature_from_json(const json &fields, CadFeature &f) { feature_from(fields, f); }
CadFeatureType cad::feature_type(const std::string &name) { return GUI::feature_type(name); }

namespace {

using cad::edited;
using cad::scene;

// DesignPanel::confirm_tool: a new feature with any of its fields; the last checkpoint is dropped when it can't be built
json feature_add(DesignPanel *p, const json &a)
{
    CadDocument &doc = p->m_doc;
    CadFeature   f;
    f.type = feature_type(orca::str_arg(a, "type"));
    f.name = a.value("name", std::string(feature_type_name(f.type)));
    if (a.contains("plane") && a["plane"].is_string()) f.plane = plane_from(a, doc);
    json fields = a.value("fields", json::object());
    if (f.type == CadFeatureType::Thread && !fields.contains("thread_major_nominal")) f.thread_major_nominal = true;
    feature_from(fields, f);
    doc.checkpoint();
    doc.features.push_back(f);
    if (!f.entity_constraints.empty() && !doc.solve_sketch_feature(int(doc.features.size()) - 1)) {
        doc.undo();
        doc.error = "The sketch's constraints contradict each other";
        return edited(p, false, {{"index", -1}});
    }
    bool ok = doc.recompute();
    if (!ok) { const std::string why = doc.error; doc.undo(); doc.error = why; }
    return edited(p, ok, {{"index", ok ? int(doc.features.size()) - 1 : -1}});
}

json feature_set(DesignPanel *p, const json &a)
{
    CadDocument &doc = p->m_doc;
    const int    i   = index_arg(a, doc.features.size());
    CadFeature   f   = doc.features[i];
    feature_from(a.at("fields"), f);
    if (!f.entity_constraints.empty() && !solve_sketch_entities(f.entities, f.entity_constraints)) {
        doc.error = "The sketch's constraints contradict each other";
        return edited(p, false);
    }
    doc.checkpoint();
    const bool ok = doc.replace_feature(i, f);
    if (!ok) doc.abandon_checkpoint();
    return edited(p, ok);
}

json feature_rename(DesignPanel *p, const json &a)
{
    CadDocument &doc = p->m_doc;
    const int    i   = index_arg(a, doc.features.size());
    doc.checkpoint();
    doc.features[i].name = orca::str_arg(a, "name");
    return edited(p, true);
}

template<class Fn> json tree_edit(DesignPanel *p, Fn fn)
{
    p->m_doc.checkpoint();
    const bool ok = fn(p->m_doc);
    if (!ok) p->m_doc.abandon_checkpoint();
    return edited(p, ok);
}

// DesignPanel::do_undo_redo
json undo_redo(DesignPanel *p, bool redo)
{
    CadDocument &doc = p->m_doc;
    if (redo ? !doc.can_redo() : !doc.can_undo()) return {{"ok", false}, {"error", redo ? _u8L("Nothing to redo") : _u8L("Nothing to undo")}};
    return edited(p, redo ? doc.redo() : doc.undo());
}

json body_set(DesignPanel *p, const json &a)
{
    CadDocument &doc = p->m_doc;
    const int    i   = index_arg(a, doc.bodies.size());
    if (a.contains("hidden")) { if (a["hidden"].get<bool>()) p->m_hidden.insert(i); else p->m_hidden.erase(i); }
    if (a.contains("name")) {
        doc.bodies[i].user_name     = a["name"].get<std::string>();
        doc.bodies[i].has_user_name = !doc.bodies[i].user_name.empty();
    }
    if (a.contains("color")) {
        const json &c = a["color"];
        doc.bodies[i].has_color = !c.is_null();
        if (!c.is_null()) doc.bodies[i].color = ColorRGBA(c.at(0).get<float>(), c.at(1).get<float>(), c.at(2).get<float>(), 1.f);
    }
    if (a.contains("move")) {
        Vec3d t; field_from(a["move"], t);
        p->m_body_xform.resize(doc.bodies.size(), Transform3d::Identity());
        p->m_body_xform[i] = Transform3d(Eigen::Translation3d(t));
    }
    return edited(p, true);
}

json export_step(DesignPanel *p, const json &a)
{
    if (p->m_doc.bodies.empty()) throw std::runtime_error(_u8L("Nothing to export — add a feature first"));
    std::string err;
    if (!p->m_doc.export_step(orca::str_arg(a, "path"), p->m_body_xform, err)) throw std::runtime_error(format(_u8L("STEP export failed: %1%"), err));
    return {{"ok", true}};
}

// ObjectList::load_mesh_object with several parts
void add_plate_object(const std::vector<std::pair<TriangleMesh, std::string>> &parts, const std::string &name)
{
    Model        &model = project_model();
    BoundingBoxf3 bb;
    ModelObject  *no = model.add_object();
    no->name = name;
    no->add_instance();
    for (const auto &[mesh, part_name] : parts) {
        bb.merge(mesh.bounding_box());
        no->add_volume(mesh)->name = part_name;
    }
    no->sort_volumes(true);
    no->config.set_key_value("extruder", new ConfigOptionInt(1));
    no->invalidate_bounding_box();
    no->translate(-bb.center());
    Slic3r::save_object_mesh(*no);
    json        r = orca::Core::get().call("project.nearest_empty_cell", json::object());
    const Vec2d cell(r.at(0).get<double>(), r.at(1).get<double>());
    no->instances[0]->set_offset(to_3d(cell, -no->origin_translation.z()));
    no->ensure_on_bed();
    no->instances[0]->set_assemble_transformation(no->instances[0]->get_transformation());
}

// DesignPanel::on_commit: the bodies go to the plate, each as its own object or as one object's parts
json commit(DesignPanel *p, const json &a)
{
    CadDocument &doc = p->m_doc;
    if (doc.display_mesh.its.indices.empty()) throw std::runtime_error(_u8L("Nothing to commit — add a feature first"));
    const bool several = doc.display_body_meshes.size() > 1;
    std::vector<std::pair<TriangleMesh, std::string>> parts;
    for (size_t i = 0; i < doc.display_body_meshes.size(); ++i) {
        if (several && (p->m_hidden.count(int(i)) || doc.display_body_meshes[i].empty())) continue;
        TriangleMesh mesh = doc.display_body_meshes[i];
        if (i < p->m_body_xform.size()) mesh.transform(p->m_body_xform[i]);
        parts.emplace_back(std::move(mesh), several ? format(_u8L("Design Body %1%"), i + 1) : _u8L("Design Body"));
    }
    if (parts.empty()) throw std::runtime_error(_u8L("All bodies hidden — show one before committing"));
    orca::Plater &pl    = orca::Plater::get();
    const size_t  first = project_model().objects.size();
    pl.take_snapshot(_u8L("Commit to Plate"));
    if (parts.size() > 1 && a.value("mode", std::string("bodies")) == "assembly")
        add_plate_object(parts, _u8L("Design Assembly"));
    else
        for (auto &part : parts) add_plate_object({part}, part.second);
    pl.selection.clear();
    for (size_t i = first; i < project_model().objects.size(); ++i) pl.selection.insert({int(i), -1, -1});
    p->sync_recipe_to_model();
    pl.changed();
    return {{"ok", true}, {"objects", project_model().objects.size() - first}, {"project", pl.state()}};
}

// DesignOffer.hpp: the desktop's table of what each selection offers, for the app's menus
json verb_table()
{
    json rows = json::array(), verbs = json::array();
    for (int i = 0; i < kOfferRowCount; ++i) rows.push_back({{"name", _u8L_CONTEXT(kOfferRowNames[i], "Design")}, {"flat", kOfferRowFlat[i]}});
    auto text = [](const char *s) { return s ? _u8L(s) : std::string(); };
    for (int i = 0; i < kOfferVerbCount; ++i) {
        const OfferVerb &v = kOfferVerbs[i];
        verbs.push_back({{"id", v.id}, {"name", _u8L_CONTEXT(v.name, "Design")}, {"row", v.row}, {"key", v.key ? v.key : ""},
                         {"action", v.action ? v.action : ""}, {"refusal", text(v.refusal)}, {"accepts", v.accepts}, {"bodies", v.need_bodies},
                         {"sketches", v.need_sketches}, {"sheet", v.need_sheet}, {"sketch", v.sketch_mode},
                         {"family", v.family ? _u8L_CONTEXT(v.family, "Design") : std::string()}, {"icon", v.icon ? v.icon : ""}, {"hint", text(v.hint)}});
    }
    return {{"rows", rows}, {"verbs", verbs}};
}

orca::Commands reg({
    {"cad.verbs", [](const json &) { return verb_table(); }},
    CAD_READ("state", [](DesignPanel *p, const json &) { return scene(p); }),
    CAD_READ("query_topology", query_topology), CAD_READ("measure", measure), CAD_READ("mass_properties", mass_properties),
    CAD_READ("slice_body", slice_body), CAD_READ("validate_against", validate_against),
    CAD_READ("check_interference", action_check_interference), CAD_READ("list_verbs", action_list_verbs),
    CAD_READ("feature.get", [](DesignPanel *p, const json &a) { return feature_to(p->m_doc.features[index_arg(a, p->m_doc.features.size())]); }),
    CAD_READ("feature.defaults", [](DesignPanel *, const json &) { return feature_to(CadFeature()); }),
    CAD_READ("export_step", export_step),
    CAD_EDIT("extrude", action_extrude), CAD_EDIT("revolve", action_revolve), CAD_EDIT("fillet", action_fillet),
    CAD_EDIT("chamfer", action_chamfer), CAD_EDIT("hole", action_hole), CAD_EDIT("hole_styled", action_hole_styled),
    CAD_EDIT("hole_standard", action_hole_standard), CAD_EDIT("boolean", action_boolean), CAD_EDIT("pattern", action_pattern),
    CAD_EDIT("pattern_on_curve", action_pattern_on_curve), CAD_EDIT("shell", action_shell), CAD_EDIT("rib", action_rib),
    CAD_EDIT("surface_extrude", action_surface_extrude), CAD_EDIT("surface_revolve", action_surface_revolve),
    CAD_EDIT("thicken_surface", action_thicken_surface), CAD_EDIT("surface_offset", action_surface_offset),
    CAD_EDIT("surface_loft", action_surface_loft), CAD_EDIT("surface_fill", action_surface_fill), CAD_EDIT("draft", action_draft),
    CAD_EDIT("mirror", action_mirror), CAD_EDIT("transform", action_transform), CAD_EDIT("thicken", action_thicken),
    CAD_EDIT("split", action_split), CAD_EDIT("project", action_project), CAD_EDIT("delete_face", action_delete_face),
    CAD_EDIT("bridge", action_bridge), CAD_EDIT("axis", action_axis), CAD_EDIT("coordsys", action_coordsys),
    CAD_EDIT("helix", action_helix), CAD_EDIT("mate", action_mate), CAD_EDIT("set_variable", action_set_variable),
    CAD_EDIT("set_feature_expr", action_set_feature_expr), CAD_EDIT("import_step", import_step), CAD_EDIT("import_mesh", import_mesh),
    CAD_EDIT("feature.add", feature_add), CAD_EDIT("feature.set", feature_set), CAD_EDIT("feature.rename", feature_rename),
    CAD_EDIT("feature.remove", [](DesignPanel *p, const json &a) {
        const int i = index_arg(a, p->m_doc.features.size());
        return tree_edit(p, [i](CadDocument &d) { return d.remove_feature(i); }); }),
    CAD_EDIT("feature.move", [](DesignPanel *p, const json &a) {
        const int i = index_arg(a, p->m_doc.features.size()), by = a.at("delta").get<int>();
        return tree_edit(p, [i, by](CadDocument &d) { return d.move_feature(i, by); }); }),
    CAD_EDIT("feature.enable", [](DesignPanel *p, const json &a) {
        const int  i  = index_arg(a, p->m_doc.features.size());
        const bool on = a.at("enabled").get<bool>();
        return tree_edit(p, [i, on](CadDocument &d) { return d.set_feature_enabled(i, on); }); }),
    CAD_EDIT("remove_variable", [](DesignPanel *p, const json &a) {
        const std::string name = orca::str_arg(a, "name");
        return tree_edit(p, [&name](CadDocument &d) {
            const auto before = d.variables;
            d.variables.erase(name);
            if (d.recompute()) return true;
            const std::string why = d.error;
            d.variables = before; d.recompute(); d.error = why;
            return false; }); }),
    CAD_EDIT("body.set", body_set), CAD_EDIT("commit", commit),
    CAD_EDIT("undo", [](DesignPanel *p, const json &) { return undo_redo(p, false); }),
    CAD_EDIT("redo", [](DesignPanel *p, const json &) { return undo_redo(p, true); }),
    CAD_EDIT("clear", [](DesignPanel *p, const json &) { p->clear(); return edited(p, true); }),
});

} // namespace
}} // namespace Slic3r::GUI

namespace orca {

void set_cad_recipe(const std::string &recipe)
{
    Slic3r::GUI::design().clear();
    Plater::get().model().cad_recipe = recipe;
}

} // namespace orca
