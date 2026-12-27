// Stand-in for slic3r/GUI/Camera.hpp (T72): the 3D view's camera (orca::Camera) as the sketch tool reads it.
#pragma once
#include <array>
#include "libslic3r/Point.hpp"

namespace orca { struct Camera; }

namespace Slic3r { namespace GUI {
struct Camera
{
    enum class EType : unsigned char { Unknown, Ortho, Perspective, Num_types };

    void               set(const orca::Camera &c);   // CadSketch.cpp
    EType              get_type() const { return m_type; }
    double             get_zoom() const { return m_zoom; }   // pixels per mm at the target
    const std::array<int, 4> &get_viewport() const { return m_viewport; }
    const Transform3d &get_view_matrix() const { return m_view; }
    const Transform3d &get_projection_matrix() const { return m_projection; }
    Vec3d              get_dir_right() const { return m_view.matrix().block<1, 3>(0, 0).transpose(); }
    Vec3d              get_dir_up() const { return m_view.matrix().block<1, 3>(1, 0).transpose(); }
    Vec3d              get_dir_forward() const { return -m_view.matrix().block<1, 3>(2, 0).transpose(); }
    Vec3d              get_position() const { return m_position; }
    const Vec3d       &get_target() const { return m_target; }

private:
    EType              m_type{EType::Ortho};
    double             m_zoom{1};
    std::array<int, 4> m_viewport{{0, 0, 1, 1}};
    Transform3d        m_view{Transform3d::Identity()}, m_projection{Transform3d::Identity()};
    Vec3d              m_position{Vec3d::Zero()}, m_target{Vec3d::Zero()};
};
}} // namespace Slic3r::GUI
