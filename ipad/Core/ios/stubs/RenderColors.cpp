// Upstream 3DScene.cpp's adjust_color_for_rendering (extracted at build time), which LibVGCodeWrapper calls since
// v2.5.0-rc, and the two thresholds it reads: upstream's values in 3DScene.cpp (AGPL-3.0), which is not compiled here.
#include <algorithm>

#include "libslic3r/Color.hpp"

float FullyTransparentMaterialThreshold = 0.1f;
float FULL_BLACK_THRESHOLD              = 0.2f;

#include "slic3r/GUI/AdjustColor.inc"
