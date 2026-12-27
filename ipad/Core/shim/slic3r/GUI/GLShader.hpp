// Stand-in for slic3r/GUI/GLShader.hpp (T72): the sketch tool draws world-space triangles in one colour, so its shader has
// nothing to do.
#pragma once
namespace Slic3r {
class GLShaderProgram
{
public:
    void start_using() {}
    void stop_using() {}
    template<class T> void set_uniform(const char *, const T &) {}
};
} // namespace Slic3r
