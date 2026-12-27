// Stand-in for <glad/gl.h>, seen only by upstream's GUI/CAD/DesignSketchTool.cpp (T72): the few GL calls the sketch tool
// makes set the state that the GLModel stand-in copies into the draw list (Core/src/CadSketch.cpp); Metal draws that list.
#pragma once
typedef unsigned int  GLenum;
typedef unsigned char GLboolean;
enum : GLenum {
    GL_DEPTH_TEST = 0x0B71, GL_CULL_FACE = 0x0B44, GL_BLEND = 0x0BE2, GL_LESS = 0x0201, GL_LEQUAL = 0x0203, GL_ONE = 1,
    GL_SRC_ALPHA = 0x0302, GL_ONE_MINUS_SRC_ALPHA = 0x0303
};
constexpr GLboolean GL_FALSE = 0, GL_TRUE = 1;

namespace orca { namespace cadgl {
struct State { bool depth{true}, cull{true}, depth_write{true}; };
State &state();
}} // namespace orca::cadgl

inline void glEnable(GLenum cap)
{
    if (cap == GL_DEPTH_TEST) orca::cadgl::state().depth = true;
    if (cap == GL_CULL_FACE) orca::cadgl::state().cull = true;
}
inline void glDisable(GLenum cap)
{
    if (cap == GL_DEPTH_TEST) orca::cadgl::state().depth = false;
    if (cap == GL_CULL_FACE) orca::cadgl::state().cull = false;
}
inline void glDepthMask(GLboolean on) { orca::cadgl::state().depth_write = on != GL_FALSE; }
inline void glDepthFunc(GLenum) {}
inline void glBlendFunc(GLenum, GLenum) {}
inline void glBlendFuncSeparate(GLenum, GLenum, GLenum, GLenum) {}
#define glsafe(cmd) do { cmd; } while (false)
