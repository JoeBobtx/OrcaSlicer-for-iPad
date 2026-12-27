// Round 6 Part C (IP.4): GLCanvas3D::_render_plate_switcher (2.5.1), focus mode's column of plate thumbnails at the top
// left of the 3D view, and PartPlateList::render_hover_tooltip, the plate icons' names under a hovering pointer. ImGui
// content for the overlay frame; the Metal renderer supplies the thumbnails' textures (ImTextureID).
#pragma once
#include <string>
#include <vector>

namespace orca {

struct PlateSwitcherItem
{
    void       *texture = nullptr;   // the plate's thumbnail (bottom row first, as ThumbnailData), nullptr while none
    bool        empty   = true;      // PartPlate::empty: no instance on the plate (drawn dimmed, its number faded)
    std::string name;                // the plate's name, for the tooltip
};

// hides_inactive (_hides_inactive_plates: focus mode in Prepare) with 2+ plates and no tool open, outside the Assembly view
bool plate_switcher_shown(int plate_count, bool hides_inactive);

// the column: the current plate framed in Orca green, a hovered one in grey (green-hover when it is the current one), a
// tap on another plate selects it and clears the selection (on a later frame, under the engine lock). True when it
// needs another frame.
// navigator: the 3D navigator is shown (the column stops above its corner)
bool plate_switcher_content(const std::vector<PlateSwitcherItem> &items, int current, bool dark, bool navigator);

// PartPlateList::render_hover_tooltip: the hovered plate icon's name (Viewport::m_hover_icon) at the pointer;
// locked: that plate's lock state (Lock / Unlock current plate)
void plate_icon_tooltip(int icon, bool locked);

} // namespace orca
