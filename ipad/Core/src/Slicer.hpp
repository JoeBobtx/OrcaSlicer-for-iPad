// Slicing: one Print per plate, processed on a worker thread (desktop BackgroundSlicingProcess + the CLI's per plate
// loop in OrcaSlicer.cpp), results kept for the preview and for export.
#pragma once
#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <boost/thread.hpp>
#include <vector>

#include "libslic3r/GCode/GCodeProcessor.hpp"
#include "libslic3r/Print.hpp"
#include "PlateWarnings.hpp"

namespace orca {

struct PlateSlice
{
    std::vector<PlateNotice> notices;   // what the toolpaths raise (T73); written with the engine lock held
    std::unique_ptr<Slic3r::Print>  print;
    Slic3r::GCodeProcessorResult    result;
    std::string                     gcode_path;   // temporary file of the last export
    bool                            valid{false};
    unsigned                        result_id{0};
};

class Slicer
{
public:
    static Slicer &get();
    // start slicing plates (-1: all); returns false when a slice is already running
    bool start(int plate);
    void cancel();
    bool running() const { return m_running; }
    PlateSlice *slice(int plate);
    // round 5b: the plate's result only while it is still current (nothing changed since the slice: plates[].sliced);
    // null otherwise, so no stale G-code is exported or sent
    PlateSlice *current(int plate);
    void invalidate_all();
    std::mutex result_mutex;   // guards PlateSlice::result against the preview

private:
    void run(std::vector<int> plates);
    std::vector<std::unique_ptr<PlateSlice>> m_slices;
    boost::thread     m_thread;   // iOS: Slic3r::create_thread, 16 MB stack
    std::atomic<bool> m_running{false};
    std::atomic<bool> m_cancel{false};
    Slic3r::Print    *m_current{nullptr};
};

// Preferences "Auto slice after changes": a slice of the current plate after a settings change while the preview shows
void schedule_auto_reslice_if_needed();
// T34: whether the Preview shows (Plater::priv's preview state), set by Viewport::set_preview; the auto re-slice runs
// only then (slice.preview_shown stays for older apps)
void set_auto_reslice_preview_shown(bool shown);

} // namespace orca
