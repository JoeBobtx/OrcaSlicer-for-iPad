// Stand-in for slic3r/GUI/ImGuiWrapper.hpp. The drawing members are the ones the Design tool's sketch labels use
// (CadSketch.cpp forwards them to the core's ImGui overlay).
#pragma once
#include <string>
#include "libslic3r/Color.hpp"

namespace Slic3r { namespace GUI {
class ImGuiWrapper
{
public:
    bool display_initialized() const { return true; }

    static void     push_common_window_style(float scale);
    static void     pop_common_window_style();
    static unsigned to_ImU32(const ColorRGBA &color);
    void set_next_window_pos(float x, float y, int flag, float pivot_x = 0.f, float pivot_y = 0.f);
    void set_next_window_bg_alpha(float alpha);
    bool begin(const std::string &name, int flags = 0);
    void end();
    void text(const std::string &label);
};
}} // namespace Slic3r::GUI
