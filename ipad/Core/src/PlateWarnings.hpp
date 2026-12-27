// The desktop's plate warnings about filaments, nozzles and toolpaths (GLCanvas3D::_set_warning_notification): the ones
// known before slicing (GLCanvas3D::reload_scene, PartPlate's check_* functions) and the ones a sliced plate raises
// (GLCanvas3D::_set_warning_notification_if_needed).
#pragma once
#include <string>
#include <vector>
#include <nlohmann/json.hpp>

namespace orca {

struct PlateSlice;

struct PlateNotice
{
    std::string text;
    bool        error{false};       // red "Error:", else "WARNING:"
    bool        blocks{false};      // the plate cannot be sliced
    std::string link, link_text;    // a web page, "regroup" (filament grouping), "flushing" (flushing volumes) or ""
    int         object{-1}, instance{-1};
};

nlohmann::json notices_json(const std::vector<PlateNotice> &notices);

// engine lock held: the plate as it is now
std::vector<PlateNotice> plate_notices(int plate);
std::vector<PlateNotice> missing_plugin_notices();   // PluginPresets.cpp: the plugins the presets need
// engine lock not held, on the thread that filled ps.result: its toolpaths against the plate. Sets result.toolpath_outside
std::vector<PlateNotice> slice_notices(int plate, PlateSlice &ps);

} // namespace orca
