// OrcaCore's Metal shaders (compiled into OrcaCore.metallib by Scripts/build-orcacore.sh).
// Ports of upstream OrcaSlicer's GLSL (resources/shaders/140): gouraud_light (models), flat (bed, grid, lines), and
// libvgcode's segment shader as instanced segments for the G-code preview.
#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float4x4 view;
    float4x4 projection;
    float4x4 view_projection;
    float4   light;             // round 6 Part C, the realistic view (IP.3): xyz the static shadow light in eye space
                                // (_static_light_dir_eye), w 1 when it replaces LIGHT_TOP_DIR (use_static_light)
    // IP.3(b): the shadow map (Realistic.hpp, MetalUniforms.h)
    float4x4 shadow_vp;         // shadow_light_vp: world to the light's GL clip space
    float4   shadow;            // x shadow_intensity (0: no map, the texture is a placeholder), y shadow_map_texel
    float4   shadow_bounds;     // printbed_shadow.fs: the plate area a shadow can reach, min xy then max xy
    float4   tone;              // T59, libvgcode's segments: x exposure, y saturation, z gloss_strength
};

struct DrawUniforms {
    float4x4 model;
    float4x4 view_model;        // view * model
    float3x3 normal_matrix;     // inverse transpose of view_model's 3x3
    float4   color;
    float4   slope;             // gouraud's SlopeDetection: x actived (0/1), y normal_z (round 6 Part C: Show overhang);
                                // z: gouraud_light's emission_factor (the centre of mass markers)
    float3x3 world_normal;      // slope.volume_world_normal_matrix: inverse transpose of model's 3x3
    // round 6 Part C, gouraud.vs/.fs:
    float4   clip_plane;        // clipping_plane (world): dot(world_pos, it) < 0 is cut away; (0,0,1,FLT_MAX) cuts nothing
    float4   color_clip;        // color_clip_plane: the cut gizmo's two part colours, either side of it
    float4   clip_color1, clip_color2;   // uniform_color_clip_plane_1 / _2
    float4   print_xy;          // print_volume.xy_data: the plate rectangle min x/y, max x/y
    float4   print_z;           // x, y: print_volume.z_data; z: print_volume.type + 1 (0 none, so a zeroed DrawUniforms shades nothing, 1 rectangle); w: use_color_clip_plane
};

// --- gouraud_light (resources/shaders/140/gouraud_light.vs/.fs)
constant float3 LIGHT_TOP_DIR = float3(-0.4574957, 0.4574957, 0.7624929);
constant float  LIGHT_TOP_DIFFUSE = 0.8 * 0.7;     // INTENSITY_CORRECTION 0.6 in upstream's 140 shaders x the ambient mix
constant float  LIGHT_TOP_SPECULAR = 0.125 * 0.7;
constant float  LIGHT_TOP_SHININESS = 20.0;
constant float3 LIGHT_FRONT_DIR = float3(0.6985074, 0.1397015, 0.6985074);
constant float  LIGHT_FRONT_DIFFUSE = 0.3 * 0.7;
constant float  INTENSITY_AMBIENT = 0.3;

struct MeshVertex {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
};

struct LitOut {
    float4 position [[position]];
    float2 intensity;           // x: diffuse + ambient, y: specular
    float3 world_pos;           // world_pos.xyz
    float  world_normal_z;      // the slope test's normal (0 when it is off)
    float3 eye_normal;          // gouraud.fs' eye_normal (the shadow's slope-scaled bias)
};

// gouraud.vs / phong.fs top_light_dir(): the realistic view's static shadows also light the scene from their light
static float3 top_light_dir(constant FrameUniforms &frame) { return frame.light.w > 0.5 ? frame.light.xyz : LIGHT_TOP_DIR; }

static float2 light_intensity(float3 eye_normal, float3 eye_position, float3 top_dir = LIGHT_TOP_DIR)
{
    float3 n = normalize(eye_normal);
    float2 i;
    float NdotL = max(dot(n, top_dir), 0.0);
    i.x = INTENSITY_AMBIENT + NdotL * LIGHT_TOP_DIFFUSE;
    i.y = LIGHT_TOP_SPECULAR * pow(max(dot(-normalize(eye_position), reflect(-top_dir, n)), 0.0), LIGHT_TOP_SHININESS);
    NdotL = max(dot(n, LIGHT_FRONT_DIR), 0.0);
    i.x += NdotL * LIGHT_FRONT_DIFFUSE;
    return i;
}

vertex LitOut mesh_vertex(MeshVertex in [[stage_in]],
                          constant FrameUniforms &frame [[buffer(1)]],
                          constant DrawUniforms &draw [[buffer(2)]])
{
    LitOut out;
    float4 eye = draw.view_model * float4(in.position, 1.0);
    out.intensity = light_intensity(draw.normal_matrix * in.normal, eye.xyz, top_light_dir(frame));
    out.position = frame.projection * eye;
    out.world_pos = (draw.model * float4(in.position, 1.0)).xyz;
    out.world_normal_z = draw.slope.x > 0.5 ? normalize(draw.world_normal * in.normal).z : 0.0;
    out.eye_normal = draw.normal_matrix * in.normal;
    return out;
}

// --- the realistic view's shadow map (gouraud.fs / phong.fs shadow_shade, printbed_shadow.fs; IP.3 part b). The map
// holds the light's depth as Metal draws it (GL clip z x 0.5 + 0.5, as GL's window depth); its rows run down.
static float shadow_occlusion(depth2d<float> map, float2 uv, float z, float texel)
{
    constexpr sampler s(coord::normalized, filter::nearest, address::clamp_to_edge);
    float sum = 0.0;
    for (int x = -2; x <= 2; ++x)   // 5x5 PCF: a smooth penumbra
        for (int y = -2; y <= 2; ++y) sum += z > map.sample(s, uv + float2(float(x), float(y)) * texel) ? 1.0 : 0.0;
    return sum / 25.0;
}
// the light's texel and depth of a world point; false past the far plane
static bool shadow_coords(float3 world_pos, constant FrameUniforms &frame, thread float2 &uv, thread float &z)
{
    const float4 lp = frame.shadow_vp * float4(world_pos, 1.0);
    const float3 p = lp.xyz / lp.w;
    z = p.z * 0.5 + 0.5;
    uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return z <= 1.0;
}
// a lighting multiplier in [1 - shadow_intensity, 1]; the slope-scaled bias suppresses self-shadow acne
static float shadow_shade(float3 world_pos, float3 eye_normal, constant FrameUniforms &frame, depth2d<float> map)
{
    if (frame.shadow.x <= 0.0) return 1.0;
    float2 uv;
    float z;
    if (!shadow_coords(world_pos, frame, uv, z)) return 1.0;
    const float NdotL = dot(normalize(eye_normal), top_light_dir(frame));
    const float bias = mix(0.0004, 0.004, clamp(1.0 - NdotL, 0.0, 1.0));
    return 1.0 - frame.shadow.x * shadow_occlusion(map, uv, z - bias, frame.shadow.y);
}

// the casters' depth from the light (_render_shadows), clipped as the objects are
struct ShadowOut {
    float4 position [[position]];
    float3 world_pos;
};
vertex ShadowOut shadow_vertex(MeshVertex in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]])
{
    ShadowOut out;
    out.position = draw.view_model * float4(in.position, 1.0);   // here the light's (Metal) clip matrix x model
    out.world_pos = (draw.model * float4(in.position, 1.0)).xyz;
    return out;
}
fragment void shadow_fragment(ShadowOut in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]])
{
    if (dot(float4(in.world_pos, 1.0), draw.clip_plane) < 0.0) discard_fragment();
}

// printbed_shadow.vs/.fs: the plate as a receiver of the same map, black at shadow_intensity x the occlusion
struct PlateShadowOut {
    float4 position [[position]];
    float3 world_pos;
};
struct PlateShadowVertex {   // the plate mask: world x y z, at z 0
    float3 position [[attribute(0)]];
};
vertex PlateShadowOut plate_shadow_vertex(PlateShadowVertex in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]])
{
    PlateShadowOut out;
    out.position = frame.view_projection * float4(in.position, 1.0);
    out.world_pos = in.position;
    return out;
}
fragment float4 plate_shadow_fragment(PlateShadowOut in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]],
                                      depth2d<float> shadow_map [[texture(4)]])
{
    if (any(in.world_pos.xy < frame.shadow_bounds.xy) || any(in.world_pos.xy > frame.shadow_bounds.zw)) discard_fragment();
    float2 uv;
    float z;
    if (!shadow_coords(in.world_pos, frame, uv, z)) discard_fragment();
    const float occ = shadow_occlusion(shadow_map, uv, z - 0.0004, frame.shadow.y);   // a pure receiver: a tiny bias
    if (occ <= 0.0) discard_fragment();
    return float4(0.0, 0.0, 0.0, frame.shadow.x * occ);
}

// --- ssao.vs/.fs (_render_ssao_pass, IP.3 part c): the scene drawn offscreen, then composited with a slope-based
// occlusion from its depth: only valleys and creases darken, flat and smoothly curved surfaces keep their tone
struct SsaoUniforms {
    float4x4 inv_projection;    // inv_projection_matrix: Metal clip (z 0..1) to eye space
    float4   up_view;           // xyz: world +Z in eye space
    float2   inv_tex_size;
    float    z_far;
    float    pad;
};
struct SsaoOut {
    float4 position [[position]];
};
vertex SsaoOut ssao_vertex(uint vid [[vertex_id]])   // one triangle over the target
{
    const float2 p = float2(float((vid << 1) & 2), float(vid & 2)) * 2.0 - 1.0;
    SsaoOut out;
    out.position = float4(p, 0.0, 1.0);
    return out;
}
// T29: Preferences > Graphics "FXAA" (opengl_fxaa_enabled): 2.5.1 resources/shaders/140/fxaa.fs on the finished frame
fragment float4 fxaa_fragment(SsaoOut in [[stage_in]], texture2d<float> tex [[texture(0)]])
{
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    const float2 inv = 1.0 / float2(tex.get_width(), tex.get_height());
    const float2 uv = in.position.xy * inv;
    const float3 rgbNW = tex.sample(s, uv + float2(-1.0, -1.0) * inv).rgb;
    const float3 rgbNE = tex.sample(s, uv + float2(1.0, -1.0) * inv).rgb;
    const float3 rgbSW = tex.sample(s, uv + float2(-1.0, 1.0) * inv).rgb;
    const float3 rgbSE = tex.sample(s, uv + float2(1.0, 1.0) * inv).rgb;
    const float3 rgbM  = tex.sample(s, uv).rgb;
    const float3 luma_coeff = float3(0.299, 0.587, 0.114);
    const float lumaNW = dot(rgbNW, luma_coeff), lumaNE = dot(rgbNE, luma_coeff);
    const float lumaSW = dot(rgbSW, luma_coeff), lumaSE = dot(rgbSE, luma_coeff), lumaM = dot(rgbM, luma_coeff);
    const float lumaMin = min(lumaM, min(min(lumaNW, lumaNE), min(lumaSW, lumaSE)));
    const float lumaMax = max(lumaM, max(max(lumaNW, lumaNE), max(lumaSW, lumaSE)));
    float2 dir = float2(-((lumaNW + lumaNE) - (lumaSW + lumaSE)), ((lumaNW + lumaSW) - (lumaNE + lumaSE)));
    const float FXAA_REDUCE_MIN = 1.0 / 128.0, FXAA_REDUCE_MUL = 1.0 / 8.0, FXAA_SPAN_MAX = 8.0;
    const float dirReduce = max((lumaNW + lumaNE + lumaSW + lumaSE) * (0.25 * FXAA_REDUCE_MUL), FXAA_REDUCE_MIN);
    const float rcpDirMin = 1.0 / (min(abs(dir.x), abs(dir.y)) + dirReduce);
    dir = min(float2(FXAA_SPAN_MAX), max(float2(-FXAA_SPAN_MAX), dir * rcpDirMin)) * inv;
    const float3 rgbA = 0.5 * (tex.sample(s, uv + dir * (1.0 / 3.0 - 0.5)).rgb + tex.sample(s, uv + dir * (2.0 / 3.0 - 0.5)).rgb);
    const float3 rgbB = rgbA * 0.5 + 0.25 * (tex.sample(s, uv + dir * -0.5).rgb + tex.sample(s, uv + dir * 0.5).rgb);
    const float lumaB = dot(rgbB, luma_coeff);
    return (lumaB < lumaMin || lumaB > lumaMax) ? float4(rgbA, 1.0) : float4(rgbB, 1.0);
}
static float3 ssao_view_pos(int2 pixel, depth2d<float> depth, constant SsaoUniforms &u)
{
    const int2 size = int2(depth.get_width(), depth.get_height());
    const int2 p = clamp(pixel, int2(0), size - 1);
    const float d = depth.read(uint2(p));
    const float2 uv = (float2(p) + 0.5) * u.inv_tex_size;
    const float4 v = u.inv_projection * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, d, 1.0);   // rows run down
    return v.xyz / v.w;
}
fragment float4 ssao_fragment(SsaoOut in [[stage_in]], constant SsaoUniforms &u [[buffer(0)]],
                              texture2d<float> color_tex [[texture(0)]], depth2d<float> depth [[texture(1)]])
{
    const int2 pixel = int2(in.position.xy);
    const float3 color = color_tex.read(uint2(pixel)).rgb;
    if (depth.read(uint2(pixel)) >= 0.9999) return float4(color, 1.0);   // the background
    const float3 center = ssao_view_pos(pixel, depth, u);
    // view_normal: the neighbours right and above (GL's +y is the row above here)
    const float3 n_raw = cross(ssao_view_pos(pixel + int2(1, 0), depth, u) - center, ssao_view_pos(pixel + int2(0, -1), depth, u) - center);
    const float len = length(n_raw);
    const float3 normal = len > 1e-8 ? n_raw / len : float3(0.0, 0.0, 1.0);
    const float up_factor = clamp(dot(normal, u.up_view.xyz), 0.0, 1.0);
    const int radius = int(mix(2.0, 4.0, -center.z / u.z_far));
    const int2 offsets[12] = {int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1), int2(1, 1), int2(-1, 1), int2(1, -1), int2(-1, -1),
                              int2(2, 0), int2(-2, 0), int2(0, 2), int2(0, -2)};
    const float SLOPE_MIN = 0.08, SLOPE_MAX = 0.60;   // ~5 degrees (above the depth noise of a flat surface) .. ~37, a crease
    float occlusion = 0.0;
    for (int i = 0; i < 12; ++i) {
        const float3 delta = ssao_view_pos(pixel + offsets[i] * radius, depth, u) - center;
        const float dist = length(delta);
        const float rise = dist > 1e-6 ? dot(delta, normal) / dist : 0.0;
        if (rise > SLOPE_MIN) occlusion += pow(clamp((rise - SLOPE_MIN) / (SLOPE_MAX - SLOPE_MIN), 0.0, 1.0), 2.0);
    }
    const float ao = clamp(1.0 - occlusion / 12.0 * 0.6, mix(0.45, 0.70, up_factor), 1.0);
    return float4(color * ao, 1.0);
}

// gouraud.fs before the lighting: the clipping plane's discard, the cut's part colours, the overhang highlight and
// the darker colour outside the print volume
static float4 slope_color(float3 world_pos, float world_normal_z, constant DrawUniforms &draw)
{
    const float4 wp = float4(world_pos, 1.0);
    if (dot(wp, draw.clip_plane) < 0.0) discard_fragment();
    float4 c = draw.color;
    if (draw.print_z.w > 0.5) c.rgb = dot(wp, draw.color_clip) < 0.0 ? draw.clip_color1.rgb : draw.clip_color2.rgb;
    if (draw.slope.x > 0.5) {   // gouraud.fs: the bed contact light blue, the overhangs half light red
        if (world_pos.z < 0.1 && world_pos.z > -0.1) c = float4(0.73, 1.0, 1.0, 0.8);
        else if (world_normal_z < draw.slope.y - 0.0001) c = float4(c.rgb * 0.5 + float3(0.78, 0.0, 0.0) * 0.5, 0.8);
    }
    if (draw.print_z.z > 0.5) {   // rectangle: the part outside it a third darker
        const float3 lo = world_pos - float3(draw.print_xy.x, draw.print_xy.y, draw.print_z.x);
        const float3 hi = world_pos - float3(draw.print_xy.z, draw.print_xy.w, draw.print_z.y);
        if (any(lo < 0.0) || any(hi > 0.0)) c.rgb = mix(c.rgb, float3(0.0), 0.3333);
    }
    return c;
}
static float4 slope_color(LitOut in, constant DrawUniforms &draw) { return slope_color(in.world_pos, in.world_normal_z, draw); }

fragment float4 mesh_fragment(LitOut in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]])
{
    const float4 c = slope_color(in, draw);
    return float4(float3(in.intensity.y) + c.rgb * (in.intensity.x + draw.slope.z), c.a);
}

// gouraud.fs in the realistic view with Phong off: the same light, times shadow_shade()
fragment float4 mesh_shadow_fragment(LitOut in [[stage_in]],
                                     constant FrameUniforms &frame [[buffer(1)]],
                                     constant DrawUniforms &draw [[buffer(2)]],
                                     depth2d<float> shadow_map [[texture(4)]])
{
    const float4 c = slope_color(in, draw);
    const float shade = shadow_shade(in.world_pos, in.eye_normal, frame, shadow_map);
    return float4((float3(in.intensity.y) + c.rgb * (in.intensity.x + draw.slope.z)) * shade, c.a);
}

// --- phong (resources/shaders/140/phong.vs/.fs): the realistic view with Phong shading (round 6 Part C, IP.3),
// per pixel Blinn-Phong from the same two lights, brighter and glossier, plus a round window's reflection
constant float PHONG_TOP_DIFFUSE = 0.85 * 0.6;     // INTENSITY_CORRECTION 0.6
constant float PHONG_TOP_SPECULAR = 0.35 * 0.6;
constant float PHONG_TOP_SHININESS = 32.0;
constant float PHONG_FRONT_DIFFUSE = 0.35 * 0.6;
constant float PHONG_FRONT_SPECULAR = 0.12 * 0.6;
constant float PHONG_FRONT_SHININESS = 16.0;
constant float PHONG_AMBIENT = 0.25;

struct PhongOut {
    float4 position [[position]];
    float3 eye_normal;
    float3 eye_position;
    float3 world_pos;
    float  world_normal_z;
};

vertex PhongOut phong_vertex(MeshVertex in [[stage_in]],
                             constant FrameUniforms &frame [[buffer(1)]],
                             constant DrawUniforms &draw [[buffer(2)]])
{
    PhongOut out;
    const float4 eye = draw.view_model * float4(in.position, 1.0);
    out.eye_normal = draw.normal_matrix * in.normal;
    out.eye_position = eye.xyz;
    out.position = frame.projection * eye;
    out.world_pos = (draw.model * float4(in.position, 1.0)).xyz;
    out.world_normal_z = draw.slope.x > 0.5 ? normalize(draw.world_normal * in.normal).z : 0.0;
    return out;
}

static float soft_circle(float2 p, float2 center, float radius, float blur)
{
    return 1.0 - smoothstep(radius - blur, radius, distance(p, center));
}

// compute_window_reflection: the camera-fixed top light seen as a round window in the surface
static float3 window_reflection(float3 n, float3 v)
{
    const float3 r = normalize(reflect(-LIGHT_TOP_DIR, n));
    const float2 uv = (r.xy / (1.0 + max(r.z, 0.3))) * 2.2;
    const float blur = 0.12 + fwidth(uv).x * 0.8 * 1.5;
    const float window = soft_circle(uv, float2(0.0), 0.5, blur);
    const float fresnel = pow(1.0 - max(dot(n, v), 0.0), 1.2);
    const float facing = smoothstep(-0.4, 0.6, r.z);
    return float3(clamp(window * (0.15 + 0.15 * fresnel) * facing, 0.0, 0.25));
}

fragment float4 phong_fragment(PhongOut in [[stage_in]],
                               constant FrameUniforms &frame [[buffer(1)]],
                               constant DrawUniforms &draw [[buffer(2)]],
                               depth2d<float> shadow_map [[texture(4)]])
{
    const float4 c = slope_color(in.world_pos, in.world_normal_z, draw);
    const float3 n = normalize(in.eye_normal);
    const float3 v = normalize(-in.eye_position);
    const float3 top = top_light_dir(frame);
    float diffuse = PHONG_AMBIENT + max(dot(n, top), 0.0) * PHONG_TOP_DIFFUSE;
    float specular = PHONG_TOP_SPECULAR * pow(max(dot(n, normalize(top + v)), 0.0), PHONG_TOP_SHININESS);
    diffuse += max(dot(n, LIGHT_FRONT_DIR), 0.0) * PHONG_FRONT_DIFFUSE;
    specular += PHONG_FRONT_SPECULAR * pow(max(dot(n, normalize(LIGHT_FRONT_DIR + v)), 0.0), PHONG_FRONT_SHININESS);
    const float shade = shadow_shade(in.world_pos, in.eye_normal, frame, shadow_map);
    const float3 lit = float3(specular) + window_reflection(n, v) + c.rgb * diffuse;   // PHONG_BRIGHTNESS 1
    return float4(clamp(lit * shade, 0.0, 1.0), c.a);
}

// GLVolume::render_with_outline (Show outline, Preferences): the selected volume's depth drawn alone into a texture,
// then the volume again keeping only the silhouette the depth steps make (gouraud.fs' DetectSilho by leoneruggiero,
// https://www.shadertoy.com/view/DslXz2), in the backface colour
struct OutlineUniforms {
    float2 screen_size;
    float  z_near, z_far;
};

static float outline_depth(depth2d<float> t, int2 c)
{
    const int2 hi = int2(t.get_width(), t.get_height()) - 1;
    return abs(t.read(uint2(clamp(c, int2(0), hi))));
}

static float outline_tolerance(float d, float k, constant OutlineUniforms &o)
{
    const float A = -(o.z_far + o.z_near) / (o.z_far - o.z_near);
    const float B = -2.0 * o.z_far * o.z_near / (o.z_far - o.z_near);
    d = d * 2.0 - 1.0;
    return -k * (d + A) * (d + A) / B;
}

static float outline_silho(depth2d<float> t, int2 c, int2 dir, constant OutlineUniforms &o)
{
    const float x0 = outline_depth(t, c - dir * 2), x1 = outline_depth(t, c - dir), x2 = outline_depth(t, c), x3 = outline_depth(t, c + dir);
    const float r0 = x1 + (x1 - x0) - x2;
    const float r1 = x2 + (x2 - x3) - x1;
    const float tol = outline_tolerance(x2, 0.04, o);
    return smoothstep(0.0, tol * tol, max(-r0 * r1, 0.0));
}

static float outline_silho(depth2d<float> t, int2 c, constant OutlineUniforms &o)
{
    return max(outline_silho(t, c, int2(1, 0), o), outline_silho(t, c, int2(0, 1), o));
}

fragment float4 mesh_outline_fragment(LitOut in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]],
                                      constant OutlineUniforms &o [[buffer(3)]], depth2d<float> depth_tex [[texture(0)]])
{
    const float4 c0 = slope_color(in, draw);
    const float3 lit = float3(in.intensity.y) + c0.rgb * in.intensity.x;
    const int2 c = int2(in.position.xy);
    float s = outline_silho(depth_tex, c, o);
    s = max(s, outline_silho(depth_tex, c + int2(1, 0), o));   // INFLATE 1: thicker lines
    s = max(s, outline_silho(depth_tex, c + int2(0, 1), o));
    if (s < 0.01) discard_fragment();
    const float brightness = dot(lit, float3(0.2126, 0.7152, 0.0722));   // getBackfaceColor
    const float3 back = brightness > 0.75 ? float3(0.11, 0.165, 0.208) : float3(0.988, 0.988, 0.988);
    return float4(mix(lit, back, s), c0.a);
}

// Show wireframe (mm_gouraud.fs' show_wireframe): each triangle's edges in a stroke colour, from its barycentric
// coordinates (Apple GPUs give them to the fragment; upstream passes them as a vertex attribute)
fragment float4 mesh_wire_fragment(LitOut in [[stage_in]], float3 bary [[barycentric_coord]], constant DrawUniforms &draw [[buffer(2)]])
{
    const float4 c = slope_color(in, draw);
    const float brightness = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));   // getWireframeColor
    const float3 stroke = brightness > 0.75 ? float3(0.11, 0.165, 0.208) : float3(0.988, 0.988, 0.988);
    const float3 a3 = smoothstep(float3(0.0), fwidth(bary) * 1.0, bary);  // edgeFactor(1.0)
    const float3 tri = mix(stroke, c.rgb, min(min(a3.x, a3.y), a3.z));
    return float4(float3(in.intensity.y) + tri * in.intensity.x, c.a);
}

// round 6 T12: a mesh in one flat colour (GLGizmoSimplify's wireframe, drawn in line fill mode over the preview)
fragment float4 mesh_color_fragment(LitOut in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]])
{
    return draw.color;
}

// Show wireframe where the GPU has no barycentric coordinates (the iOS Simulator): a second pass over the shaded model
// in line fill mode, each edge in the stroke colour getWireframeColor picks for the surface under it
fragment float4 mesh_edge_fragment(LitOut in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]])
{
    const float4 c = slope_color(in, draw);
    const float brightness = dot(c.rgb, float3(0.2126, 0.7152, 0.0722));
    const float3 stroke = brightness > 0.75 ? float3(0.11, 0.165, 0.208) : float3(0.988, 0.988, 0.988);
    return float4(float3(in.intensity.y) + stroke * in.intensity.x, c.a);
}

// --- X-ray (resources/shaders/140/xray.vs/.fs): every surface a thin translucent layer of its colour, denser edge-on;
// drawn with depth writes off and back faces kept, so overlapping geometry reads denser
struct XrayOut {
    float4 position [[position]];
    float3 eye_normal;
    float3 eye_position;
    float3 world_pos;
};

vertex XrayOut xray_vertex(MeshVertex in [[stage_in]],
                           constant FrameUniforms &frame [[buffer(1)]],
                           constant DrawUniforms &draw [[buffer(2)]])
{
    XrayOut out;
    const float4 eye = draw.view_model * float4(in.position, 1.0);
    out.eye_normal = draw.normal_matrix * in.normal;
    out.eye_position = eye.xyz;
    out.position = frame.projection * eye;
    out.world_pos = (draw.model * float4(in.position, 1.0)).xyz;
    return out;
}

fragment float4 xray_fragment(XrayOut in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]])
{
    if (dot(float4(in.world_pos, 1.0), draw.clip_plane) < 0.0) discard_fragment();   // xray.fs: clipping_planes_dots
    const float facing = abs(dot(normalize(in.eye_normal), normalize(-in.eye_position)));
    const float density = mix(0.65, 0.12, pow(facing, 2.0));   // EDGE_DENSITY, FACE_DENSITY, EDGE_FALLOFF
    return float4(draw.color.rgb, density * draw.color.a);
}

// --- flat (resources/shaders/140/flat.vs/.fs): bed fill, grid and outlines
struct FlatVertex {
    float3 position [[attribute(0)]];
};
struct FlatOut {
    float4 position [[position]];
};

vertex FlatOut flat_vertex(FlatVertex in [[stage_in]],
                           constant FrameUniforms &frame [[buffer(1)]],
                           constant DrawUniforms &draw [[buffer(2)]])
{
    FlatOut out;
    out.position = frame.view_projection * draw.model * float4(in.position, 1.0);
    return out;
}

fragment float4 flat_fragment(FlatOut in [[stage_in]], constant DrawUniforms &draw [[buffer(2)]])
{
    return draw.color;
}

// --- toolpaths: one instance per G-code segment (libvgcode's segment template), lit as libvgcode's Segments shaders
struct Segment {
    packed_float3 p0;
    packed_float3 p1;
    half          width;
    half          height;
    char4         caps;      // T86: the tips of the start's and the end's cap, along the line outwards and to the right of it, in half widths of 127
    uchar4        color;
    uint          layer;
};

// T82: the part of the segments a frame draws (PathUniforms in MetalRenderer.mm); indices into the whole G-code's segments
struct PathUniforms {
    uint first, last;           // [first, last): the layer and moves sliders
    uint grey_below;            // set_layer_colors: the layers below this one in dark grey
    uint kept;                  // but not this segment (the spiral vase's enabled vertex)
    uint width, height;         // the frame in pixels
    uint levels;                // the depth pyramid's
    uint source;                // path_visible_vertex: 0 a list of segments, 1 the range itself
    float4 clip;                // the section view: dot(clip, (p, 1)) < 0 is cut away; (0, 0, 0, 1) for no cut
};

// libvgcode's Segments shaders (2.5.1 Shaders.hpp), lit in both views; the realistic view (T59) adds the shadow map,
// the gloss and the exposure (GLCanvas3D::_render_gcode)
constant float VG_LIGHT_TOP_DIFFUSE = 0.6 * 0.8;
constant float VG_LIGHT_TOP_SPECULAR = 0.6 * 0.25;
constant float VG_LIGHT_TOP_SHININESS = 20.0;
constant float VG_LIGHT_FRONT_DIFFUSE = 0.6 * 0.2;
constant float VG_AMBIENT = 0.2;
constant float VG_EMISSION = 0.15;
constant float VG_GLOSS_SHININESS = 80.0;
constant float3 VG_LUMA = float3(0.2126, 0.7152, 0.0722);

struct PathOut {
    float4 position [[position]];
    float light;                 // the light the shadow map can block
    float3 world_pos;
    float3 eye_normal;           // shadow_normal
    uint index [[flat]];         // its segment, for the rest (T85: a frame with a million segments has to store all of this)
};
// a pixel of a segment: what PathOut brings and what its segment says
struct PathPixel {
    float3 color;                // color_base * (ambient + emission): what a shadow does not take away
    float3 color_direct;         // the light the shadow map can block
    float3 world_pos;
    float3 eye_normal;
    float3 start;                // the gloss: the extrusion's centre line, its half height and width
    float3 line;
    float2 half_hw;
};
// libvgcode's SegmentTemplate: 8 vertices, 0-3 at the start and 4-7 at the end (2 and 7 the caps), 8 triangles: the half of
// a diamond around the centre line that faces the camera, with the normals of its corners (Segments_Vertex_Shader)
constant ushort VG_INDICES[24] = { 0, 1, 2, 0, 2, 3, 0, 3, 4, 0, 4, 5, 0, 5, 6, 0, 6, 1, 5, 4, 7, 5, 7, 6 };
constant float2 VG_SIGNS[16] = {
    float2(1, 0), float2(0, 1), float2(0, 0), float2(0, -1), float2(0, -1), float2(1, 0), float2(0, 1), float2(0, 0),   // horizontal view (from right)
    float2(0, 1), float2(-1, 0), float2(0, 0), float2(1, 0), float2(1, 0), float2(0, 1), float2(-1, 0), float2(0, 0)    // vertical view (from top)
};

struct PathPoint { float3 pos, endpoint, up; };

// ours: a segment's points are its top (the G-code's z); libvgcode's the centre line, half a height down
static float3 path_down(Segment s, float3 line, float line_len)
{
    const float3 bx = line_len > 1e-6 ? line / line_len : float3(1, 0, 0);
    const float3 bup = abs(bx.z) > 0.99 ? float3(1, 0, 0) : float3(0, 0, 1);
    return cross(bx, normalize(cross(bup, bx))) * (0.5 * s.height);
}

// one of the template's 8 vertices in world space
static PathPoint path_point(Segment s, uint vertex_id, constant FrameUniforms &frame)
{
    const float3 UP = float3(0, 0, 1);
    const float3 line = float3(s.p1) - float3(s.p0);
    const float  line_len = length(line);
    const float3 line_dir = line_len < 1e-4 ? float3(1, 0, 0) : line / line_len;
    // vertical lines: width and height are the same, the width along x
    const float3 line_right_dir = abs(dot(line_dir, UP)) > 0.9 ? normalize(cross(float3(1, 0, 0), line_dir)) : normalize(cross(line_dir, UP));
    const float3 line_up_dir = normalize(cross(line_right_dir, line_dir));
    const float3 down = path_down(s, line, line_len);
    const float3 pos_a = float3(s.p0) - down, pos_b = float3(s.p1) - down;
    // FIX_TWISTING: the side the camera sees, from the nearer end
    const float3x3 rot = float3x3(frame.view[0].xyz, frame.view[1].xyz, frame.view[2].xyz);
    const float3 camera_position = -(transpose(rot) * frame.view[3].xyz);
    const float3 closer_pos = distance_squared(camera_position, pos_a) < distance_squared(camera_position, pos_b) ? pos_a : pos_b;
    const float3 camera_view_dir = normalize(closer_pos - camera_position);
    const float3 diagonal_dir_border = normalize(s.height * line_up_dir + s.width * line_right_dir);
    const bool is_vertical_view = abs(dot(camera_view_dir, line_up_dir)) / abs(dot(diagonal_dir_border, line_up_dir)) >
                                  abs(dot(camera_view_dir, line_right_dir)) / abs(dot(diagonal_dir_border, line_right_dir));
    const float2 signs = VG_SIGNS[vertex_id + (is_vertical_view ? 8 : 0)];
    const float3 endpoint_pos = vertex_id < 4 ? pos_a : pos_b;
    const float3 horizontal_dir = 0.5 * s.width * line_right_dir;
    const float3 vertical_dir = 0.5 * s.height * line_up_dir;
    float3 pos = endpoint_pos + signs.x * sign(dot(-camera_view_dir, line_right_dir)) * horizontal_dir
                              + signs.y * sign(dot(-camera_view_dir, line_up_dir)) * vertical_dir;
    // a joint's cap fills the outside of the turn, a path's end is pointed (POINTY_CAPS); update_paths has the angles
    if (vertex_id == 2 || vertex_id == 7) {
        const float2 tip = float2(vertex_id == 2 ? s.caps.xy : s.caps.zw) / 127.0;
        pos += (vertex_id == 2 ? -tip.x : tip.x) * line_dir * (0.5 * s.width) + tip.y * horizontal_dir;
    }
    return { pos, endpoint_pos, line_up_dir };
}

static PathOut path_shaded(Segment s, uint index, uint vertex_id, constant FrameUniforms &frame)
{
    const PathPoint p = path_point(s, vertex_id, frame);
    const float3 pos = p.pos, endpoint_pos = p.endpoint, line_up_dir = p.up;
    PathOut out;
    const float4 eye = frame.view * float4(pos, 1.0);
    out.position = frame.projection * eye;
    out.world_pos = pos;
    const float3 radial = pos - endpoint_pos;
    const float3 en = normalize((frame.view * float4(dot(radial, radial) > 1e-12 ? normalize(radial) : line_up_dir, 0.0)).xyz);
    out.eye_normal = en;
    // libvgcode: direct_lighting, or diffuse_lighting when the fragment shader adds the (untinted) gloss
    const float3 top = top_light_dir(frame);
    float light = VG_LIGHT_TOP_DIFFUSE * max(dot(en, top), 0.0) + VG_LIGHT_FRONT_DIFFUSE * max(dot(en, LIGHT_FRONT_DIR), 0.0);
    if (frame.tone.z <= 0.0)
        light += VG_LIGHT_TOP_SPECULAR * pow(max(dot(-normalize(eye.xyz), reflect(-top, en)), 0.0), VG_LIGHT_TOP_SHININESS);
    out.light = light;
    out.index = index;
    return out;
}
static PathPixel path_pixel(PathOut in, const device Segment *segments, constant PathUniforms &paths)
{
    const Segment s = segments[in.index];
    const float3 base = (s.layer < paths.grey_below && in.index != paths.kept ? float3(64.0) : float3(s.color.rgb)) / 255.0;
    const float3 line = float3(s.p1) - float3(s.p0);
    return { base * (VG_AMBIENT + VG_EMISSION), base * in.light, in.world_pos, in.eye_normal,
             float3(s.p0) - path_down(s, line, length(line)), line, 0.5 * float2(s.height, s.width) };
}

vertex PathOut path_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                           const device Segment *segments [[buffer(0)]],
                           constant FrameUniforms &frame [[buffer(1)]],
                           constant PathUniforms &paths [[buffer(3)]])
{
    const uint index = paths.first + iid;
    return path_shaded(segments[index], index, VG_INDICES[vid], frame);
}

// T82, large prints: only the segments that can be seen are drawn. A depth pass with last frame's visible segments and the
// range's top layers, a pyramid of the farthest depths, then a test of every segment against it (path_cull): a segment goes
// only when it is farther than everything drawn over all of its pixels, so the picture is the one of all the segments. The
// list keeps the segments' order (at equal depths the later one wins). One instance draws PATH_BATCH segments of the list,
// with an index buffer, so each of a segment's 8 vertices is computed once.
constant uint PATH_BATCH = 64;
constant uint PATH_BLOCK = 256;    // segments per threadgroup
constant uint PATH_CHUNK = 16;     // segments per box (MetalRenderer.mm)
struct PathArgs { uint index_count, instance_count, index_start; int base_vertex; uint base_instance; uint count; };

vertex PathOut path_visible_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   const device Segment *segments [[buffer(0)]],
                                   constant FrameUniforms &frame [[buffer(1)]],
                                   constant PathUniforms &paths [[buffer(3)]],
                                   const device uint *visible [[buffer(4)]],
                                   const device PathArgs &args [[buffer(5)]])
{
    const uint slot = iid * PATH_BATCH + vid / 8;
    const uint index = paths.source == 1 ? paths.first + slot : slot < args.count ? visible[slot] : paths.last;
    if (index < paths.first || index >= paths.last) {   // past the end of the last batch, or left out by a slider since: no area
        PathOut none = {};
        none.position = float4(0, 0, 0, 1);
        return none;
    }
    return path_shaded(segments[index], index, vid % 8, frame);
}

// the pyramid: a texel holds the farthest depth of its pixels; those outside the frame don't count (0)
kernel void path_pyramid_base(uint2 at [[thread_position_in_grid]], depth2d<float, access::read> depth [[texture(0)]],
                              texture2d<float, access::write> out [[texture(1)]])
{
    if (at.x >= out.get_width() || at.y >= out.get_height()) return;
    float far = 0.0;
    for (uint i = 0; i < 4; ++i) {
        const uint2 p = at * 2 + uint2(i & 1, i >> 1);
        if (p.x < depth.get_width() && p.y < depth.get_height()) far = max(far, depth.read(p));
    }
    out.write(float4(far), at);
}
kernel void path_pyramid_level(uint2 at [[thread_position_in_grid]], texture2d<float, access::read> in [[texture(0)]],
                               texture2d<float, access::write> out [[texture(1)]])
{
    if (at.x >= out.get_width() || at.y >= out.get_height()) return;
    const uint2 p = at * 2;
    out.write(float4(max(max(in.read(p).x, in.read(p + uint2(1, 0)).x), max(in.read(p + uint2(0, 1)).x, in.read(p + uint2(1, 1)).x))), at);
}

// whether a piece of a segment (its ends in eye space, r: the farthest its surface reaches from them) can reach a pixel
// can something in this area (normalized device coordinates) with this nearest depth be seen?
static bool path_area_visible(float2 lo, float2 hi, float near, constant PathUniforms &paths, texture2d<float, access::read> pyramid)
{
    // in pixels, y down; a hundredth of a pixel for the rasterizer's rounding
    const float2 size = float2(paths.width, paths.height);
    const float2 p0 = float2(lo.x * 0.5 + 0.5, 0.5 - hi.y * 0.5) * size - 0.01, p1 = float2(hi.x * 0.5 + 0.5, 0.5 - lo.y * 0.5) * size + 0.01;
    // the pixels whose centre it can cover
    const float2 first = max(ceil(p0 - 0.5), 0.0), last = min(floor(p1 - 0.5), size - 1.0);
    if (any(first > last)) return false;
    const uint2 x0 = uint2(first), x1 = uint2(last), extent = x1 - x0;
    const uint most = max(extent.x, extent.y);
    const uint level = most <= 2 ? 0 : 31 - clz(most - 1);   // two texels wide at most: a texel of level n is 2^(n+1) pixels
    if (level < paths.levels) {
        const uint2 t0 = x0 >> (level + 1), t1 = x1 >> (level + 1);
        float far = pyramid.read(t0, level).x;
        if (t1.x != t0.x) far = max(far, pyramid.read(uint2(t1.x, t0.y), level).x);
        if (t1.y != t0.y) {
            far = max(far, pyramid.read(uint2(t0.x, t1.y), level).x);
            if (t1.x != t0.x) far = max(far, pyramid.read(t1, level).x);
        }
        if (near > far + 2e-6) return false;
        if (level == 0) return true;
    }
    // T84: these texels reach far beyond a small area; the ones two levels below hug it, and the first open one is enough
    const uint fine = min(level > 2 ? level - 2 : 0, paths.levels - 1);
    const uint2 f0 = x0 >> (fine + 1), f1 = x1 >> (fine + 1);
    if (any(f1 - f0 > 9)) return true;
    for (uint y = f0.y; y <= f1.y; ++y)
        for (uint x = f0.x; x <= f1.x; ++x)
            if (near <= pyramid.read(uint2(x, y), fine).x + 2e-6) return true;
    return false;
}
static bool path_piece_visible(float3 a, float3 b, float r, constant FrameUniforms &frame, constant PathUniforms &paths,
                               texture2d<float, access::read> pyramid)
{
    const float4x4 P = frame.projection;
    float2 lo = float2(INFINITY), hi = float2(-INFINITY);
    float near = INFINITY;
    const float2 reach = float2(abs(P[0][0]) + abs(P[1][0]) + abs(P[2][0]), abs(P[0][1]) + abs(P[1][1]) + abs(P[2][1])) * r;
    for (uint i = 0; i < 2; ++i) {
        const float3 e = i == 0 ? a : b;
        const float4 c = P * float4(e, 1.0);
        const float w_lo = c.w - abs(P[2][3]) * r, w_hi = c.w + abs(P[2][3]) * r;
        if (w_lo <= 1e-3) return true;   // beside or behind the camera
        const float2 l = c.xy - reach, h = c.xy + reach;
        lo = min(lo, min(l / w_lo, l / w_hi));
        hi = max(hi, max(h / w_lo, h / w_hi));
        const float z = e.z + r;         // its point nearest to the camera
        near = min(near, (P[2][2] * z + P[3][2]) / (P[2][3] * z + P[3][3]));
    }
    return path_area_visible(lo, hi, near, paths, pyramid);
}

static bool path_can_be_seen(Segment s, constant FrameUniforms &frame, constant PathUniforms &paths, texture2d<float, access::read> pyramid)
{
    // path_point's centre line, half a height under the points, and its corners half a width or height away from it
    const float3 line = float3(s.p1) - float3(s.p0);
    const float  len = length(line);
    const float3 bx = len > 1e-6 ? line / len : float3(1, 0, 0);
    const float3 bz = cross(bx, normalize(cross(abs(bx.z) > 0.99 ? float3(1, 0, 0) : float3(0, 0, 1), bx)));
    const float3 start = float3(s.p0) - bz * (0.5 * s.height), end = float3(s.p1) - bz * (0.5 * s.height);
    const float  r = 0.505 * max(s.width, s.height) + 1e-4;
    if (max(dot(paths.clip, float4(start, 1.0)), dot(paths.clip, float4(end, 1.0))) + r < 0.0) return false;   // cut away
    const float3 a = (frame.view * float4(start, 1.0)).xyz;
    const float3 b = (frame.view * float4(end, 1.0)).xyz;
    // a long line in pieces of about 24 pixels: the box around a whole diagonal reaches far beyond it
    const float4 ca = frame.projection * float4(a, 1.0), cb = frame.projection * float4(b, 1.0);
    uint pieces = 1;
    if (ca.w > 1e-3 && cb.w > 1e-3) {
        const float2 across = abs(ca.xy / ca.w - cb.xy / cb.w) * 0.5 * float2(paths.width, paths.height);
        pieces = uint(clamp(ceil(max(across.x, across.y) / 24.0), 1.0, 64.0));
    }
    for (uint i = 0; i < pieces; ++i)
        if (path_piece_visible(mix(a, b, float(i) / pieces), mix(a, b, float(i + 1) / pieces), r, frame, paths, pyramid)) return true;
    return false;
}

// T84: a segment by the very corners it is drawn with (path_point's, here in one go): does it cover a pixel's centre where
// nothing lies in front of its nearest corner? (fuzzy skin: millions of such segments right behind the outer wall)
static bool path_corners_visible(Segment s, constant FrameUniforms &frame, constant PathUniforms &paths, texture2d<float, access::read> pyramid,
                                 depth2d<float, access::read> depth)
{
    const float3 line = float3(s.p1) - float3(s.p0);
    const float  len = length(line);
    const float3 dir = len < 1e-4 ? float3(1, 0, 0) : line / len;
    const float3 right = normalize(abs(dir.z) > 0.9 ? cross(float3(1, 0, 0), dir) : cross(dir, float3(0, 0, 1)));
    const float3 up = cross(right, dir);
    const float3 down = path_down(s, line, len);
    const float3 a = float3(s.p0) - down, b = float3(s.p1) - down;
    // the two sides the camera can see and the two caps: more than is drawn by the ridge that the camera's side leaves out
    const float4x4 M = frame.view_projection;
    const float4 ca = M * float4(a, 1.0), cb = M * float4(b, 1.0);
    const float4 cr = M * float4(right * (0.5 * s.width), 0.0), cu = M * float4(up * (0.5 * s.height), 0.0), cl = M * float4(dir * (0.5 * s.width), 0.0);
    if (min(ca.w, cb.w) - abs(cr.w) - abs(cu.w) - abs(cl.w) <= 1e-3) return true;
    // T86: how far each end's corners and the tip of its cap reach from it: (e + d) / (e.w + d.w) - p = (d - p d.w) / (e.w + d.w)
    const float4 tips = float4(s.caps) / 127.0;
    const float4 ta = tips.y * cr - tips.x * cl, tb = tips.w * cr + tips.z * cl;
    const float3 pa = ca.xyz / ca.w, pb = cb.xyz / cb.w;
    const float  wide = max(abs(cr.w), abs(cu.w));
    const float3 ra = max(abs(cr.xyz - pa * cr.w), abs(cu.xyz - pa * cu.w)) / (ca.w - wide);
    const float3 rb = max(abs(cr.xyz - pb * cr.w), abs(cu.xyz - pb * cu.w)) / (cb.w - wide);
    const float3 qa = pa + (ta.xyz - pa * ta.w) / (ca.w + ta.w), qb = pb + (tb.xyz - pb * tb.w) / (cb.w + tb.w);
    const float3 least = min(min(pa - ra, pb - rb), min(qa, qb));
    const float2 lo = least.xy, hi = max(max(pa.xy + ra.xy, pb.xy + rb.xy), max(qa.xy, qb.xy));
    const float  near = least.z;
    // the pixels whose centres are inside, y down, with room for the rasterizer's rounding
    const float2 size = float2(paths.width, paths.height);
    const float2 from = ceil((float2(lo.x, -hi.y) * 0.5 + 0.5) * size - 0.53), to = floor((float2(hi.x, -lo.y) * 0.5 + 0.5) * size - 0.47);
    const float2 first = max(from, 0.0), last = min(to, size - 1.0);
    if (any(last < first)) return false;
    if (any(last - first > 11.0)) return path_can_be_seen(s, frame, paths, pyramid);
    const uint2 x0 = uint2(first), x1 = uint2(last), extent = x1 - x0;
    const uint most = max(extent.x, extent.y);
    if (most > 1) {   // all of it behind at once?
        const uint level = min(31 - clz(max(most, 2u) - 1), paths.levels - 1);
        const uint2 t0 = x0 >> (level + 1), t1 = x1 >> (level + 1);
        if (near > max(max(pyramid.read(t0, level).x, pyramid.read(uint2(t1.x, t0.y), level).x),
                       max(pyramid.read(uint2(t0.x, t1.y), level).x, pyramid.read(t1, level).x)) + 2e-6) return false;
    }
    for (uint y = x0.y; y <= x1.y; ++y)
        for (uint x = x0.x; x <= x1.x; ++x)
            if (near <= depth.read(uint2(x, y)) + 2e-6) return true;
    return false;
}

// T84: the segments in runs of PATH_CHUNK, each with a box around everything it draws (update_paths); a run whose box is
// outside the picture, cut away or behind the pyramid needs no look at its segments
struct PathBox { packed_float3 lo, hi; };
static bool path_box_visible(PathBox box, constant FrameUniforms &frame, constant PathUniforms &paths, texture2d<float, access::read> pyramid)
{
    float2 lo = float2(INFINITY), hi = float2(-INFINITY);
    float near = INFINITY;
    bool cut = true;
    for (uint i = 0; i < 8; ++i) {
        const float3 corner = select(float3(box.lo), float3(box.hi), bool3(i & 1, i & 2, i & 4));
        if (dot(paths.clip, float4(corner, 1.0)) >= 0.0) cut = false;
        const float4 c = frame.projection * (frame.view * float4(corner, 1.0));
        if (c.w <= 1e-3) return true;
        const float3 p = c.xyz / c.w;
        lo = min(lo, p.xy);
        hi = max(hi, p.xy);
        near = min(near, p.z);
    }
    return !cut && path_area_visible(lo, hi, near, paths, pyramid);
}

// the runs that can be seen, compacted like the segments below
kernel void path_chunk_cull(uint block [[threadgroup_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
                            uint group [[simdgroup_index_in_threadgroup]], uint width [[threads_per_simdgroup]],
                            uint groups [[simdgroups_per_threadgroup]],
                            const device PathBox *boxes [[buffer(0)]], constant FrameUniforms &frame [[buffer(1)]],
                            constant PathUniforms &paths [[buffer(3)]], device uint *found [[buffer(4)]],
                            device uint *counts [[buffer(5)]], texture2d<float, access::read> pyramid [[texture(0)]],
                            threadgroup uint *sums [[threadgroup(0)]])
{
    const uint index = paths.first / PATH_CHUNK + block * PATH_BLOCK + group * width + lane;
    const uint seen = index * PATH_CHUNK < paths.last && path_box_visible(boxes[index], frame, paths, pyramid) ? 1 : 0;
    const uint before = simd_prefix_exclusive_sum(seen), all = simd_sum(seen);
    if (simd_is_first()) sums[group] = all;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint base = 0, total = 0;
    for (uint i = 0; i < groups; ++i) {
        if (i < group) base += sums[i];
        total += sums[i];
    }
    if (seen) found[block * PATH_BLOCK + base + before] = index;
    if (group == 0 && simd_is_first()) counts[block] = total;
}
// what is left to look at: the dispatches of path_cull and path_gather, of path_block_offsets, and their counts
struct PathWork { uint cull[3]; uint offsets[3]; uint chunks; };
kernel void path_chunk_work(const device PathArgs &args [[buffer(5)]], device PathWork &work [[buffer(6)]], device uint &blocks_left [[buffer(8)]],
                            device uint &fresh_count [[buffer(9)]])
{
    fresh_count = 0;
    const uint blocks = (args.count + PATH_BLOCK / PATH_CHUNK - 1) / (PATH_BLOCK / PATH_CHUNK);
    work = { { blocks, 1, 1 }, { (blocks + PATH_BLOCK - 1) / PATH_BLOCK, 1, 1 }, args.count };
    blocks_left = blocks;
}

// each block's visible segments, in order, at the block's place in `found`. T85: those that this frame has not drawn yet (not
// in the last frame's list, nor in the top layers) also go to `fresh`, block by block as they are done
struct PathFrame { uint top; ushort now, last; };   // what the frame has drawn: the segments from `top` on and those stamped `last`
kernel void path_cull(uint block [[threadgroup_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
                      uint group [[simdgroup_index_in_threadgroup]], uint width [[threads_per_simdgroup]],
                      uint groups [[simdgroups_per_threadgroup]],
                      const device Segment *segments [[buffer(0)]], constant FrameUniforms &frame [[buffer(1)]],
                      constant PathFrame &drawn [[buffer(2)]],
                      constant PathUniforms &paths [[buffer(3)]], device uint *found [[buffer(4)]],
                      device uint *counts [[buffer(5)]], const device uint *chunks [[buffer(6)]],
                      const device PathWork &work [[buffer(7)]], device ushort *stamps [[buffer(8)]],
                      device atomic_uint &fresh_count [[buffer(9)]], device uint *fresh [[buffer(10)]],
                      texture2d<float, access::read> pyramid [[texture(0)]],
                      depth2d<float, access::read> depth [[texture(1)]],
                      threadgroup uint2 *sums [[threadgroup(0)]], threadgroup uint &fresh_start [[threadgroup(1)]])
{
    const uint at = block * PATH_BLOCK + group * width + lane, chunk = at / PATH_CHUNK;
    const uint index = chunk < work.chunks ? chunks[chunk] * PATH_CHUNK + at % PATH_CHUNK : UINT_MAX;
    uint2 seen = 0;
    if (index >= paths.first && index < paths.last && path_corners_visible(segments[index], frame, paths, pyramid, depth)) {
        seen = uint2(1, index < drawn.top && stamps[index] != drawn.last ? 1 : 0);
        stamps[index] = drawn.now;
    }
    const uint2 before = simd_prefix_exclusive_sum(seen), all = simd_sum(seen);
    if (simd_is_first()) sums[group] = all;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint2 base = 0, total = 0;
    for (uint i = 0; i < groups; ++i) {
        if (i < group) base += sums[i];
        total += sums[i];
    }
    if (seen.x) found[block * PATH_BLOCK + base.x + before.x] = index;
    if (group == 0 && simd_is_first()) {
        counts[block] = total.x;
        fresh_start = total.y ? atomic_fetch_add_explicit(&fresh_count, total.y, memory_order_relaxed) : 0;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (seen.y) fresh[fresh_start + base.y + before.y] = index;
}
kernel void path_fresh_args(const device uint &count [[buffer(9)]], device PathArgs &args [[buffer(5)]])
{
    args = { PATH_BATCH * 24, (count + PATH_BATCH - 1) / PATH_BATCH, 0, 0, 0, count };
}

// where each block's segments start in the list: within its group of PATH_BLOCK blocks, then the groups (one thread)
kernel void path_block_offsets(uint group_of_blocks [[threadgroup_position_in_grid]], uint lane [[thread_index_in_simdgroup]],
                               uint group [[simdgroup_index_in_threadgroup]], uint width [[threads_per_simdgroup]],
                               uint groups [[simdgroups_per_threadgroup]],
                               constant uint &blocks [[buffer(0)]], const device uint *counts [[buffer(1)]],
                               device uint *offsets [[buffer(2)]], device uint *group_counts [[buffer(3)]],
                               threadgroup uint *sums [[threadgroup(0)]])
{
    const uint block = group_of_blocks * PATH_BLOCK + group * width + lane;
    const uint count = block < blocks ? counts[block] : 0;
    const uint before = simd_prefix_exclusive_sum(count), all = simd_sum(count);
    if (simd_is_first()) sums[group] = all;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint base = 0, total = 0;
    for (uint i = 0; i < groups; ++i) {
        if (i < group) base += sums[i];
        total += sums[i];
    }
    if (block < blocks) offsets[block] = base + before;
    if (group == 0 && simd_is_first()) group_counts[group_of_blocks] = total;
}
kernel void path_group_offsets(constant uint &blocks [[buffer(0)]], device uint *group_counts [[buffer(3)]], device PathArgs &args [[buffer(5)]])
{
    uint total = 0;
    for (uint i = 0; i * PATH_BLOCK < blocks; ++i) {
        const uint count = group_counts[i];
        group_counts[i] = total;
        total += count;
    }
    args = { PATH_BATCH * 24, (total + PATH_BATCH - 1) / PATH_BATCH, 0, 0, 0, total };
}
kernel void path_gather(uint at [[thread_position_in_grid]], constant uint &blocks [[buffer(0)]], const device uint *counts [[buffer(1)]],
                        const device uint *offsets [[buffer(2)]], const device uint *group_counts [[buffer(3)]],
                        const device uint *found [[buffer(4)]], device uint *visible [[buffer(6)]])
{
    const uint block = at / PATH_BLOCK, i = at % PATH_BLOCK;
    if (i < counts[block]) visible[group_counts[block / PATH_BLOCK] + offsets[block] + i] = found[at];
}

static float4 path_color(PathPixel in, bool cut_face, constant FrameUniforms &frame, depth2d<float> shadow_map)
{
    const float shade = shadow_shade(in.world_pos, in.eye_normal, frame, shadow_map);
    float3 c = in.color + in.color_direct * shade;
    c *= frame.tone.x;                                     // exposure
    c = mix(float3(dot(c, VG_LUMA)), c, frame.tone.y);    // saturation
    // the gloss: the normal of the rounded extrusion (an ellipse of its height and width around the centre line)
    float gloss = 0.0;
    if (frame.tone.z > 0.0) {
        float3 across = normalize(in.eye_normal);
        const float length_sq = dot(in.line, in.line);
        if (!cut_face && length_sq > 1e-8) {
            const float t = clamp(dot(in.world_pos - in.start, in.line) / length_sq, 0.0, 1.0);
            const float3 radial = in.world_pos - in.start - t * in.line;
            float3 n = float3(radial.xy / (in.half_hw.y * in.half_hw.y), radial.z / (in.half_hw.x * in.half_hw.x));
            n = dot(n, n) > 1e-12 ? normalize(n) : float3(0, 0, 1);
            across = (frame.view * float4(n - dot(n, in.line) / length_sq * in.line, 0.0)).xyz;
        }
        const float3 v = frame.projection[3][3] == 1.0 ? float3(0, 0, 1) : -normalize((frame.view * float4(in.world_pos, 1.0)).xyz);
        const float a2 = dot(across, across);
        gloss = a2 > 1e-8 ? frame.tone.z * a2 * pow(max(dot(v, reflect(-top_light_dir(frame), normalize(across))), 0.0), VG_GLOSS_SHININESS) * shade : 0.0;
    }
    return float4(clamp(c + gloss, 0.0, 1.0), 1.0);
}
fragment float4 path_fragment(PathOut in [[stage_in]], const device Segment *segments [[buffer(0)]],
                              constant FrameUniforms &frame [[buffer(1)]], constant PathUniforms &paths [[buffer(3)]],
                              depth2d<float> shadow_map [[texture(4)]])
{
    return path_color(path_pixel(in, segments, paths), false, frame, shadow_map);
}
// the section view (Segments_Fragment_Shader's clipping_plane and find_cut): a pixel of a piece that is cut away shows the
// cut through its extrusion, a rhombus of its width and height, where the line of sight meets the plane inside it
fragment float4 path_cut_fragment(PathOut point [[stage_in]], const device Segment *segments [[buffer(0)]],
                                  constant FrameUniforms &frame [[buffer(1)]], constant PathUniforms &paths [[buffer(3)]],
                                  depth2d<float> shadow_map [[texture(4)]])
{
    PathPixel in = path_pixel(point, segments, paths);
    const float side = dot(paths.clip, float4(in.world_pos, 1.0));
    if (side >= 0.0) return path_color(in, false, frame, shadow_map);
    const float3x3 rot = float3x3(frame.view[0].xyz, frame.view[1].xyz, frame.view[2].xyz);
    const float3 ray = frame.projection[3][3] == 1.0 ? -float3(rot[0].z, rot[1].z, rot[2].z)
                                                     : normalize(in.world_pos + transpose(rot) * frame.view[3].xyz);
    const float approach = dot(paths.clip.xyz, ray);
    if (approach <= 0.0) discard_fragment();
    const float3 cut = in.world_pos - side / approach * ray;
    const float length_sq = dot(in.line, in.line);
    const float along = length_sq < 1e-8 ? -1.0 : dot(cut - in.start, in.line) / length_sq;
    if (along < 0.0 || along > 1.0) discard_fragment();
    const float3 line_dir = normalize(in.line);
    const float3 right_dir = abs(line_dir.z) > 0.9 ? normalize(cross(float3(1, 0, 0), line_dir)) : normalize(cross(line_dir, float3(0, 0, 1)));
    const float3 offset = cut - in.start - along * in.line;
    if (abs(dot(offset, right_dir)) / in.half_hw.y + abs(dot(offset, cross(right_dir, line_dir))) / in.half_hw.x > 1.0) discard_fragment();
    const float3 n = rot * -paths.clip.xyz, top = top_light_dir(frame);
    float light = VG_LIGHT_TOP_DIFFUSE * max(dot(n, top), 0.0) + VG_LIGHT_FRONT_DIFFUSE * max(dot(n, LIGHT_FRONT_DIR), 0.0);
    if (frame.tone.z <= 0.0)
        light += VG_LIGHT_TOP_SPECULAR * pow(max(dot(-normalize((frame.view * float4(in.world_pos, 1.0)).xyz), reflect(-top, n)), 0.0), VG_LIGHT_TOP_SHININESS);
    in.world_pos = cut;
    in.eye_normal = n;
    in.color_direct = in.color / (VG_AMBIENT + VG_EMISSION) * light;
    return path_color(in, true, frame, shadow_map);
}

// libvgcode's Options shaders: a diamond of 16 sides for each seam, retraction, filament change... (MetalRenderer.mm, draw_options),
// a little towards the camera so that it shows on the extrusion it sits in; the section view hides a mark whole, by its centre
struct OptionMark {
    packed_float3 p;
    half          width;
    half          height;
    uchar4        color;
    uint          layer;
};
struct OptionOut {
    float4 position [[position]];
    float3 color;
};
constant float OPTION_SCALE = 0.75;    // scaling_factor on Apple systems
constant float OPTION_BIAS = 0.1;

vertex OptionOut option_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               const device OptionMark *marks [[buffer(0)]],
                               constant FrameUniforms &frame [[buffer(1)]],
                               constant PathUniforms &paths [[buffer(3)]])
{
    const uint index = paths.first + iid;
    const OptionMark m = marks[index];
    OptionOut out = {};
    const float3 center = float3(m.p) - float3(0.0, 0.0, 0.5 * m.height);
    if (dot(paths.clip, float4(center, 1.0)) < 0.0) {   // cut away: no area
        out.position = float4(0, 0, 0, 1);
        return out;
    }
    const float  turn = float(vid - 2) * (M_PI_F / 8.0);
    const float3 normal = vid < 2 ? float3(0.0, 0.0, vid == 0 ? 1.0 : -1.0) : float3(cos(turn), sin(turn), 0.0);
    const float3 pos = center + 0.5 * OPTION_SCALE * normal * float3(m.width, m.width, m.height);
    float4 eye = frame.view * float4(pos, 1.0);
    eye.z += OPTION_BIAS;
    out.position = frame.projection * eye;
    const float3 n = normalize((frame.view * float4(normal, 0.0)).xyz);
    const float light = 0.3 + 0.25 + 0.6 * 0.8 * max(dot(n, LIGHT_TOP_DIR), 0.0) + 0.6 * 0.3 * max(dot(n, LIGHT_FRONT_DIR), 0.0) +
                        0.6 * 0.125 * pow(max(dot(-normalize(eye.xyz), reflect(-LIGHT_TOP_DIR, n)), 0.0), 20.0);
    out.color = (m.layer < paths.grey_below && index != paths.kept ? float3(64.0) : float3(m.color.rgb)) / 255.0 * light;
    return out;
}
fragment float4 option_fragment(OptionOut in [[stage_in]]) { return float4(clamp(in.color, 0.0, 1.0), 1.0); }

// Segments_Shadow_Caster_Vertex_Shader: one light-facing ribbon per segment into the shadow map (shadow_fragment clips
// it); draw.view_model is the light's clip matrix, draw.color.xyz the direction to the light. Ours runs through the
// centre line path_vertex draws (half a height under the path's points).
constant ushort RIBBON_CORNERS[6] = {0, 1, 2, 0, 2, 3};
vertex ShadowOut path_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    const device Segment *segments [[buffer(0)]],
                                    constant DrawUniforms &draw [[buffer(2)]])
{
    Segment s = segments[iid];                             // the buffer's offset is the range's first segment
    const float3 p0 = float3(s.p0), p1 = float3(s.p1);
    const float3 line = p1 - p0;
    const float  line_len = length(line);
    const float3 line_dir = line_len < 1e-4 ? float3(1, 0, 0) : line / line_len;
    const float3 UP = float3(0, 0, 1);
    const float3 right = abs(dot(line_dir, UP)) > 0.9 ? normalize(cross(float3(1, 0, 0), line_dir)) : normalize(cross(line_dir, UP));
    const float3 upd = normalize(cross(right, line_dir));
    float3 side = cross(draw.color.xyz, line_dir);
    side = dot(side, side) < 1e-8 ? right : normalize(side);
    const float half_extent = 0.5 * (s.width * abs(dot(right, side)) + s.height * abs(dot(upd, side)));
    const ushort corner = RIBBON_CORNERS[vid];
    const float along = (corner < 2 ? -0.5 : 0.5) * s.width;
    const float sd = (corner == 0 || corner == 3) ? -1.0 : 1.0;
    // path_vertex's centre line: half a height down
    const float3 bx = line_len > 1e-6 ? line / line_len : float3(1, 0, 0);
    const float3 bup = abs(bx.z) > 0.99 ? float3(1, 0, 0) : float3(0, 0, 1);
    const float3 bz = cross(bx, normalize(cross(bup, bx)));
    const float3 pos = (corner < 2 ? p0 : p1) + along * line_dir + sd * half_extent * side - bz * (0.5 * s.height);
    ShadowOut out;
    out.position = draw.view_model * float4(pos, 1.0);
    out.world_pos = pos;
    return out;
}

// round 6: textured quads (the plate icons, the bed texture): straight-alpha RGBA, blended by the pipeline
struct TexVertex {
    float3 position [[attribute(0)]];
    float2 uv       [[attribute(1)]];
};
struct TexOut {
    float4 position [[position]];
    float2 uv;
};
vertex TexOut tex_vertex(TexVertex in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]])
{
    TexOut out;
    out.position = frame.view_projection * float4(in.position, 1.0);
    out.uv = in.uv;
    return out;
}
fragment float4 tex_fragment(TexOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]])
{
    float4 c = tex.sample(s, in.uv);
    if (c.a < 0.01) discard_fragment();
    return c;
}

// T63: resources/shaders/140/variable_layer_height.vs/.fs, the object's parts and the colour bar of Variable layer height
struct LayersUniforms {
    float z_to_texture_row, z_texture_row_to_normalized, z_cursor, z_cursor_band_width;
    float object_max_z;
    float pad[3];
};
struct LayersOut {
    float4 position [[position]];
    float2 intensity;
    float  object_z;
};
static float2 layers_intensity(float3 normal, float3 position)   // its INTENSITY_CORRECTION is 0.6
{
    float NdotL = max(dot(normal, LIGHT_TOP_DIR), 0.0);
    float2 i;
    i.x = 0.3 + NdotL * 0.8 * 0.6;
    i.y = 0.125 * 0.6 * pow(max(dot(-normalize(position), reflect(-LIGHT_TOP_DIR, normal)), 0.0), 20.0);
    i.x += max(dot(normal, LIGHT_FRONT_DIR), 0.0) * 0.3 * 0.6;
    return i;
}
vertex LayersOut layers_vertex(MeshVertex in [[stage_in]], constant FrameUniforms &frame [[buffer(1)]], constant DrawUniforms &draw [[buffer(2)]])
{
    LayersOut out;
    const float4 eye = draw.view_model * float4(in.position, 1.0);
    out.intensity = layers_intensity(normalize(draw.normal_matrix * in.normal), eye.xyz);
    out.object_z = (draw.model * float4(in.position, 1.0)).z;
    out.position = frame.projection * eye;
    return out;
}
vertex LayersOut layers_bar_vertex(TexVertex in [[stage_in]], constant LayersUniforms &u [[buffer(3)]])   // GL NDC as given
{
    LayersOut out;
    out.intensity = layers_intensity(float3(0.0, 0.0, 1.0), in.position);
    out.object_z = u.object_max_z * in.uv.y;
    out.position = float4(in.position.xy, 0.5, 1.0);
    return out;
}
fragment float4 layers_fragment(LayersOut in [[stage_in]], constant LayersUniforms &u [[buffer(3)]], texture2d<float> tex [[texture(0)]])
{
    constexpr sampler s(coord::normalized, address::clamp_to_edge, mag_filter::linear, min_filter::linear, mip_filter::nearest);
    const float object_z_row = u.z_to_texture_row * in.object_z;
    const float row = floor(object_z_row);   // the row of the texture, then the fraction along it
    const float col = object_z_row - row;
    const float z_blend = 0.25 * cos(min(M_PI_F, abs(M_PI_F * (in.object_z - u.z_cursor) * 1.8 / u.z_cursor_band_width))) + 0.25;
    const float cells = object_z_row * 190.0;   // resolution of the Z texture is 1024, 190 cells a row
    const float dx = dfdx(cells), dy = dfdy(cells);
    const float lod = clamp(0.5 * log2(max(dx * dx, dy * dy)), 0.0, 1.0);
    float4 color = float4(0.25, 0.25, 0.25, 1.0);
    if (row >= 0.0)
        color = mix(tex.sample(s, float2(col, u.z_texture_row_to_normalized * (row + 0.5)), level(0.0)),
                    tex.sample(s, float2(col, u.z_texture_row_to_normalized * (row * 2.0 + 1.0)), level(1.0)), lod);
    return float4(float3(in.intensity.y), 1.0) + in.intensity.x * mix(color, float4(1.0, 1.0, 0.0, 1.0), z_blend);
}

// round 6: ImGui's draw lists (the 3D navigator and the other overlays): imgui_impl_metal's shader
struct ImVertex {
    float2 position [[attribute(0)]];
    float2 uv       [[attribute(1)]];
    float4 color    [[attribute(2)]];
};
struct ImOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
};
vertex ImOut imgui_vertex(ImVertex in [[stage_in]], constant float4x4 &projection [[buffer(3)]])
{
    ImOut out;
    out.position = projection * float4(in.position, 0.0, 1.0);
    out.uv = in.uv;
    out.color = in.color;
    return out;
}
fragment float4 imgui_fragment(ImOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]])
{
    return in.color * tex.sample(s, in.uv);
}

// T64: Texture displacement's previews on the model, resources/shaders/140/texture_displacement_shaded.vs/.fs (the Fast
// view's relief), texture_displacement_uvcheck.vs/.fs (Checker, Distortion) and "flat" for the UV editor's selected
// islands. GL's dFdy runs up the screen and Metal's dfdy down it, so dfdy is negated. The textures have one level.
struct TexDispUniforms {
    float4x4 world, view_model;
    float3x3 view_normal;       // view_normal_matrix: the view's rotation alone
    float4 color, clip_plane;
    float4 place;             // tiling_scale, tex_aspect, rotation_rad, depth_mm
    float4 uv;                // uv_offset, height_tex_texel
    float4 anchor;            // tex_anchor, midlevel
    float4 eye;               // eye_model_pos, prefer_pure_de
    float4 patch_center;      // w: checker_freq
    float4 patch_axis;
    float4 island_lin, island_tr;
    int4    flags;             // use_vertex_uv, invert, volume_mirrored, projection_mode
    int4    palette;           // palette_count, has_color_tex, pure_only, the uvcheck's mode
    float4 palette_rgb[64];   // w: palette_a
    float4 palette_lab[64];   // w: palette_b
};
struct TexDispOut {
    float4 position [[position]];
    float3 model_pos;
    float3 world_pos;
    float2 weight;      // v_normal.xy: the paint's weight (or the distortion) and the active island
    float2 uv;
};
constant float TD_TOP_DIFFUSE = 0.8 * 0.6, TD_TOP_SPECULAR = 0.125 * 0.6, TD_FRONT_DIFFUSE = 0.3 * 0.6;   // INTENSITY_CORRECTION 0.6
constant int   TD_PARALLAX_STEPS = 24;

vertex TexDispOut texdisp_vertex(uint vid [[vertex_id]], device const float *v [[buffer(0)]],   // P3N3T2
                                 constant FrameUniforms &frame [[buffer(1)]], constant TexDispUniforms &u [[buffer(2)]])
{
    device const float *p = v + vid * 8;
    const float4 pos = float4(p[0], p[1], p[2], 1.0);
    TexDispOut out;
    out.position  = frame.projection * (u.view_model * pos);
    out.model_pos = pos.xyz;
    out.world_pos = (u.world * pos).xyz;
    out.weight    = float2(p[3], p[4]);
    out.uv        = float2(p[6], p[7]);
    return out;
}

static void td_cylinder_frame(constant TexDispUniforms &u, thread float3 &up, thread float3 &right, thread float3 &fwd)
{
    up = length(u.patch_axis.xyz) > 1e-8 ? normalize(u.patch_axis.xyz) : float3(0.0, 0.0, 1.0);
    const float3 arbitrary = abs(up.z) < 0.9 ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0);
    right = normalize(cross(up, arbitrary));
    fwd   = normalize(cross(up, right));
}
static float td_face_sign(float n) { return n >= 0.0 ? 1.0 : -1.0; }
static float2 td_projection_raw(constant TexDispUniforms &u, float3 p, float3 n)
{
    if (u.flags.w == 1) {
        float3 up, right, fwd;
        td_cylinder_frame(u, up, right, fwd);
        const float3 rel = p - u.patch_center.xyz;
        const float x = dot(rel, right), y = dot(rel, fwd);
        return float2(atan2(y, x) * sqrt(x * x + y * y), -dot(rel, up));
    }
    if (u.flags.w == 2) {
        const float3 rel = p - u.patch_center.xyz;
        const float radius = length(rel);
        if (radius < 1e-8) return float2(0.0);
        const float3 dir = rel / radius;
        return float2(atan2(dir.y, dir.x), -asin(clamp(dir.z, -1.0, 1.0))) * radius;
    }
    const float3 an = abs(n);
    if (an.x >= an.y && an.x >= an.z) return float2(td_face_sign(n.x) * p.y, -p.z);
    if (an.y >= an.x && an.y >= an.z) return float2(-td_face_sign(n.y) * p.x, -p.z);
    return float2(td_face_sign(n.z) * p.x, -p.y);
}
static void td_projection_axes(constant TexDispUniforms &u, float3 p, float3 n, thread float3 &t, thread float3 &b, thread float2 &units_per_mm)
{
    units_per_mm = float2(1.0);
    if (u.flags.w == 1) {
        float3 up, right, fwd;
        td_cylinder_frame(u, up, right, fwd);
        const float3 rel = p - u.patch_center.xyz;
        const float2 xy = float2(dot(rel, right), dot(rel, fwd));
        const float r = length(xy);
        t = r > 1e-6 ? (fwd * xy.x - right * xy.y) / r : right;
        b = -up;
        return;
    }
    if (u.flags.w == 2) {
        const float3 rel = p - u.patch_center.xyz;
        const float r = length(rel);
        const float3 dir = r > 1e-8 ? rel / r : float3(0.0, 0.0, 1.0);
        const float c = length(dir.xy);
        t = c > 1e-6 ? float3(-dir.y, dir.x, 0.0) / c : float3(1.0, 0.0, 0.0);
        b = -cross(dir, t);
        units_per_mm = float2(1.0 / max(c, 1e-3), 1.0);
        return;
    }
    const float3 an = abs(n);
    if (an.x >= an.y && an.x >= an.z) {
        t = float3(0.0, td_face_sign(n.x), 0.0);
        b = float3(0.0, 0.0, -1.0);
    } else if (an.y >= an.x && an.y >= an.z) {
        t = float3(-td_face_sign(n.y), 0.0, 0.0);
        b = float3(0.0, 0.0, -1.0);
    } else {
        t = float3(td_face_sign(n.z), 0.0, 0.0);
        b = float3(0.0, -1.0, 0.0);
    }
}
static float2 td_project_uv(constant TexDispUniforms &u, float3 p, float3 n)
{
    const float2 planar = td_projection_raw(u, p, n) * (u.place.x > 1e-6 ? 1.0 / u.place.x : 1.0);
    const float cs = cos(u.place.z), sn = sin(u.place.z);
    return float2(planar.x * cs - planar.y * sn, (planar.x * sn + planar.y * cs) * u.place.y) + u.uv.xy;
}
static float3 td_srgb_to_lab(float3 c)
{
    const float3 v = select(c / 12.92, pow((c + 0.055) / 1.055, 2.4), c > 0.04045);
    const float3 xyz = float3(dot(v, float3(0.4124, 0.3576, 0.1805)) / 0.95047, dot(v, float3(0.2126, 0.7152, 0.0722)),
                              dot(v, float3(0.0193, 0.1192, 0.9505)) / 1.08883);
    const float3 f = select(7.787 * xyz + 16.0 / 116.0, pow(xyz, 1.0 / 3.0), xyz > 0.008856);
    return float3(116.0 * f.y - 16.0, 500.0 * (f.x - f.y), 200.0 * (f.y - f.z));
}
static int td_nearest_palette_entry(constant TexDispUniforms &u, float3 rgb)
{
    const float3 lab = td_srgb_to_lab(rgb);
    int best = 0, best_pure = -1;
    float bd = 1.0e20, bd_pure = 1.0e20;
    for (int i = 0; i < min(u.palette.x, 64); ++i) {
        const bool pure = u.palette_rgb[i].w == u.palette_lab[i].w;
        if (u.palette.z != 0 && !pure) continue;
        const float3 d = lab - u.palette_lab[i].xyz;
        const float d2 = dot(d, d);
        if (pure && d2 < bd_pure) { bd_pure = d2; best_pure = i; }
        if (d2 < bd) { bd = d2; best = i; }
    }
    if (best_pure >= 0 && u.palette_rgb[best].w != u.palette_lab[best].w && sqrt(bd_pure) - sqrt(bd) < u.eye.w) best = best_pure;
    return best;
}

fragment float4 texdisp_shaded_fragment(TexDispOut in [[stage_in]], constant TexDispUniforms &u [[buffer(2)]],
                                        texture2d<float> height_tex [[texture(0)]], texture2d<float> color_tex [[texture(1)]],
                                        sampler hs [[sampler(0)]], sampler cs_ [[sampler(1)]])
{
    // before the discard: the derivatives need the whole quad
    const float3 sigmaS = dfdx(in.world_pos), sigmaT = -dfdy(in.world_pos);
    if (dot(float4(in.world_pos, 1.0), u.clip_plane) < 0.0) discard_fragment();
    float3 n = normalize(cross(sigmaS, sigmaT));
    if (u.flags.z != 0) n = -n;   // volume_mirrored, as upstream
    const float3 tex_pos = in.world_pos - u.anchor.xyz;
    const float sign = u.flags.y != 0 ? -1.0 : 1.0, weight = clamp(in.weight.x, 0.0, 1.0);
    const float depth_mm = u.place.w, midlevel = u.anchor.w, tiling = u.place.x;
    const float2 texel = u.uv.zw;
    float2 color_uv = float2(0.0);
    bool have_uv = false;
    if (u.flags.x != 0) {
        // the UV map's own coordinates; the island being dragged in the UV editor moves by its delta
        const float2 uv = in.weight.y > 0.5 ? float2(dot(u.island_lin.xy, in.uv), dot(u.island_lin.zw, in.uv)) + u.island_tr.xy : in.uv;
        color_uv = uv;
        have_uv = true;
        const float h = height_tex.sample(hs, uv, level(0)).r;
        const float k = sign * depth_mm * weight;
        const float3 R1 = cross(sigmaT, n), R2 = cross(n, sigmaS);
        const float det = dot(sigmaS, R1), dHdx = k * dfdx(h), dHdy = k * -dfdy(h);
        if (abs(det) > 1e-12) n = normalize(n - (dHdx * R1 + dHdy * R2) / det);
    } else if (in.weight.x > 0.0) {
        float3 t, b;
        float2 units_per_mm;
        td_projection_axes(u, tex_pos, n, t, b, units_per_mm);
        const float amp = sign * depth_mm * weight;
        const float3 view_dir = normalize(u.eye.xyz - tex_pos);
        const float v_dot_n = dot(view_dir, n);
        float2 uv = td_project_uv(u, tex_pos, n);
        const float h_end_a = amp * (0.0 - midlevel), h_end_b = amp * (1.0 - midlevel);
        const float h_hi = max(h_end_a, h_end_b), h_lo = min(h_end_a, h_end_b);
        const float sweep = length(view_dir - n * v_dot_n) * (h_hi - h_lo) / max(v_dot_n, 1e-4);
        if (v_dot_n > 0.05 && sweep > 0.5 * tiling * texel.x) {   // march the eye's ray down through the relief
            float s = h_hi / v_dot_n;
            const float ds = (h_hi - h_lo) / (v_dot_n * float(TD_PARALLAX_STEPS));
            float2 prev_uv = td_project_uv(u, tex_pos + view_dir * s, n);
            float prev_gap = h_hi - amp * (height_tex.sample(hs, prev_uv, level(0)).r - midlevel);
            for (int i = 0; i < TD_PARALLAX_STEPS; ++i) {
                s -= ds;
                const float2 cur_uv = td_project_uv(u, tex_pos + view_dir * s, n);
                const float gap = s * v_dot_n - amp * (height_tex.sample(hs, cur_uv, level(0)).r - midlevel);
                if (gap <= 0.0) {
                    uv = mix(prev_uv, cur_uv, clamp(prev_gap / max(prev_gap - gap, 1e-6), 0.0, 1.0));
                    break;
                }
                prev_uv = cur_uv;
                prev_gap = gap;
            }
        }
        color_uv = uv;
        have_uv = true;
        const float hL = height_tex.sample(hs, uv - float2(texel.x, 0.0), level(0)).r, hR = height_tex.sample(hs, uv + float2(texel.x, 0.0), level(0)).r;
        const float hD = height_tex.sample(hs, uv - float2(0.0, texel.y), level(0)).r, hU = height_tex.sample(hs, uv + float2(0.0, texel.y), level(0)).r;
        const float2 dh_duv = float2((hR - hL) / (2.0 * texel.x), (hU - hD) / (2.0 * texel.y));
        const float amplitude = amp * (tiling > 1e-6 ? 1.0 / tiling : 1.0);
        const float cs = cos(u.place.z), sn = sin(u.place.z);
        const float2 g = float2(dh_duv.x, dh_duv.y * u.place.y);
        const float2 slope = amplitude * float2(g.x * cs + g.y * sn, -g.x * sn + g.y * cs) * units_per_mm;
        float3 gradient = slope.x * t + slope.y * b;
        gradient -= n * dot(n, gradient);
        n = normalize(n - gradient);
    }
    const float3 eye_normal = normalize(u.view_normal * n);
    float diffuse = INTENSITY_AMBIENT + max(dot(eye_normal, LIGHT_TOP_DIR), 0.0) * TD_TOP_DIFFUSE;
    const float3 position = (u.view_model * float4(in.model_pos, 1.0)).xyz;
    const float specular = TD_TOP_SPECULAR * pow(max(dot(-normalize(position), reflect(-LIGHT_TOP_DIR, eye_normal)), 0.0), LIGHT_TOP_SHININESS);
    diffuse += max(dot(eye_normal, LIGHT_FRONT_DIR), 0.0) * TD_FRONT_DIFFUSE;
    float3 albedo = u.color.rgb;
    if (u.palette.x > 0 && u.palette.y != 0 && have_uv && in.weight.x > 0.0)
        albedo = u.palette_rgb[td_nearest_palette_entry(u, color_tex.sample(cs_, color_uv, level(0)).rgb)].rgb;
    return float4(float3(specular) + albedo * diffuse, u.color.a);
}

fragment float4 texdisp_uvcheck_fragment(TexDispOut in [[stage_in]], constant TexDispUniforms &u [[buffer(2)]])
{
    float3 n = normalize(cross(dfdx(in.world_pos), -dfdy(in.world_pos)));
    if (dot(float4(in.world_pos, 1.0), u.clip_plane) < 0.0) discard_fragment();
    if (u.flags.z != 0) n = -n;
    float3 base;
    if (u.palette.w == 1) {   // Distortion: heatmap()
        const float t = clamp(in.weight.x, 0.0, 1.0);
        base = clamp(float3(1.5 - abs(4.0 * t - 3.0), 1.5 - abs(4.0 * t - 2.0), 1.5 - abs(4.0 * t - 1.0)), 0.0, 1.0);
    } else {
        const float2 uv = u.flags.x != 0 ? in.uv : td_project_uv(u, in.world_pos - u.anchor.xyz, n);
        const float2 c = floor(uv * u.patch_center.w);
        const float check = (c.x + c.y) - 2.0 * floor((c.x + c.y) / 2.0);
        base = check < 0.5 ? float3(0.22, 0.23, 0.26) : float3(0.82, 0.83, 0.86);
    }
    const float3 eye_normal = normalize(u.view_normal * n);
    return float4(base * (INTENSITY_AMBIENT + max(dot(eye_normal, LIGHT_TOP_DIR), 0.0) * TD_TOP_DIFFUSE
                                            + max(dot(eye_normal, LIGHT_FRONT_DIR), 0.0) * TD_FRONT_DIFFUSE), 1.0);
}

fragment float4 texdisp_flat_fragment(TexDispOut in [[stage_in]], constant TexDispUniforms &u [[buffer(2)]])
{
    return u.color;
}
