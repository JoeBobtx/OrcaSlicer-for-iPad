// "Center of mass" of the canvas menu (GLCanvas3D::CenterOfMass): markers of the plates, objects, supports and bodies,
// a tap on one shows its details. The class is upstream's, compiled from GLCanvas3D.cpp on a stand-in canvas.
#pragma once
#include <Eigen/Core>
#include <vector>

namespace orca {

struct Camera;

class CenterOfMass
{
public:
    // round 6 (Metal): one sphere octant of a marker, as GLModel::render drew it with gouraud_light
    struct Draw
    {
        const std::vector<float> *tris;   // P3N3 triangles (the octant's, kept for the process)
        Eigen::Matrix4f           view_model;
        float                     color[4];
    };
    static CenterOfMass &get();
    // the markers render() draws, recorded instead (Metal draws them with emission 0.1, depth test off)
    void record(const Camera &cam, bool preview, std::vector<Draw> &out);
    // GL thread: the markers over the scene of Prepare or Preview
    void render(const Camera &cam, bool preview);
    // GL thread, in the ImGui frame: the details of the picked marker
    void render_details(const Camera &cam, bool preview);
    // UI thread: a tap on the canvas; true when it hit a marker (or closed the details)
    bool tap(const Camera &cam, double x, double y, bool preview);
};

} // namespace orca
