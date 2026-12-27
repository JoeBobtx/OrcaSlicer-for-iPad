// T71: which nozzle of a two-nozzle printer prints each filament (2.5.4 FilamentGroupPopup, FilamentMapDialog,
// PartPlate's filament maps) and what each nozzle can reach (GLVolumeCollection::check_outside_state's extruder areas).
#pragma once
#include <set>
#include <string>
#include <vector>

#include "libslic3r/PrintConfig.hpp"

namespace Slic3r { class Print; }

namespace orca {

// the edited printer is one of Bambu's with two nozzles (PartPlate's dual_bbl): its plates have a filament grouping
bool grouping_available();
// the plate's own filament map, else the project's (PartPlate::get_real_filament_maps); engine lock held, as for all here
std::vector<int> plate_filament_maps(int plate);
// the config a plate is sliced and checked with: each filament's settings are those of the nozzle it is assigned to
// (Plater::priv::update_background_process), then the plate's own settings
Slic3r::DynamicPrintConfig plate_full_config(int plate);
// iOS: a print's config ends up in the G-code's comments. Upstream leaves the printer's address and keys out there but
// not a Flashforge serial number; the line stays, empty.
void blank_printer_serial(Slic3r::DynamicPrintConfig &config);
// BackgroundSlicingProcess::process_fff: the grouping the engine chose is kept in the plate (it is saved in the project)
void keep_sliced_filament_maps(int plate, const Slic3r::Print &print);

// the objects a nozzle cannot reach with a filament that is assigned to it (ObjectFilamentResults)
struct NozzleReach
{
    std::set<int> filaments;        // 1-based; not empty: the plate cannot be sliced
    std::vector<int> objects;       // the objects named by the texts
    std::string   left, right;      // get_left_extruder_unprintable_text / get_right_extruder_unprintable_text
    bool          can_regroup{false};
    bool ok() const { return filaments.empty(); }
    std::string text() const { return left.empty() ? right : right.empty() ? left : left + "\n" + right; }
};
NozzleReach nozzle_reach(int plate);

// NozzleCount.cpp: how many physical nozzles an extruder of the edited multi-nozzle printer carries
bool nozzle_count_multi();
int  nozzle_count_of(int extruder, Slic3r::NozzleVolumeType type);
int  nozzle_count_all(int extruder);

} // namespace orca
