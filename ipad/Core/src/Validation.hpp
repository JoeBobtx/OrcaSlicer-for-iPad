// Plater::priv::update_background_process's validation of the current plate (Print::validate after every change), and
// GLCanvas3D::SequentialPrintClearance, which shows its by-object clearance hulls on the canvas.
#pragma once
#include <string>
#include <utility>
#include <vector>

#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/Polygon.hpp"

namespace Slic3r { struct StringObjectException; }

namespace orca {

struct PlateValidation
{
    unsigned    rev{~0u}, gen{~0u};
    int         plate{-1};
    bool        empty{true};            // nothing on the plate to print (background_process.empty())
    std::string error, opt_key;         // the validate error (push_validate_error_notification), "" when valid
    std::string link, link_text;   // "regroup": the error offers the filament grouping dialog (T71); a blocking PlateNotice's own link (T78)
    int         type{0};                // StringExceptionType (3: collision in by-object printing)
    int         object{-1};             // the object the error names, if any
    int         instance{-1};           // its instance, when the error names one (a by-object collision)
    std::vector<std::string> warnings;  // process_validation_warnings
    struct Warning   // its Jump to: the setting, the object, or a link (PlateNotice, T73); error: shown red
    {
        std::string text, opt_key;
        int         object{-1}, instance{-1};
        std::string link, link_text;
        bool        error{false};
    };
    std::vector<Warning> warning_items;   // the same warnings with what they name
    Slic3r::Polygons polygons;          // the clashing hulls (set_sequential_print_clearance_polygons, filled)
    std::vector<std::pair<Slic3r::Polygon, float>> heights;
    // update_sequential_clearance's parameters: by-object printing, the hull offset and the limits
    bool        by_object{false};
    bool        height_limits{false};   // PartPlate::render_height_limit's relevant_for_print_mode
    double      shrink{0}, printable_height{0}, height_to_lid{0}, height_to_rod{0};
    Slic3r::BoundingBox plate_box;      // PartPlate::get_bounding_box_crd
};

// Plater::post_process_string_object_exception: the readable text of a "filament does not suit the plate" message.
// Engine lock held; every StringObjectException of Print::validate goes through it
void post_process_validation(Slic3r::StringObjectException &err);
// engine lock held: the result for the current plate, computed again after a change (revision, slice generation, plate)
const PlateValidation &plate_validation();
// any thread: a copy of the last result
PlateValidation plate_validation_copy();

} // namespace orca
