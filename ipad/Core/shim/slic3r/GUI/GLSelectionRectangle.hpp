// Stand-in for slic3r/GUI/GLSelectionRectangle.hpp (T72): the sketch tool's rubber band. The interface is upstream's; the
// band is drawn through the draw list (CadSketch.cpp).
#pragma once
#include <cmath>
#include <vector>
#include "libslic3r/Point.hpp"
#include "slic3r/GUI/GLModel.hpp"

namespace Slic3r { namespace GUI {
class GLCanvas3D;
class GLSelectionRectangle
{
public:
    enum EState { Off, Select, Deselect };
    void start_dragging(const Vec2d &p, EState state) { if (is_dragging() || state == Off) return; m_state = state; m_start = m_end = p; }
    void dragging(const Vec2d &p) { if (is_dragging()) m_end = p; }
    std::vector<unsigned int> contains(const std::vector<Vec3d> &points) const;
    void   stop_dragging() { m_state = Off; }
    void   render(const GLCanvas3D &canvas);
    bool   is_dragging() const { return m_state != Off; }
    EState get_state() const { return m_state; }
    float  get_width() const { return float(std::abs(m_start.x() - m_end.x())); }
    float  get_height() const { return float(std::abs(m_start.y() - m_end.y())); }
    float  get_left() const { return float(std::min(m_start.x(), m_end.x())); }
    float  get_right() const { return float(std::max(m_start.x(), m_end.x())); }
    float  get_top() const { return float(std::max(m_start.y(), m_end.y())); }
    float  get_bottom() const { return float(std::min(m_start.y(), m_end.y())); }

private:
    EState m_state{Off};
    Vec2d  m_start{Vec2d::Zero()}, m_end{Vec2d::Zero()};
};
}} // namespace Slic3r::GUI
