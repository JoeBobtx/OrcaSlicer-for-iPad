// The project being edited: the model, its plates (desktop PartPlateList), the selection and the undo history.
#pragma once
#include <atomic>
#include <map>
#include <set>
#include <string>
#include <vector>

#include <nlohmann/json.hpp>

#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/PrintConfig.hpp"

namespace orca {

using json = nlohmann::json;

struct Plate
{
    std::string                  name;
    bool                         locked{false};
    Slic3r::DynamicPrintConfig   config;            // plate settings (bed type, print sequence, spiral mode ...)
    std::set<std::pair<int, int>> instances;        // (object, instance) on this plate
    std::set<std::pair<int, int>> outside;          // ... partly outside the printable area
    bool                         slice_valid{false};
    size_t                       id{next_id()};     // PartPlate's ObjectID: kept through moves, undo and redo
    static size_t next_id() { static std::atomic<size_t> last{0}; return ++last; }
};

// the plate tab's options (Tab.cpp plate_keys; the two *_sequence_choice keys are the tab's own switches, not plate data)
inline constexpr const char *PLATE_SETTING_KEYS[] = {"curr_bed_type", "skirt_start_angle", "print_sequence", "spiral_mode", "first_layer_print_sequence",
                                                     "other_layers_print_sequence", "other_layers_print_sequence_nums"};

struct SelItem
{
    int obj{-1};
    int inst{-1};   // -1: every instance of the object
    int vol{-1};    // -1: the whole object / instance
    bool operator<(const SelItem &o) const { return std::tie(obj, inst, vol) < std::tie(o.obj, o.inst, o.vol); }
    bool operator==(const SelItem &o) const { return obj == o.obj && inst == o.inst && vol == o.vol; }
};

class Plater
{
public:
    static constexpr int MAX_PLATES = 36;   // PartPlateList::MAX_PLATES_COUNT (round 6 Part C: project.state plates_max)
    static Plater &get();
    static int plate_settings_count(const Plate &pl);   // T37: how many of the plate tab's options the plate sets itself

    Slic3r::Model &model();

    // printer geometry, from the edited printer preset (Bed3D / BuildVolume on the desktop)
    Slic3r::Pointfs           bed_shape() const;
    Slic3r::BoundingBoxf      bed_box() const;     // the printable area of plate 0
    double                    printable_height() const;
    Slic3r::Vec3d             plate_origin(int i) const;   // PartPlateList::compute_origin
    Slic3r::BoundingBoxf3     plate_box(int i) const;
    int                       plate_cols() const;
    double                    plate_stride_x() const;
    double                    plate_stride_y() const;

    std::vector<Plate>        plates;
    int                       current_plate{0};
    std::set<SelItem>         selection;
    std::string               project_name;
    std::string               project_path;        // the 3MF this project was opened from / saved to
    std::string               project_document;    // the user's file of this project, whose copy the app opened or saved
    bool                      dirty{false};
    // Slic3r::put_other_changes: unsaved changes that no undo step and no revision shows (project information, attached
    // files, brim ears); the backup writes the project again when this moved (Backup.cpp)
    std::atomic<unsigned>     other_changes{0};
    void                      put_other_changes() { dirty = true; ++other_changes; }
    bool                      only_gcode{false};   // Plater::m_only_gcode: a G-code file is previewed, nothing to edit
    // the Assembly view (AssembleView canvas): instances at their assemble transformations, the parts exploded by the ratio
    std::atomic<bool>         assemble_view{false};
    std::atomic<bool>         assemble_part_mode{false};   // Selection::Volume in the assembly control's selection mode
    // round 6 (T36): (ModelVolume id, ModelInstance id) hidden in the Assembly view (GLCanvas3D::set_selected_visible)
    std::set<std::pair<size_t, size_t>> assemble_hidden;
    std::atomic<float>        explosion_ratio{1.f};
    // the instance matrix the canvas shows: its assemble transformation in the Assembly view
    Slic3r::Transform3d       shown_instance_matrix(const Slic3r::ModelInstance &mi) const;
    // bumped on every change (objects, volumes, instances, transforms, selection; changed(), undo / redo) and when an
    // undoable change starts (take_snapshot): the 3D view re-uploads meshes; a pick never answers from an older copy
    std::atomic<unsigned>     revision{0};
    // round 5b: bumped whenever plates' slices go stale; a slice that ends after a change made while it ran is not
    // marked sliced (the desktop's apply restarts the background process instead)
    std::atomic<unsigned>     slice_generation{0};
    // round 5b: a change made the slices of every plate (plate -1) or of one plate stale: plates[].sliced goes false, a
    // slice running now is not marked current, and unless keep_toolpaths the preview drops what it shows
    // (Plater::priv::update_background_process: reset_gcode_toolpaths; a tick change only marks the result invalid, so
    // the slider keeps its toolpaths for the next tick). Engine lock held. Returns whether a plate was sliced; the
    // caller sends the project event.
    bool invalidate_slices(int plate = -1, bool keep_toolpaths = false);
    // round 6 T56: plates whose slice results the next changed() keeps (plate.add; 2.5.1 keeps each PartPlate's result)
    std::vector<bool> keep_slices_once;

    // PartPlateList::reload_all_objects / notify_instance_update: which plate each instance is on
    void update_plates();
    int  plate_of(int obj, int inst) const;

    // PartPlateList::get_plate_ids / remap_custom_gcodes (2.5.4): the layer G-codes are keyed by plate index; after plates
    // were reordered, deleted or brought back by undo / redo they follow their plate
    std::vector<size_t> plate_ids() const;
    void                remap_custom_gcodes(const std::vector<size_t> &ids_before);

    // undo / redo (desktop: Plater::take_snapshot, UndoRedo::Stack)
    void take_snapshot(const std::string &name);
    bool undo();
    bool redo();

    bool has_item(const SelItem &i);           // the model has this object, instance and part
    void changed(bool snapshot_taken = true);   // after any edit: plates, dirty flag, event to the UI
    json state();
    json validation_json();   // round 6: project.state's validation (Validation.cpp)                               // what the object list / plate bar show

    void reset_project();
    // PartPlateList::create_plate / delete_plate: change the plate count, keeping every object where it is on its
    // plate (plate origins move when the number of columns changes)
    void resize_plates(size_t n);

private:
    struct Snapshot
    {
        std::string             name;
        Slic3r::Model           model;
        std::vector<Plate>      plates;
        int                     current_plate;
        std::set<SelItem>       selection;
        std::vector<double>     tower_x, tower_y;   // round 5b: the prime towers (model.wipe_tower in the desktop's)
    };
    std::vector<Snapshot> m_undo, m_redo;
    std::map<size_t, Slic3r::CustomGCode::Info> m_custom_gcodes_by_plate_id;   // of plates removed, until they come back
};

// round 6 (T37, ObjectList.cpp): the object list's selected rows (list.select, else the canvas selection as rows)
json list_selection_json();
// round 6 (T37, ObjectList.cpp): whether the list's selected rows hold the Cut connectors row, and
// ObjectList::set_extruder_for_selected_items on those rows (the menu's filament items go there for that row)
bool list_selection_has_info_row();
json list_set_extruder_for_selected_items(int extruder);
// round 6 (T26, ObjectList.cpp): the Fila. column's cell of an object (vol -1), a part (vol) or a height range (range_config)
json list_filament_cell(const Slic3r::ModelObject &mo, int vol, const Slic3r::ModelConfig *range_config);
// round 6 (T35, Layers.cpp): a height range's add button (ObjectLayers::create_layers_list: enabled when
// ObjectList::can_add_new_range_after_current gives no tooltip): {"add_enabled", "add_tooltip"} merged into the range's row
json layer_range_add_button(const Slic3r::ModelObject &mo, const Slic3r::t_layer_height_range &range);

// T72 (CadDesign.cpp): the project's recipe of the Design tool; the tool's document follows it when it is next used
void set_cad_recipe(const std::string &recipe);

} // namespace orca
