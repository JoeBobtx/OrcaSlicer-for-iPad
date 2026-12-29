// OrcaCore's Metal renderer: draws what the Android core's Viewport drew with GLES (bed / plates, the model volumes
// with selection and hover, the G-code preview from libvgcode's data), using the Viewport's camera and scene
// snapshot unchanged. Included from Objective-C++ only.
#pragma once
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

@class CAMetalLayer;
@protocol MTLDevice;

namespace orca {

class MetalRenderer
{
public:
    explicit MetalRenderer(std::string resources);   // resources: the folder with OrcaCore.metallib
    ~MetalRenderer();

    void attach(CAMetalLayer *layer, id<MTLDevice> device);
    void resize(int width_px, int height_px);
    // live window resize: the drawable keeps its size while the camera follows resize(); false applies the final size
    void set_live_resize(bool on);
    // the layer's contentsScale (the window's displayScale: it changes on an external monitor)
    void set_contents_scale(double scale);
    // one frame into the layer's next drawable; true while animating
    bool draw();
    // one frame offscreen (tests): BGRA8 pixels, top row first
    bool render_offscreen(id<MTLDevice> device, int width_px, int height_px, std::vector<uint8_t> &bgra);
    // pointer hover highlight (obj, inst), -1 for none
    void set_hover(int obj, int inst);

    // timings of the last frame, ms (GPU from the command buffer's GPU start/end)
    double last_cpu_ms() const;   // the work alone
    double last_wait_ms() const;  // the CPU's sleep until a frame is free (offscreen: until the GPU is done)
    bool   last_more() const;   // tests: whether the last frame asked for another, as drawFrame returns it
    double last_gpu_ms() const;
    size_t last_segments() const;
    bool   last_preview() const;    // it drew the toolpaths, not the objects
    size_t last_options() const;    // the marks: seams, retractions, filament changes...
    size_t last_fresh_segments() const;   // T85: those that the last frame saw and had not drawn from the frame before's list
    std::string path_diagnostics() const;   // tests: where the toolpath segments are

private:
    bool draw_frame();
    bool render_offscreen_frame(id<MTLDevice> device, int width_px, int height_px, std::vector<uint8_t> &bgra);
    struct Impl;
    std::unique_ptr<Impl> d;
};

} // namespace orca
