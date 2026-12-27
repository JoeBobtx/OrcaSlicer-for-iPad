#pragma once
// The Design tool's document, shared by its commands (CadDesign.cpp) and its sketch tool (CadSketch.cpp). Only those
// two include this file: it needs OCCT. Everything here runs under the core's lock.
#include "Core.hpp"
#include "libslic3r/CAD/CadDocument.hpp"
#include "slic3r/GUI/format.hpp"
#include <Standard_Failure.hxx>
#include <nlohmann/json.hpp>
#include <set>
#include <string>
#include <vector>

namespace Slic3r { namespace GUI {

// The part of the desktop's DesignPanel that the document needs. One for the app, like the tab's.
struct DesignPanel
{
    CadDocument              m_doc;
    std::vector<Transform3d> m_body_xform;    // the Move gizmo's position per body (used on commit and STEP export)
    std::set<int>            m_hidden;        // bodies hidden in the tree
    int                      m_selection{0};  // OfferSel: what is selected in the Design view

    CadDocument &mcp_doc() { return m_doc; }
    int          mcp_offer_selection_kind() const { return m_selection; }
    void         mcp_after_change() { after_edit(); }

    void after_edit();
    void sync_recipe_to_model();
    void hydrate_from_model();
    void clear();
};

DesignPanel &design();

namespace cad {
using json = nlohmann::json;

enum Use { Read, Edit };

json         scene(DesignPanel *p);                                       // the document as the app draws it
json         edited(DesignPanel *p, bool ok, json out = json::object());  // what an edit answers
json         entity_json(const SketchEntity &e, int index);
SketchEntity entity_from_json(const json &j);
json         constraint_json(const SketchEntityConstraintDef &c);
json         feature_json(const CadFeature &f);
void         feature_from_json(const json &fields, CadFeature &f);        // changes only the fields named
CadFeatureType feature_type(const std::string &name);

// CadSketch.cpp: the view follows the document
void view_changed();   // the document changed: bodies, planes and committed sketches are drawn again
void view_edited();    // the same, when the answer to the app already carries the new scene
void view_cleared();   // another project: a live sketch and an open tool end without a commit

// McpControl's dispatcher: the document follows the project, stale face and edge numbers are refused, OCCT's failures
// become messages. An edit's answer carries the new scene.
template<class Fn> json run(const json &a, Use use, Fn fn)
{
    DesignPanel *p = &design();
    try {
        p->hydrate_from_model();
        if (a.contains("generation")) {
            // the app's numbers arrive signed
            if (!a["generation"].is_number_integer() || a["generation"].template get<int64_t>() < 0)
                throw std::runtime_error("generation must be an unsigned integer");
            const uint64_t seen = a["generation"].template get<uint64_t>();
            if (seen != p->m_doc.topo_generation)
                throw std::runtime_error(format("stale face/edge ids: they were read at generation %1% but the model is now at %2%", seen, p->m_doc.topo_generation));
        }
        json out = fn(p, a);
        if (use == Edit) {
            out["scene"] = scene(p);
            view_edited();
        }
        return out;
    } catch (const Standard_Failure &e) {
        const char *what = e.GetMessageString();
        throw orca::CommandError(std::string("OCCT: ") + (what && *what ? what : "failure"));
    } catch (const orca::CommandError &) {
        throw;
    } catch (const std::exception &e) {
        throw orca::CommandError(e.what());
    }
}
} // namespace cad
}} // namespace Slic3r::GUI

#define CAD_READ(name, ...) {"cad." name, [](const json &a) { return Slic3r::GUI::cad::run(a, Slic3r::GUI::cad::Read, __VA_ARGS__); }}
#define CAD_EDIT(name, ...) {"cad." name, [](const json &a) { return Slic3r::GUI::cad::run(a, Slic3r::GUI::cad::Edit, __VA_ARGS__); }}
