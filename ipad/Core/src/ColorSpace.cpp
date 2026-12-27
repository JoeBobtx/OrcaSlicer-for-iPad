// slic3r/Utils/ColorSpaceConvert: the colour space conversions (FlushVolCalc's RGB2HSV, the colour distances), copied
// out of its translation unit without its wxColour helpers
#include <array>
#include <algorithm>
#include <cmath>
#include <tuple>
#include "slic3r/Utils/ColorSpaceConvert.hpp"

// the file's constants (ColorSpaceConvert.cpp), which the copied functions use
const static float param_13    = 1.0f / 3.0f;
const static float param_16116 = 16.0f / 116.0f;
const static float Xn          = 0.950456f;
const static float Yn          = 1.0f;
const static float Zn          = 1.088754f;

#include "slic3r/GUI/Filaments.inc.csc"

namespace orca {
// GUI::calc_color_distance (GuiColor.cpp), 0..255 per channel
float filament_color_distance(const std::array<int, 3> &a, const std::array<int, 3> &b)
{
    float l[2][3];
    RGB2Lab(float(a[0]), float(a[1]), float(a[2]), &l[0][0], &l[0][1], &l[0][2]);
    RGB2Lab(float(b[0]), float(b[1]), float(b[2]), &l[1][0], &l[1][1], &l[1][2]);
    return DeltaE76(l[0][0], l[0][1], l[0][2], l[1][0], l[1][1], l[1][2]);
}
} // namespace orca
