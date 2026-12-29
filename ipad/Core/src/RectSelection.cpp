// T7 (round 6 Part C): rectangle selection, GLCanvas3D's GLSelectionRectangle. On the desktop Shift + left drag (not in
// the paint, seam, cut, MMU or fuzzy skin gizmos) draws a dashed rectangle; on release _rectangular_selection_picking_pass
// renders the volumes with their picking colours into a framebuffer that covers only the rectangle, and the ids left visible
// are the hover set that _update_selection_from_hover adds (Ctrl keeps the selection) or removes.
// Here the picking pass runs on the CPU: the same volumes, the same camera, a depth buffer with one cell per pixel.
// Contract: Docs/contracts/commands.md (selection.rect, selection.rect_preview).
#include <algorithm>
#include <cmath>
#include <map>
#include <mutex>
#include <set>
#include <tuple>

#include "MeasureGizmo.hpp"
#include "Core.hpp"
#include "Gizmos.hpp"
#include "Host.hpp"
#include "Painter.hpp"
#include "Plater.hpp"
#include "Viewport.hpp"
#include "imgui.h"

using namespace Slic3r;
using json = nlohmann::json;

namespace orca {

std::vector<Viewport::RectHit> Viewport::rect_pick(double left, double top, double right, double bottom)
{
    std::vector<RectHit> out;
    if (win().preview) return out;   // Preview has no object picking (m_picking_enabled)
    snapshot();   // round 6: the copy follows the model first (selection.rect holds the engine lock), as pick() does
    const Camera cam = camera();
    left = std::max(left, 0.0), top = std::max(top, 0.0);
    right = std::min(right, double(cam.width)), bottom = std::min(bottom, double(cam.height));
    // std::max<size_t>(get_width(), 1): a rectangle without area still picks its pixel
    const double w = std::max(right - left, 1.0), h = std::max(bottom - top, 1.0);
    if (right < 0 || bottom < 0 || left > cam.width || top > cam.height) return out;
    // one cell per pixel up to about 2 M cells (a full-screen rectangle on a large iPad), then coarser
    const double step = std::max(1.0, std::sqrt(w * h / 2.0e6));
    const int W = std::max(1, int(std::ceil(w / step))), H = std::max(1, int(std::ceil(h / step)));
    std::vector<float> depth(size_t(W) * H, 2.f);
    std::vector<int>   ids(size_t(W) * H, -1);

    std::vector<RenderVolume> vols;
    {
        std::lock_guard<std::mutex> l(m_scene_mutex);
        vols = m_volumes;
    }
    // the draw's projection (Viewport::draw / MetalRenderer): near max(1, distance / 100), far 4 distance + 2000
    const Eigen::Matrix4d vp = cam.projection(std::max(1.0, cam.distance * 0.01), cam.distance * 4 + 2000) * cam.view();
    // focus mode (_update_inactive_plates_visibility): the hidden objects are not rendered for picking either
    const bool focus = m_focus_mode;
    const BoundingBoxf3 focus_box = m_current_plate_box;
    for (size_t vi = 0; vi < vols.size(); ++vi) {
        const RenderVolume &r = vols[vi];
        if (r.wipe_tower || !r.mesh) continue;   // composite_id.volume_id >= 0: objects only
        if (focus && !r.selected &&
            !(r.bbox.max.x() >= focus_box.min.x() && r.bbox.min.x() <= focus_box.max.x() && r.bbox.max.y() >= focus_box.min.y() &&
              r.bbox.min.y() <= focus_box.max.y()))
            continue;
        const Eigen::Matrix4d mvp = vp * r.matrix.matrix();
        const indexed_triangle_set &its = r.mesh->its;
        // the vertices in rectangle cells (x, y) and NDC depth; w <= 0 (behind a perspective eye) marks a vertex unusable
        std::vector<Eigen::Vector3d> sv(its.vertices.size());
        std::vector<char> ok(its.vertices.size());
        for (size_t i = 0; i < its.vertices.size(); ++i) {
            const Eigen::Vector4d c = mvp * Eigen::Vector4d(its.vertices[i].x(), its.vertices[i].y(), its.vertices[i].z(), 1.0);
            ok[i] = c.w() > 1e-9;
            if (!ok[i]) continue;
            const double px = (c.x() / c.w() * 0.5 + 0.5) * cam.width, py = (0.5 - c.y() / c.w() * 0.5) * cam.height;
            sv[i] = Eigen::Vector3d((px - left) / step, (py - top) / step, c.z() / c.w());
        }
        for (const Vec3i32 &f : its.indices) {
            if (!ok[f[0]] || !ok[f[1]] || !ok[f[2]]) continue;
            const Eigen::Vector3d &a = sv[f[0]], &b = sv[f[1]], &c = sv[f[2]];
            const double area = (b.x() - a.x()) * (c.y() - a.y()) - (b.y() - a.y()) * (c.x() - a.x());
            if (std::abs(area) < 1e-12) continue;
            const int x0 = std::max(0, int(std::floor(std::min({a.x(), b.x(), c.x()}))));
            const int x1 = std::min(W - 1, int(std::ceil(std::max({a.x(), b.x(), c.x()}))));
            const int y0 = std::max(0, int(std::floor(std::min({a.y(), b.y(), c.y()}))));
            const int y1 = std::min(H - 1, int(std::ceil(std::max({a.y(), b.y(), c.y()}))));
            if (x0 > x1 || y0 > y1) continue;
            for (int y = y0; y <= y1; ++y)
                for (int x = x0; x <= x1; ++x) {
                    const double px = x + 0.5, py = y + 0.5;   // the cell's centre, as GL samples a pixel
                    const double w0 = ((b.x() - px) * (c.y() - py) - (b.y() - py) * (c.x() - px)) / area;
                    const double w1 = ((c.x() - px) * (a.y() - py) - (c.y() - py) * (a.x() - px)) / area;
                    const double w2 = 1.0 - w0 - w1;
                    if (w0 < 0 || w1 < 0 || w2 < 0) continue;
                    const double z = w0 * a.z() + w1 * b.z() + w2 * c.z();
                    if (z < -1.0 || z > 1.0) continue;   // outside the near / far planes
                    const size_t k = size_t(y) * W + x;
                    if (float(z) < depth[k]) { depth[k] = float(z); ids[k] = int(vi); }
                }
        }
    }
    std::set<int> seen;
    for (int id : ids)
        if (id >= 0) seen.insert(id);
    for (int id : seen) out.push_back({vols[id].obj, vols[id].inst, vols[id].vol, vols[id].model_part});
    return out;
}

namespace {

std::mutex g_preview_mutex;
bool       g_preview_on = false;
float      g_preview[4] = {0, 0, 0, 0};   // left, top, right, bottom in pixels

// SelItem helpers: an instance is selected as {obj, inst, -1}, or with all the others as {obj, -1, -1}
bool instance_selected(const std::set<SelItem> &s, int o, int i) { return s.count({o, i, -1}) || s.count({o, -1, -1}); }
bool volume_selected(const std::set<SelItem> &s, int o, int i, int v) { return s.count({o, i, v}) || instance_selected(s, o, i); }

// Selection::remove in Instance mode (do_remove_instance)
void remove_instance(Plater &p, std::set<SelItem> &s, int o, int i)
{
    if (s.erase({o, -1, -1})) {
        const Model &m = p.model();
        if (o < int(m.objects.size()))
            for (int k = 0; k < int(m.objects[o]->instances.size()); ++k)
                if (k != i) s.insert({o, k, -1});
    }
    s.erase({o, i, -1});
    for (auto it = s.begin(); it != s.end();)
        if (it->obj == o && it->inst == i) it = s.erase(it); else ++it;
}

// the gizmos where GLCanvas3D::on_mouse doesn't start the rectangle
bool rectangle_disabled()
{
    if (Painter::get().active()) return true;   // FdmSupports, Seam, MmSegmentation, FuzzySkin (and texture painting)
    if (MeasureGizmo::get().active()) return true;   // 2.5.4: Measure and Assembly too
    return Gizmos::get().active() == "cut";
}

// round 6 (T37, 2026-12-01): selection.rect {part: true} = Alt held at the mouse-down (GLCanvas3D::on_mouse sets
// m_volume_selection_mode = Volume). Alt changes Selection::add only while the selection is in Volume mode (a part picked
// in the list or Alt+clicked), so the rectangle is replayed on 2.5.1's Selection at GLVolume level: m_list (one GLVolume
// per object, volume and instance, in load_object's order), m_mode and update_type's m_type.
struct GLSel
{
    std::set<std::tuple<int, int, int>> list;   // (obj, vol, inst): the GLVolume index order
    bool volume_mode{false};                    // m_mode == Volume
    bool any_modifier{false}, any_volume{false};   // is_any_modifier(), is_any_volume()
    int  single_inst{-1};                       // get_instance_idx()
};

bool glv_modifier(const Model &m, int o, int v) { return !m.objects[o]->volumes[v]->is_model_part(); }   // GLVolume::is_modifier

// Selection::update_type: the full types switch the mode back to Instance ("ensures the correct mode")
void glv_update_type(GLSel &s, const Model &m)
{
    std::map<int, std::set<int>> content;
    for (const auto &[o, v, i] : s.list) content[o].insert(i);
    s.single_inst = content.size() == 1 && content.begin()->second.size() == 1 ? *content.begin()->second.begin() : -1;
    s.any_modifier = s.any_volume = false;
    if (s.list.empty()) return;
    bool full = false;
    if (s.list.size() == 1) {
        const auto &[o, v, i] = *s.list.begin();
        const ModelObject *mo = m.objects[o];
        if (glv_modifier(m, o, v)) s.any_modifier = true;                            // SingleModifier
        else if (mo->volumes.size() * mo->instances.size() == 1 || mo->volumes.size() == 1) full = true;   // SingleFullObject / Instance
        else s.any_volume = true;                                                    // SingleVolume
    } else if (content.size() == 1) {
        const int o = content.begin()->first;
        const ModelObject *mo = m.objects[o];
        const size_t vols = mo->volumes.size(), insts = mo->instances.size(), sel_insts = content.begin()->second.size();
        if (vols * insts == s.list.size()) full = true;                              // SingleFullObject
        else if (sel_insts == 1) {
            if (vols == s.list.size()) full = true;                                  // SingleFullInstance
            else {
                size_t modifiers = 0;
                for (const auto &[lo, lv, li] : s.list) modifiers += glv_modifier(m, lo, lv);
                s.any_volume = modifiers == 0;                                       // MultipleVolume
                s.any_modifier = modifiers == s.list.size();                         // MultipleModifier
            }
        } else if (sel_insts > 1 && sel_insts * vols == s.list.size()) full = true;  // MultipleFullInstance
    } else {
        size_t n = 0;
        for (const auto &[o, insts] : content) n += m.objects[o]->volumes.size() * m.objects[o]->instances.size();
        full = n == s.list.size();                                                   // MultipleFullObject
    }
    if (full) s.volume_mode = false;
}

GLSel glv_from(const Plater &p, const Model &m)
{
    GLSel s;
    for (const SelItem &it : p.selection) {
        if (it.obj < 0 || it.obj >= int(m.objects.size())) continue;
        const ModelObject *mo = m.objects[it.obj];
        s.volume_mode |= it.vol >= 0;
        for (int i = 0; i < int(mo->instances.size()); ++i)
            for (int v = 0; v < int(mo->volumes.size()); ++v)
                if ((it.inst < 0 || it.inst == i) && (it.vol < 0 || it.vol == v)) s.list.insert({it.obj, v, i});
    }
    glv_update_type(s, m);
    return s;
}

// back to SelItems: an instance with all its GLVolumes is {obj, inst, -1}, as the instance path stores it
std::set<SelItem> glv_to(const GLSel &s, const Model &m)
{
    std::map<std::pair<int, int>, std::set<int>> groups;
    for (const auto &[o, v, i] : s.list) groups[{o, i}].insert(v);
    std::set<SelItem> out;
    for (const auto &[oi, vols] : groups) {
        if (vols.size() == m.objects[oi.first]->volumes.size()) out.insert({oi.first, oi.second, -1});
        else for (int v : vols) out.insert({oi.first, oi.second, v});
    }
    return out;
}

// _update_selection_from_hover (state Select) with m_volume_selection_mode = Volume; false: nothing changed
bool glv_rect_select(Plater &p, const std::vector<Viewport::RectHit> &hits, bool add)
{
    const Model &m = p.model();
    std::vector<std::tuple<int, int, int>> hover;   // m_hover_volume_idxs: sorted GLVolume indices
    bool modifiers_only = true;
    for (const auto &hi : hits) {
        if (hi.obj < 0 || hi.obj >= int(m.objects.size()) || hi.vol < 0 || hi.vol >= int(m.objects[hi.obj]->volumes.size())) continue;
        hover.push_back({hi.obj, hi.vol, hi.inst});
        modifiers_only &= !hi.model_part;
    }
    std::sort(hover.begin(), hover.end());
    if (hover.empty()) return false;
    GLSel s = glv_from(p, m);
    bool contains_all = true;
    for (const auto &h : hover) contains_all &= s.list.count(h) > 0;
    if (contains_all) return false;
    if (!add) { s.list.clear(); glv_update_type(s, m); }   // clear() keeps m_mode
    for (const auto &[o, v, i] : hover) {
        if (modifiers_only) {   // add_volume: the modifier in Volume mode
            if (s.list.count({o, v, i})) continue;
            s.volume_mode = true;
            s.list.insert({o, v, i});
        } else {                // Selection::add(i, false)
            const bool modifier = glv_modifier(m, o, v);
            const bool keep_instance_mode = !s.volume_mode;
            bool needs_reset = s.any_modifier && !modifier;
            if (!needs_reset && (s.any_modifier || s.any_volume)) {
                const auto &[fo, fv, fi] = *s.list.begin();
                needs_reset = fo != o || fi != i;
            }
            if (needs_reset) { s.list.clear(); glv_update_type(s, m); }
            if (!keep_instance_mode) s.volume_mode = true;   // is_modifier ? Volume : m_volume_selection_mode (Volume)
            if (s.volume_mode) {
                if (s.list.empty() || i == s.single_inst) s.list.insert({o, v, i});
            } else {   // add_instance
                s.volume_mode = false;
                for (int k = 0; k < int(m.objects[o]->volumes.size()); ++k) s.list.insert({o, k, i});
            }
        }
        glv_update_type(s, m);
    }
    p.selection = glv_to(s, m);
    return true;
}

json reply(Plater &p, bool changed)
{
    json st = p.state();
    if (changed) {
        ++p.revision;
        st = p.state();
        Host::event("project", st);
    }
    st["selected"] = st["selection"];
    st["changed"] = changed;
    return st;
}

// selection.rect {x, y, w, h, deselect?, add?, part?}: canvas points; GLSelectionRectangle::stop_dragging +
// _update_selection_from_hover. add = Ctrl (here ⌘) held at the release: the selection is kept and added to
json select_rect(const json &a)
{
    Plater &p = Plater::get();
    Viewport &vp = Viewport::get();
    double x = a.at("x").get<double>(), y = a.at("y").get<double>(), w = a.at("w").get<double>(), h = a.at("h").get<double>();
    if (w < 0) x += w, w = -w;
    if (h < 0) y += h, h = -h;
    const bool deselect = a.value("deselect", false), add = a.value("add", false);
    if (rectangle_disabled()) return reply(p, false);
    const double k = vp.points_scale();
    const std::vector<Viewport::RectHit> hits = vp.rect_pick(x * k, y * k, (x + w) * k, (y + h) * k);
    std::set<SelItem> &sel = p.selection;
    if (hits.empty()) {
        // an empty rectangle clears the selection (not with Ctrl, not when deselecting)
        if (!add && !deselect && !sel.empty()) { sel.clear(); return reply(p, true); }
        return reply(p, false);
    }
    // part (Alt): 2.5.1's Selection replayed with m_volume_selection_mode = Volume; Alt never removes
    if (a.value("part", false) && !deselect) return reply(p, glv_rect_select(p, hits, add));
    bool modifiers_only = true;
    for (const auto &hi : hits) modifiers_only &= !hi.model_part;
    if (!deselect) {
        bool contains_all = true;
        for (const auto &hi : hits) contains_all &= volume_selected(sel, hi.obj, hi.inst, hi.vol);
        if (contains_all) return reply(p, false);
        if (!add) sel.clear();
        for (const auto &hi : hits) {
            if (modifiers_only) {   // Selection::add_volume: the modifiers themselves
                if (!instance_selected(sel, hi.obj, hi.inst)) sel.insert({hi.obj, hi.inst, hi.vol});
            } else {
                // Selection::add -> add_instance; a selection of modifiers is reset by a model part (is_any_modifier)
                for (auto it = sel.begin(); it != sel.end();)
                    if (it->vol >= 0) it = sel.erase(it); else ++it;
                if (!instance_selected(sel, hi.obj, hi.inst)) sel.insert({hi.obj, hi.inst, -1});
            }
        }
        return reply(p, true);
    }
    bool contains_any = false;
    for (const auto &hi : hits) contains_any |= volume_selected(sel, hi.obj, hi.inst, hi.vol);
    if (!contains_any) return reply(p, false);
    for (const auto &hi : hits) remove_instance(p, sel, hi.obj, hi.inst);
    return reply(p, true);
}

// selection.rect_preview {x, y, w, h} draws the dashed rectangle while the drag goes on; {} clears it
json rect_preview(const json &a)
{
    {
        std::lock_guard<std::mutex> l(g_preview_mutex);
        g_preview_on = a.contains("x") && !rectangle_disabled();
        if (g_preview_on) {
            const double k = Viewport::get().points_scale();
            double x = a.at("x").get<double>(), y = a.at("y").get<double>(), w = a.value("w", 0.0), h = a.value("h", 0.0);
            if (w < 0) x += w, w = -w;
            if (h < 0) y += h, h = -h;
            g_preview[0] = float(x * k), g_preview[1] = float(y * k), g_preview[2] = float((x + w) * k), g_preview[3] = float((y + h) * k);
        }
    }
    Viewport::get().request_redraw();
    return json::object();
}

static Commands reg({
    {"selection.rect", select_rect},
    {"selection.rect_preview", rect_preview},
});

} // namespace

// GLSelectionRectangle::render: the rectangle's outline, dashed (dash 0.01, gap 0.0075 of the NDC perimeter), 1.5 px, in
// ColorRGBA::ORCA(); drawn into ImGui's background list, under the ImGui windows as the desktop draws it before them
void selection_rectangle_content(int width, int height)
{
    float r[4];
    {
        std::lock_guard<std::mutex> l(g_preview_mutex);
        if (!g_preview_on) return;
        std::copy(g_preview, g_preview + 4, r);
    }
    ImDrawList *dl = ImGui::GetBackgroundDrawList();
    const ImU32 col = ImGui::GetColorU32(ImVec4(0.f, 150.f / 255.f, 136.f / 255.f, 1.f));
    const float thick = 1.5f * Viewport::get().points_scale();
    // the perimeter runs in NDC units (2 per canvas width / height), so a dash is 0.005 of the width along x and of the
    // height along y; one pattern runs on round the corners as the shader's perimeter coordinate does
    const float sx = 0.5f * float(std::max(width, 1)), sy = 0.5f * float(std::max(height, 1));
    // doubles, and every step moves on at least 1e-7: in floats t + seg rounded back to t once seg got tiny, and the
    // loop never ended (it filled the draw list until the frame hung)
    const double dash = 0.01, gap = 0.0075, period = dash + gap;
    double phase = 0.0;   // position in the pattern, NDC
    auto edge = [&](ImVec2 p0, ImVec2 p1, float scale) {
        const double len_px = std::hypot(double(p1.x - p0.x), double(p1.y - p0.y));
        if (len_px <= 0.0) return;
        const double len = len_px / double(scale);
        double t = 0.0;
        while (t < len) {
            const double in = std::fmod(phase + t, period);
            const double seg = in < dash ? dash - in : period - in;
            const double t1 = std::min(len, t + std::max(seg, 1e-7));
            if (in < dash) {
                const ImVec2 a(float(p0.x + (p1.x - p0.x) * t / len), float(p0.y + (p1.y - p0.y) * t / len));
                const ImVec2 b(float(p0.x + (p1.x - p0.x) * t1 / len), float(p0.y + (p1.y - p0.y) * t1 / len));
                dl->AddLine(a, b, col, thick);
            }
            t = t1;
        }
        phase = std::fmod(phase + len, period);
    };
    // from the bottom left corner, counter-clockwise as the GL line loop (left,bottom) -> (right,bottom) -> ...
    const ImVec2 lb(r[0], r[3]), rb(r[2], r[3]), rt(r[2], r[1]), lt(r[0], r[1]);
    edge(lb, rb, sx);
    edge(rb, rt, sy);
    edge(rt, lt, sx);
    edge(lt, lb, sy);
}

} // namespace orca
