// Round 6 Part C (IP.4): the focus mode plate switcher and the plate icons' tooltips. See PlateSwitcher.hpp.
#include "PlateSwitcher.hpp"

#include <algorithm>
#include <mutex>

#include "Core.hpp"
#include "Gizmos.hpp"
#include "Host.hpp"
#include "ImGuiOverlay.hpp"
#include "Plater.hpp"
#include "Viewport.hpp"
#include "imgui.h"
#include "imgui_internal.h"
#include "slic3r/GUI/I18N.hpp"

namespace orca {

namespace {
// GLCanvas3D.cpp (2.5.1)
constexpr float NAVIGATOR_SIZE          = 128.f;
constexpr float CANVAS_TOOLBAR_MARGIN   = 10.f;
constexpr float PLATE_TOOLBAR_SCROLLBAR = 14.f;

int  g_switch_to = -1;          // a tapped plate, selected on the next frame that gets the engine lock
bool g_scrollbar = false;       // m_plate_switcher_scrollbar: shown while the pointer is over the column

ImVec2 operator+(ImVec2 a, ImVec2 b) { return {a.x + b.x, a.y + b.y}; }
ImVec2 operator-(ImVec2 a, ImVec2 b) { return {a.x - b.x, a.y - b.y}; }
ImVec2 operator*(ImVec2 a, float k) { return {a.x * k, a.y * k}; }

// push_plate_toolbar_scrollbar_style: 4 colours and 1 style var
void push_scrollbar_style(bool dark, float size)
{
    const ImVec4 grab(0.77f, 0.77f, 0.77f, dark ? .6f : 1.f);
    ImGui::PushStyleColor(ImGuiCol_ScrollbarBg, ImVec4(0.f, 0.f, 0.f, 0.f));
    ImGui::PushStyleColor(ImGuiCol_ScrollbarGrab, grab);
    ImGui::PushStyleColor(ImGuiCol_ScrollbarGrabHovered, grab);
    ImGui::PushStyleColor(ImGuiCol_ScrollbarGrabActive, grab);
    ImGui::PushStyleVar(ImGuiStyleVar_ScrollbarSize, size);
}

// plate_toolbar_keeps_scrollbar
bool keeps_scrollbar(bool shown, float size)
{
    const ImVec2 pos = ImGui::GetWindowPos();
    return ImGui::IsMouseHoveringRect(pos, pos + ImGui::GetWindowSize() + ImVec2(shown ? size : 0.f, 0.f), !shown) ||
           (ImGui::GetIO().MouseDown[0] && GImGui->ActiveId != 0 && GImGui->ActiveIdWindow == ImGui::GetCurrentWindow());
}

// ImGuiWrapper::tooltip
void tooltip(const std::string &text, float wrap)
{
    ImGui::BeginTooltip();
    ImGui::PushTextWrapPos(wrap);
    ImGui::TextUnformatted(text.c_str());
    ImGui::PopTextWrapPos();
    ImGui::EndTooltip();
}
} // namespace

bool plate_switcher_shown(int plate_count, bool hides_inactive)
{
    return hides_inactive && plate_count >= 2 && !Plater::get().assemble_view && !Gizmos::get().any_open();
}

bool plate_switcher_content(const std::vector<PlateSwitcherItem> &items, int current, bool dark, bool navigator)
{
    bool more = false;
    if (g_switch_to >= 0) {   // Plater::select_plate(i), then deselect_all, as the desktop's CallAfter
        std::unique_lock<std::recursive_mutex> lock(Core::get().mutex, std::try_to_lock);
        if (lock.owns_lock()) {
            const int i = g_switch_to;
            g_switch_to = -1;
            try {
                Core::get().call("plate.select", {{"plate", i}});
                Core::get().call("selection.set", {{"items", json::array()}});
            } catch (const std::exception &e) { Host::log(std::string("plate switcher: ") + e.what()); }
        }
        more = true;   // the new plate's first frame, or the lock is busy: again next frame
    }
    const int count = int(items.size());
    if (count < 2) return more;
    Viewport &vp = Viewport::get();
    const float sc        = Gizmos::get().ui_scale();
    const ImVec2 btn_size = ImVec2(72.f, 72.f) * sc;
    const ImVec2 padding  = ImVec2(8.f, 8.f) * sc;
    const float spacing   = 8.f * sc;
    const float rounding  = 4.f * sc;
    const float scrollbar = PLATE_TOOLBAR_SCROLLBAR * sc;
    // the top: below the app's bars (the safe insets) where the desktop clears its main toolbar and gizmo bar; the bottom
    // keeps clear of the navigator's corner (canvas_corner_height)
    const float canvas_h  = ImGui::GetIO().DisplaySize.y;
    const float top       = vp.inset(0) + CANVAS_TOOLBAR_MARGIN * sc;
    const float left      = vp.inset(1) + CANVAS_TOOLBAR_MARGIN * sc;
    const float corner    = navigator ? NAVIGATOR_SIZE : 0.f;
    const float content_h = count * (btn_size.y + spacing) - spacing + 2.f * padding.y;
    const float max_h     = std::max(btn_size.y + 2.f * padding.y, canvas_h - top - vp.inset(2) - (corner + CANVAS_TOOLBAR_MARGIN) * sc);
    const bool scroll     = g_scrollbar && content_h > max_h;

    const ImVec4 text_color  = dark ? ImVec4(.9f, .9f, .9f, 1.f) : ImVec4(.3f, .3f, .3f, 1.f);
    const ImVec4 empty_color = ImVec4(text_color.x, text_color.y, text_color.z, .45f);
    const ImVec4 hover       = ImVec4(0.67f, 0.67f, 0.67f, dark ? .6f : 1.f);   // plate_toolbar_hover_color
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, padding);
    ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(spacing, spacing));
    ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, scroll ? 6.f * sc : rounding + padding.x);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0.f);
    ImGui::PushStyleColor(ImGuiCol_WindowBg, dark ? ImVec4(.13f, .13f, .15f, .5f) : ImVec4(1.f, 1.f, 1.f, .7f));
    push_scrollbar_style(dark, scrollbar);

    ImGui::SetNextWindowPos(ImVec2(left, top), ImGuiCond_Always);
    ImGui::SetNextWindowSize(ImVec2(btn_size.x + 2.f * padding.x + (scroll ? scrollbar : 0.f), std::min(content_h, max_h)), ImGuiCond_Always);
    ImGui::Begin("##PlateSwitcher", nullptr, ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoTitleBar |
                                                 ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoSavedSettings |
                                                 (scroll ? 0 : ImGuiWindowFlags_NoScrollbar));
    ImDrawList *draw_list = ImGui::GetWindowDrawList();
    const ImU32 plate_bg  = dark ? IM_COL32(255, 255, 255, 10) : IM_COL32(0, 0, 0, 10);
    const ImU32 plate_dim = dark ? IM_COL32(30, 30, 30, 100) : IM_COL32(0, 0, 0, 50);
    for (int i = 0; i < count; ++i) {
        const PlateSwitcherItem &it = items[i];
        const bool is_current = i == current;
        const ImVec2 pos = ImGui::GetCursorScreenPos();
        ImGui::PushID(i);
        const bool clicked = ImGui::InvisibleButton("##plate", btn_size);
        ImGui::PopID();
        const bool hovered = ImGui::IsItemHovered();
        draw_list->AddRectFilled(pos, pos + btn_size, plate_bg, rounding);
        if (it.texture)   // ThumbnailData is bottom row first: the image flipped back by its uv
            draw_list->AddImageRounded(it.texture, pos, pos + btn_size, ImVec2(0.f, 1.f), ImVec2(1.f, 0.f), IM_COL32_WHITE, rounding);
        if (it.empty) draw_list->AddRectFilled(pos, pos + btn_size, plate_dim, rounding);
        if (is_current || hovered) {
            const float border = 2.f * sc;
            draw_list->AddRect(pos - ImVec2(border, border) * .5f, pos + btn_size + ImVec2(border, border) * .5f,
                               ImGui::GetColorU32(is_current ? (hovered ? ImGuiWrapper::COL_ORCA_HOVER : ImGuiWrapper::COL_ORCA) : hover),
                               rounding + border * .5f, 0, border);
        }
        draw_list->AddText(pos + ImVec2(4.f, 2.f) * sc, ImGui::GetColorU32(it.empty ? empty_color : text_color), std::to_string(i + 1).c_str());
        if (clicked && !is_current) {
            g_switch_to = i;
            more = true;
        }
        if (hovered) tooltip(_u8L("Plate") + " " + std::to_string(i + 1) + (it.name.empty() ? "" : " (" + it.name + ")"), ImGui::GetFontSize() * 20.f);
    }
    g_scrollbar = keeps_scrollbar(scroll, scrollbar);
    ImGui::End();
    ImGui::PopStyleColor(5);
    ImGui::PopStyleVar(5);
    return more;
}

void plate_icon_tooltip(int icon, bool locked)
{
    std::string text;
    switch (icon) {
    case 0: text = _u8L("Remove current plate (if not last one)"); break;
    case 1: text = _u8L("Auto orient objects on current plate"); break;
    case 2: text = _u8L("Arrange objects on current plate"); break;
    case 3: text = locked ? _u8L("Unlock current plate") : _u8L("Lock current plate"); break;
    case 4: text = _u8L("Customize current plate"); break;
    case 5: text = _u8L("Move plate to the front"); break;
    case 7: text = _u8L("Edit current plate name"); break;
    case 8: text = _u8L("Filament grouping"); break;
    default: return;   // 6, the IDEX mode: its tooltip names the modes (not ported)
    }
    const float scale = Gizmos::get().ui_scale();
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, {6 * scale, 3 * scale});
    ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, 3 * scale);
    ImGui::PushStyleColor(ImGuiCol_PopupBg, ImGuiWrapper::COL_WINDOW_BACKGROUND);
    ImGui::PushStyleColor(ImGuiCol_Border, {0, 0, 0, 0});
    ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(1.00f, 1.00f, 1.00f, 1.00f));
    ImGui::BeginTooltip();
    ImGui::TextUnformatted(text.c_str());
    ImGui::EndTooltip();
    ImGui::PopStyleColor(3);
    ImGui::PopStyleVar(2);
}

} // namespace orca
