// OrcaCore.metal's uniform blocks, shared by MetalRenderer.mm and ThumbnailsMetal.mm so both pass every byte the shaders
// read (a shorter struct leaves the shader reading past the bytes set).
#pragma once
#include <simd/simd.h>

namespace orca {

struct FrameUniforms {
    simd_float4x4 view, projection, view_projection;
    simd_float4   light;           // the realistic view's static light, eye space; w 1 when it lights the scene
    // round 6 Part C, IP.3(b): the realistic view's shadow map (Realistic.hpp)
    simd_float4x4 shadow_vp;       // shadow_light_vp: world to the light's GL clip space
    simd_float4   shadow;          // x shadow_intensity (0: no map), y shadow_map_texel
    simd_float4   shadow_bounds;   // printbed_shadow's shadow_bounds: min xy, max xy
    // T59 (GCodeViewer set_tone / set_gloss): x exposure, y saturation, z gloss_strength (the toolpaths only)
    simd_float4   tone;
};
struct DrawUniforms {
    simd_float4x4 model, view_model;
    simd_float3x3 normal_matrix;
    simd_float4   color;
    simd_float4   slope;          // x: Show overhang on this volume, y: the overhang normal z, z: emission
    simd_float3x3 world_normal;
    simd_float4   clip_plane, color_clip, clip_color1, clip_color2, print_xy, print_z;   // gouraud.vs/.fs (round 6 Part C)
};
// T63: the "variable_layer_height" shader's uniforms (LayersEditing::MetalFrame)
struct LayersUniforms {
    float z_to_texture_row, z_texture_row_to_normalized, z_cursor, z_cursor_band_width;
    float object_max_z;   // > 0: the colour bar; 0: the object's parts
    float pad[3];
};
// T64: Texture displacement's shaders (GizmoDrawList::ShaderDraw), under setVertexBytes' 4 KB
struct TexDispUniforms {
    simd_float4x4 world, view_model;
    simd_float3x3 view_normal;       // view_normal_matrix: the view's rotation alone
    simd_float4 color, clip_plane;
    simd_float4 place;             // tiling_scale, tex_aspect, rotation_rad, depth_mm
    simd_float4 uv;                // uv_offset, height_tex_texel
    simd_float4 anchor;            // tex_anchor, midlevel
    simd_float4 eye;               // eye_model_pos, prefer_pure_de
    simd_float4 patch_center;      // w: checker_freq
    simd_float4 patch_axis;
    simd_float4 island_lin, island_tr;
    simd_int4    flags;             // use_vertex_uv, invert, volume_mirrored, projection_mode
    simd_int4    palette;           // palette_count, has_color_tex, pure_only, the uvcheck's mode
    simd_float4 palette_rgb[64];   // w: palette_a
    simd_float4 palette_lab[64];   // w: palette_b
};

} // namespace orca
