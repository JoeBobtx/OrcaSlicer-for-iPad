#pragma once
#include <string>
#include <vector>
#include <nlohmann/json.hpp>

namespace Slic3r { class PresetCollection; }

namespace orca {
using Slic3r::PresetCollection;
nlohmann::json presets_state();
// invalidates_slice (round 5b): every plate needs a new slice, as a config change invalidates the desktop's print;
// false only for changes that leave the G-code as it is (a printer's connection)
void           presets_changed(bool invalidates_slice = true);
void           invalidate_plate_slices();   // round 5b: every plate needs a new slice (Presets.cpp)
// T19: TabPrinter::m_base_preset_name set on the first load; TabPrinter::on_preset_loaded's nozzle part, also run after a
// project load (another base printer takes its remembered or default flow types) (Presets.cpp)
void           remember_printer_base();
void           printer_preset_loaded();
std::string    next_filament_color();   // Plater::get_next_color_for_filament (Presets.cpp)
// GUI_App::check_and_keep_current_preset_changes / apply_keeped_preset_modifications (Presets.cpp): Host::ask
// "unsaved_presets" for every dirty preset; buttons from "transfer", "discard", "save", "remember"; false when cancelled
bool           check_and_keep_current_preset_changes(const std::string &caption, const std::string &header,
                                                     const std::vector<std::string> &buttons, bool *postponed = nullptr);
void           apply_keeped_preset_modifications();
// GUI_App::check_and_save_current_preset_changes (Presets.cpp): "unsaved_presets" with Save / Discard (or Don't save);
// false when cancelled (T23: Open Project with modified presets)
bool           check_and_save_current_preset_changes(const std::string &caption, const std::string &header,
                                                     bool remember_choice = true, bool dont_save = false);
// T19 (NozzleCount.cpp): the multi-nozzle counts of 2.5.1 (MultiNozzleSync.cpp). TabPrinter::update seeds the edited
// printer's session-only extruder_nozzle_stats when missing; onNozzleVolumeTypeSwitch (volume_type a NozzleVolumeType);
// a card's {count, edit} badge (updateNozzleCountDisplay / enable_nozzle_count_edit)
void           nozzle_stats_preset_loaded();
// 2.5.1 Preset::save writes the diff against the parent, which never holds the session-only key, so the saved printer
// (as it is read back) has no extruder_nozzle_stats and deep_diff never marks it: drop it from the saved preset in memory
// 2.5.1: the key has no Tab field and the modified flag (is_dirty) is the shallow diff, so the deep dirty list never shows it
inline bool    nozzle_stats_key(const std::string &k) { return k.compare(0, 21, "extruder_nozzle_stats") == 0; }
void           nozzle_stats_preset_saved(PresetCollection &printers, const std::string &name);
void           nozzle_stats_volume_switched(int extruder, int volume_type);
nlohmann::json nozzle_count_badge(int extruder, bool editable_card);
// T19 (SettingsVariant.cpp): update_all_extruder_variants, every settings tab's extruder variant switch rebuilt after a
// nozzle_volume_type change (extruder_idx: that extruder's tag gets selected) or another printer / extruder count (-1)
void           settings_variants_update(int extruder_idx = -1);
void           settings_variants_presets_changed();   // from presets_changed: the tabs whose preset was loaded
} // namespace orca
