// Stand-in for slic3r/GUI/GLCanvas3D.hpp (T72): what the sketch tool asks of the Design view (CadSketch.cpp).
#pragma once
#include "libslic3r/Line.hpp"
#include "libslic3r/Point.hpp"
#include "slic3r/GUI/GLModel.hpp"

namespace Slic3r { namespace GUI {
class GLCanvas3D
{
public:
    Linef3 mouse_ray(const Point &mouse_pos);   // through a pixel, top-left origin
    float  get_scale() const;
    void   set_as_dirty();
    void   zoom_to_volumes();
};
}} // namespace Slic3r::GUI
