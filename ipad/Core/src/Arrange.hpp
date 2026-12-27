// The Arrange options popup's settings (desktop 2.5.1 GLCanvas3D::ArrangeSettings), shared by Arrange.cpp and the
// places that change them (a printer change, startup).
#pragma once

namespace orca {

// GLCanvas3D::ArrangeSettings: one set per print mode (by layer: "_fff", by object: "_fff_seq_print"), loaded once from
// the app config's "arrange" section (GLCanvas3D::load_arrange_settings). align_to_y_axis is kept in memory only.
struct ArrangeSettings
{
    float distance                            = 0.f;
    float accuracy                            = 0.65f;   // unused, as on the desktop
    bool  enable_rotation                     = false;
    bool  allow_multi_materials_on_same_plate = true;
    bool  avoid_extrusion_cali_region         = true;
    bool  is_seq_print                        = false;
    bool  align_to_y_axis                     = false;
};

// GLCanvas3D::get_arrange_settings: the set of the global print sequence (the edited print preset's print_sequence)
ArrangeSettings &arrange_settings();
// Sidebar::update_presets(TYPE_PRINTER): the current set's align_to_y_axis = printer_structure is i3
void arrange_settings_printer_changed();
// the same when the edited printer preset is not the one the rule last saw (a project load, a new printer)
void arrange_settings_check_printer();

} // namespace orca
