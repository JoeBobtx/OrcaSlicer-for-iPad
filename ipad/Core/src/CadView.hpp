#pragma once
// The Design view (T72) as the viewport, the renderer and the touch bridge see it: the desktop's sketch tool on our own
// 3D view. No OCCT here. Everything but open() and revision() runs under the core's lock.
#include "libslic3r/Point.hpp"
#include <vector>

namespace orca {
struct RenderVolume;
struct GizmoDrawList;

namespace cad_view {
bool     open();       // the Design tab is in front: the 3D view shows its bodies, not the plate
unsigned revision();   // bumped when the bodies must be drawn anew

enum class Touch { Press, Drag, Release, Cancel, DoubleTap, LongPress, Hover };
// x, y in the view's pixels, modifiers as wxMOD_*. True: the tool has this gesture, so the camera must not move.
bool touch(Touch kind, double x, double y, int modifiers = 0);

void render(GizmoDrawList &out);                 // the tool's own drawing; inside an ImGui frame (its labels are windows)
void volumes(std::vector<RenderVolume> &out);    // the bodies
bool section(Slic3r::Vec3d &normal, double &d);   // the Design view's level cut: what lies past the plane is hidden
} // namespace cad_view
} // namespace orca
