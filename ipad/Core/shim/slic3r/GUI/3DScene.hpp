// Stand-in for slic3r/GUI/3DScene.hpp (T72): the drawn bodies' boxes, for DesignSketchTool::fit_box.
#pragma once
#include <vector>
#include "libslic3r/BoundingBox.hpp"
#include "libslic3r/Color.hpp"

extern Slic3r::ColorRGBA adjust_color_for_rendering(const Slic3r::ColorRGBA &colors);   // for LibVGCodeWrapper.cpp; ios/stubs/RenderColors.cpp

namespace Slic3r {
class GLVolume
{
public:
    bool          is_active{true};
    BoundingBoxf3 box;
    const BoundingBoxf3 &transformed_bounding_box() const { return box; }
};
class GLVolumeCollection
{
public:
    std::vector<GLVolume *> volumes;
};
} // namespace Slic3r
