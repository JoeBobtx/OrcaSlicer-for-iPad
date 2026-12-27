// Stand-in for slic3r/GUI/GLModel.hpp (T72, the Design tool's sketch tool): world-space triangles; render() adds them to
// the draw list the Metal renderer draws (CadSketch.cpp).
#pragma once
#include <memory>
#include <vector>
#include "libslic3r/Color.hpp"
#include "libslic3r/Point.hpp"

namespace Slic3r { namespace GUI {
class GLModel
{
public:
    struct Geometry
    {
        enum class EPrimitiveType : unsigned char { Points, Triangles, TriangleStrip, TriangleFan, Lines, LineStrip, LineLoop };
        enum class EVertexLayout : unsigned char { P2, P2T2, P3, P3T2, P3N3 };
        struct Format { EPrimitiveType type{EPrimitiveType::Triangles}; EVertexLayout vertex_layout{EVertexLayout::P3}; };
        Format             format;
        std::vector<Vec3f> vertices;
        std::vector<unsigned> indices;
        ColorRGBA          color{ColorRGBA::BLACK()};
        void add_vertex(const Vec3f &p) { vertices.push_back(p); }
        void add_triangle(unsigned a, unsigned b, unsigned c) { indices.insert(indices.end(), {a, b, c}); }
        void reserve_vertices(size_t n) { vertices.reserve(n); }
        void reserve_indices(size_t n) { indices.reserve(n); }
        size_t vertices_count() const { return vertices.size(); }
        size_t indices_count() const { return indices.size(); }
        bool is_empty() const { return vertices.empty() || indices.empty(); }
    };
    void init_from(Geometry &&g) { m_geometry = std::move(g); }
    void set_color(const ColorRGBA &c) { m_geometry.color = c; }
    const ColorRGBA &get_color() const { return m_geometry.color; }
    void reset() { m_geometry = Geometry(); }
    bool is_initialized() const { return !m_geometry.is_empty(); }
    void render();

private:
    Geometry m_geometry;
};
}} // namespace Slic3r::GUI
