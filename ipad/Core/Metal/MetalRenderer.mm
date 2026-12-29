// OrcaCore's Metal renderer (see MetalRenderer.hpp). Replaces the GLES drawing of the Android core's Viewport.cpp /
// Preview.cpp: the scene (bed, plates, volumes, selection) and camera come from the Viewport unchanged; the shaders
// are Core/Shaders/OrcaCore.metal. Per-frame uniforms are triple-buffered; meshes and toolpaths live in shared
// (unified) memory.
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <UIKit/UIKit.h>
#include <tbb/parallel_for.h>
#include <simd/simd.h>

#include <cfloat>
#include <chrono>
#include <map>
#include <cmath>
#include <mutex>
#include <unordered_map>

#include "MetalRenderer.hpp"
#include "MetalUniforms.h"
#include "Core.hpp"
#include "Plater.hpp"
#include "Preview.hpp"
#include "CadView.hpp"
#include "Viewport.hpp"
#include "Gizmos.hpp"
#include "ImGuiOverlay.hpp"
#include "CenterOfMass.hpp"
#include "Painter.hpp"
#include "Validation.hpp"
#include "Realistic.hpp"
#include "Simplify.hpp"
#include "LayersEditing.hpp"
#include "BrimEars.hpp"
#include "MeasureGizmo.hpp"
#include "PlateSwitcher.hpp"
#include "Benchmark.hpp"
#include "Thumbnails.hpp"
#include <unordered_set>
#include "imgui.h"
#include "android/log.h"
#include "libvgcode/include/Viewer.hpp"
#include "libvgcode/include/PathVertex.hpp"
#include "libslic3r/TriangleMesh.hpp"
#include "libslic3r/ClipperUtils.hpp"
#include "libslic3r/PrintConfig.hpp"
#include "libslic3r/Tesselate.hpp"
#include "libslic3r/Utils.hpp"

using namespace Slic3r;

namespace orca {

void render_mesh_boolean(const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj, GizmoDrawList *out);   // MeshBooleanGizmo.cpp

// Navigator.cpp / Viewport.cpp: the ImGui overlays' content (GLES Viewport::draw runs the same frame)
bool navigator_content(Camera &cam, bool dark, float scale, bool &ortho_request, bool &persp_request);
void render_assemble_overlay(const Camera &cam, bool dark);
void assemble_note_frame(bool more);

namespace {
constexpr int kFramesInFlight = 3;

struct OutlineUniforms {   // mesh_outline_fragment's (OrcaCore.metal)
    simd_float2 screen_size;
    float       z_near, z_far;
};
struct Segment {
    float   p0[3], p1[3];
    __fp16  width, height;
    int8_t  caps[4];
    uint8_t color[4];
    uint32_t layer;
};
static_assert(sizeof(Segment) == 40, "Segment layout must match OrcaCore.metal");
struct PathUniforms {      // OrcaCore.metal's
    uint32_t first, last, grey_below, kept, width, height, levels, source;
    simd_float4 clip;
};
struct OptionMark { float p[3]; __fp16 width, height; uint8_t color[4]; uint32_t layer; };   // OrcaCore.metal's
static_assert(sizeof(OptionMark) == 24, "OptionMark layout must match OrcaCore.metal");
static_assert(sizeof(PathUniforms) == 48, "PathUniforms layout must match OrcaCore.metal");
constexpr NSUInteger PATH_BATCH = 64, PATH_BLOCK = 256, PATH_CHUNK = 16, PATH_LEVELS = 8;
constexpr size_t     PATH_CULL_MIN = 20000;    // fewer segments are drawn as they are
// tests: every segment is drawn, as before T82 (the picture and the times to compare with)
std::atomic<bool> g_all_paths{false};
Commands reg({{"debug.all_paths", [](const json &a) -> json { g_all_paths = a.value("on", false); return json::object(); }}});

simd_float4x4 to_simd(const Eigen::Matrix4f &m)
{
    simd_float4x4 r;
    std::memcpy(&r, m.data(), sizeof r);   // both column-major
    return r;
}

// OpenGL clip z (-1..1) to Metal's (0..1)
Eigen::Matrix4f gl_to_metal_depth()
{
    Eigen::Matrix4f m = Eigen::Matrix4f::Identity();
    m(2, 2) = 0.5f;
    m(2, 3) = 0.5f;
    return m;
}

// GLVolume::brighten_color: HSL lightness + 0.25 (the selection highlight)
simd_float4 brighten(simd_float4 c, float amount = 0.25f)
{
    float r = c.x, g = c.y, b = c.z;
    float mx = std::max({r, g, b}), mn = std::min({r, g, b});
    float h = 0, s = 0, l = (mx + mn) / 2;
    if (mx != mn) {
        float dd = mx - mn;
        s = l > 0.5f ? dd / (2 - mx - mn) : dd / (mx + mn);
        if (mx == r) h = (g - b) / dd + (g < b ? 6 : 0);
        else if (mx == g) h = (b - r) / dd + 2;
        else h = (r - g) / dd + 4;
        h /= 6;
    }
    l = std::min(1.f, l + amount);
    auto hue = [](float p, float q, float t) {
        if (t < 0) t += 1;
        if (t > 1) t -= 1;
        if (t < 1.f / 6) return p + (q - p) * 6 * t;
        if (t < 1.f / 2) return q;
        if (t < 2.f / 3) return p + (q - p) * (2.f / 3 - t) * 6;
        return p;
    };
    if (s == 0) return simd_make_float4(l, l, l, c.w);
    float q = l < 0.5f ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
    return simd_make_float4(hue(p, q, h + 1.f / 3), hue(p, q, h), hue(p, q, h - 1.f / 3), c.w);
}

// GLVolume::set_render_color as the core's render_color (Viewport.cpp)
simd_float4 volume_color(const RenderVolume &r, bool hovered)
{
    if (!r.visible) return simd_make_float4(0.f, 0.f, 0.f, 0.3f);   // GLVolume::set_render_color: MODEL_HIDDEN_COL
    const float FULL_BLACK_THRESHOLD = 0.18f;
    simd_float4 c = simd_make_float4(r.color[0], r.color[1], r.color[2], r.color[3]);
    if (c.w < 0.1f) c = simd_make_float4(1, 1, 1, 0.3f);
    else if (c.x < FULL_BLACK_THRESHOLD && c.y < FULL_BLACK_THRESHOLD && c.z < FULL_BLACK_THRESHOLD)
        c = simd_make_float4(FULL_BLACK_THRESHOLD, FULL_BLACK_THRESHOLD, FULL_BLACK_THRESHOLD, c.w);
    if (!r.printable) c = simd_make_float4(0, 0, 0, 0.5f);   // UNPRINTABLE_COLOR
    if (r.selected) c = brighten(c);
    else if (hovered) c = brighten(c, 0.12f);
    return c;
}
} // namespace

struct MetalRenderer::Impl
{
    std::string                 resources;
    id<MTLDevice>               device = nil;
    id<MTLCommandQueue>         queue = nil;
    CAMetalLayer               *layer = nil;
    id<MTLLibrary>              library = nil;
    id<MTLRenderPipelineState>  mesh_pso = nil, flat_pso = nil, path_pso = nil, tex_pso = nil, imgui_pso = nil;
    id<MTLRenderPipelineState>  wire_pso = nil, edge_pso = nil, xray_pso = nil;   // round 6 Part C: Show wireframe, X-ray
    id<MTLRenderPipelineState>  outline_pso = nil, depth_only_pso = nil;          // and Show outline (render_with_outline)
    id<MTLRenderPipelineState>  gizmo_wire_pso = nil;                             // T12: Simplify's wireframe (edges in one colour)
    id<MTLRenderPipelineState>  layers_pso = nil, layers_bar_pso = nil;           // T63: Variable layer height (variable_layer_height.vs/.fs)
    id<MTLTexture>              layers_tex = nil;                                 // its colours along Z
    unsigned                    layers_held = 0;                                  // the generation in layers_tex
    id<MTLRenderPipelineState>  phong_pso = nil;                                  // the realistic view's Phong (IP.3)
    // IP.3(b) the realistic view's shadows: the casters' depth from the light, gouraud with the shadow (Phong off), the
    // plate as a receiver (printbed_shadow); the map, or a placeholder while there is none, on fragment texture 4
    id<MTLRenderPipelineState>  shadow_pso = nil, mesh_shadow_pso = nil, plate_shadow_pso = nil;
    id<MTLTexture>              shadow_map = nil, shadow_dummy = nil;
    id<MTLDepthStencilState>    depth_less = nil;                                 // the shadow pass' GL_LESS
    std::vector<float>          plate_mask;                                       // Viewport::m_plate_mask
    void shadow_pass(id<MTLCommandBuffer> cmd, const Eigen::Matrix4f &view, bool preview, FrameUniforms *fu);
    // IP.3(c) SSAO (_render_ssao_pass): the scene drawn into ssao_color, then composited into the target from its depth
    id<MTLRenderPipelineState>  ssao_pso = nil;
    id<MTLRenderPipelineState>  fxaa_pso = nil;    // T29: Preferences > Graphics "FXAA"
    id<MTLTexture>              fxaa_src = nil;    // the frame FXAA reads (the drawable's size)
    id<MTLTexture>              ssao_color = nil;
    // IP.4 the focus mode plate switcher's thumbnails (the Preview plate toolbar's images): each plate's iso image, drawn
    // again when its printable parts change; ImGui draws them by these textures (draw_imgui's imgui_textures)
    struct SwitcherThumb { size_t hash = 0; id<MTLTexture> tex = nil; bool empty = true; std::string name; };
    std::vector<SwitcherThumb>  switcher;
    unsigned                    switcher_rev = ~0u;
    std::unordered_set<void *>  imgui_textures;
    void update_switcher();
    id<MTLTexture>              outline_depth = nil;                              // the selected volumes' depth alone
    bool                last_more = false;   // the last frame wanted another (drawFrame's YES)
    id<MTLBuffer>       sink_buffer = nil;   // Viewport::sinking_contours for sink_rev
    unsigned            sink_rev = ~0u;
    std::map<const std::vector<float> *, id<MTLBuffer>> marker_buffers;           // the centre of mass sphere octants
    id<MTLTexture>              imgui_font = nil;
    std::vector<Viewport::ObjectLabel> labels;   // Show Labels: the last list read under the core lock
    unsigned                    imgui_font_gen = ~0u;
    void draw_imgui(id<MTLRenderCommandEncoder> enc, ImDrawData *dd, int w, int h);
    id<MTLSamplerState>         sampler = nil;
    // round 6: PartPlate's icons and the bed's texture and model (GLES Viewport::draw_bed), the Bed_2D grid
    std::unordered_map<std::string, id<MTLTexture>> icons;   // by file name; nil when the file can't load
    std::vector<std::string> plate_names;                     // the plates' name labels
    std::unordered_map<std::string, std::pair<id<MTLTexture>, float>> name_textures;   // label text -> texture, aspect
    std::pair<id<MTLTexture>, float> name_texture(const std::string &text);
    id<MTLTexture>      bed_texture = nil;
    unsigned            bed_texture_rev = ~0u;
    std::shared_ptr<const TriangleMesh> bed_model;
    bool                bed_model_bbl = false;
    std::vector<bool>   plate_locked, plate_settings;
    id<MTLBuffer>       bed_grid_bold = nil, bed_grid_other = nil, bed_grid_bold_other = nil;   // the current plate's, the others'
    NSUInteger          bed_grid_bold_count = 0, bed_grid_other_count = 0, bed_grid_bold_other_count = 0;
    std::vector<float>  axes_tris;
    float               axes_len = 0;
    Slic3r::Vec3d       gravity_up{0, 0, 1};   // build_plate_tilt_up_direction, read in update_bed
    std::vector<float>  gravity_tris;
    float               gravity_len = 0;
    id<MTLTexture> make_texture(const std::vector<unsigned char> &rgba, int w, int h);
    id<MTLTexture> icon(const std::string &name);
    id<MTLDepthStencilState>    depth_write = nil, depth_read = nil, depth_off = nil;
    id<MTLTexture>              depth = nil;
    id<MTLBuffer>               frame_ring[kFramesInFlight] = {nil, nil, nil};
    int                         frame_index = 0;
    dispatch_semaphore_t        inflight = dispatch_semaphore_create(kFramesInFlight);
    int                         width = 1, height = 1;
    int                         view_w = 0, view_h = 0;   // the view in pixels: camera aspect and picking
    bool                        live_resize = false;      // keep the drawable's size until the live resize ends
    int                         hover_obj = -1, hover_inst = -1;

    // meshes by TriangleMesh (kept while the model holds them)
    struct MeshEntry { std::weak_ptr<const TriangleMesh> mesh; id<MTLBuffer> buffer; NSUInteger count; };
    std::unordered_map<const TriangleMesh *, MeshEntry> meshes;
    // T64: Texture displacement's shaders, their vertices and textures (by the Painter's data), a sampler per GL wrap mode
    id<MTLRenderPipelineState>  td_shaded_pso = nil, td_uvcheck_pso = nil, td_flat_pso = nil;
    template<class T, class R> struct Held { std::weak_ptr<const std::vector<T>> of; R res = nil; };
    std::unordered_map<const void *, Held<float, id<MTLBuffer>>>          td_buffers;
    std::unordered_map<const void *, Held<unsigned char, id<MTLTexture>>> td_textures;
    std::map<int, id<MTLSamplerState>> td_samplers;
    id<MTLTexture>              td_black = nil;   // a unit without a texture reads black, as GL's texture 0
    void draw_texdisp(id<MTLRenderCommandEncoder> enc, const GizmoDrawList::Item &it, const Eigen::Matrix4f &view);

    // bed: last read from the Plater (the engine may hold the lock during a frame)
    Pointfs             bed_shape;
    std::vector<Vec3d>  plate_origins;
    int                 current_plate = 0;
    GizmoDrawList       cad_list;   // T72: the Design view's last drawn bed, sketch lines and handles
    id<MTLBuffer>       bed_fill = nil, bed_grid = nil, bed_outline = nil, bed_outline_current = nil, bed_fill_other = nil;
    NSUInteger          bed_fill_count = 0, bed_grid_count = 0, bed_outline_count = 0, bed_outline_current_count = 0, bed_fill_other_count = 0;
    // round 4: the bed exclusions (PartPlate::render_exclude_area, render_exclusion_volume_previews' floor and ribbon)
    std::vector<Slic3r::BedExcludeRegion> exclude_regions;
    id<MTLBuffer>       excl_cur = nil, excl_other = nil, vol_floor_cur = nil, vol_floor_other = nil, vol_ribbon = nil, vol_ribbon_other = nil;
    NSUInteger          excl_cur_count = 0, excl_other_count = 0, vol_floor_cur_count = 0, vol_floor_other_count = 0, vol_ribbon_count = 0,
                        vol_ribbon_other_count = 0;
    // round 6 Part C: the collision volumes' prisms and the object parts inside a region (Viewport::collision_previews)
    id<MTLBuffer>       vol_prisms = nil, vol_hits = nil;
    NSUInteger          vol_prisms_count = 0, vol_hits_count = 0;
    std::string         collision_key;
    std::string         bed_key;

    // toolpaths: the whole G-code's segments of the visible roles; the sliders only move the range that is drawn
    id<MTLBuffer>       segments = nil;
    std::vector<uint32_t> segment_vertices;          // each segment's vertex in the viewer
    size_t              segments_key = 0;
    size_t              segment_first = 0;           // the range: segment_count segments from here
    uint32_t            path_grey_below = 0, path_kept = UINT32_MAX;
    int                 seg_plate = -1;
    simd_float4x4       last_view_projection = matrix_identity_float4x4;
    size_t              segment_count = 0;
    bool                drew_preview = false;        // the last frame was the Preview's
    size_t              path_signature = 0;
    // libvgcode's options: the marks of seams, retractions, filament changes, pauses... drawn after the segments
    id<MTLRenderPipelineState> option_pso = nil;
    id<MTLBuffer>       options = nil, option_indices = nil;
    std::vector<uint32_t> option_vertices;
    size_t              option_first = 0, option_count = 0;   // the range, as the segments'
    uint32_t            option_kept = UINT32_MAX;
    void draw_options(id<MTLRenderCommandEncoder> enc, PathUniforms pu);
    // T59, GCodeViewer::m_paths_bounding_box (the extrusions of the whole G-code) with its top at the highest enabled
    // layer (_render_shadows' toolpath casters); undefined when there is nothing to cast
    Slic3r::BoundingBoxf3 paths_box;
    id<MTLRenderPipelineState> path_shadow_pso = nil;   // the toolpaths into the shadow map (Segments_Shadow_Caster_*)
    // T82: large prints, only what can be seen is drawn (OrcaCore.metal, path_visible_vertex)
    id<MTLRenderPipelineState> path_cut_pso = nil, path_visible_pso = nil, path_visible_cut_pso = nil;
    id<MTLComputePipelineState> path_base_cs = nil, path_level_cs = nil, path_cull_cs = nil, path_blocks_cs = nil, path_groups_cs = nil, path_gather_cs = nil,
                                path_chunk_cs = nil, path_work_cs = nil, path_fresh_cs = nil;
    id<MTLBuffer>       path_indices = nil, path_visible[2] = {nil, nil}, path_args[2] = {nil, nil};
    id<MTLBuffer>       path_found = nil, path_counts = nil, path_offsets = nil, path_group_counts = nil;
    id<MTLBuffer>       path_boxes = nil, path_chunks = nil, path_chunk_args = nil, path_work = nil, path_blocks_left = nil;   // T84: PathBox, PathWork
    id<MTLBuffer>       path_stamps = nil, path_fresh = nil, path_fresh_count = nil, path_fresh_args = nil;   // T85: PathFrame
    uint16_t            path_stamp = 0;              // the last list's segments have it in path_stamps
    int                 path_list = 0;               // the last list made
    struct { simd_float4x4 view; PathUniforms paths; } path_look{};   // what the last list was made for
    bool                path_unsettled = false;      // it was made for something else than the list before
    bool                path_listed = false;         // the last frame made one for these segments
    id<MTLTexture>      path_pyramid = nil;
    NSArray<id<MTLTexture>> *path_levels = nil;      // its levels, to write to
    PathUniforms path_uniforms(Viewport &vp, int w, int h);
    id<MTLBuffer> chunk_boxes(const std::vector<Segment> &all);
    bool can_cull_paths(PathUniforms &pu);
    uint32_t draw_known_paths(id<MTLRenderCommandEncoder> enc, PathUniforms pu);
    void cull_paths(id<MTLCommandBuffer> cmd, id<MTLBuffer> frame, PathUniforms pu, uint32_t top);

    std::atomic<double> cpu_ms{0}, gpu_ms{0}, wait_ms{0};   // the CPU's work, without its wait for a free frame
    id<MTLTexture> offscreen_color;     // offscreen frames (tests, thumbnails): reused while the size is unchanged
    id<MTLBuffer>  offscreen_readback;

    bool setup(id<MTLDevice> dev);
    void update_bed();
    void update_paths();
    id<MTLBuffer> mesh_buffer(const std::shared_ptr<const TriangleMesh> &mesh, NSUInteger &count);
    bool encode(id<MTLCommandBuffer> cmd, MTLRenderPassDescriptor *pass, int w, int h);
    // the benchmark report's GPU lines
    std::string gpu_name() const { return device ? std::string(device.name.UTF8String ?: "") : std::string(); }
    std::string gpu_family() const
    {
        int family = 0;   // MTLGPUFamilyApple1 is 1001
        for (int f = 1; f <= 20; ++f)
            if ([device supportsFamily:MTLGPUFamily(1000 + f)]) family = f;
        return family ? "Apple GPU family " + std::to_string(family) : "Apple GPU";
    }
    id<MTLRenderCommandEncoder> draw_gizmos(id<MTLCommandBuffer> cmd, MTLRenderPassDescriptor *pass, id<MTLRenderCommandEncoder> enc,
                                            id<MTLBuffer> fb, const GizmoDrawList &list, const Camera &cam, const Eigen::Matrix4f &view,
                                            const Eigen::Matrix4f &proj, int w, int h);
};

bool MetalRenderer::Impl::setup(id<MTLDevice> dev)
{
    if (device == dev && mesh_pso) return true;
    device = dev;
    queue = [device newCommandQueue];
    NSError *err = nil;
    NSString *dir = [NSString stringWithUTF8String:resources.c_str()];
#if TARGET_OS_SIMULATOR
    NSString *path = [dir stringByAppendingPathComponent:@"OrcaCore-simulator.metallib"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) path = [dir stringByAppendingPathComponent:@"OrcaCore.metallib"];
#else
    NSString *path = [dir stringByAppendingPathComponent:@"OrcaCore.metallib"];
#endif
    if ([[NSFileManager defaultManager] fileExistsAtPath:path])
        library = [device newLibraryWithURL:[NSURL fileURLWithPath:path] error:&err];
    if (!library) {   // no metallib (built without Xcode's Metal Toolchain): compile the shipped source at runtime
        NSString *src = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"OrcaCore.metal"] encoding:NSUTF8StringEncoding error:nil];
        if (src) library = [device newLibraryWithSource:src options:[MTLCompileOptions new] error:&err];
    }
    if (!library) {
        __android_log_print(ANDROID_LOG_ERROR, "metal", "OrcaCore.metallib: %s", err.localizedDescription.UTF8String ?: "?");
        throw Slic3r::RuntimeError("OrcaCore.metallib could not be loaded from " + std::string(path.UTF8String));
    }
    auto pipeline = [&](NSString *vs, NSString *fs, MTLVertexDescriptor *vd, bool blend) {
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:vs];
        d.fragmentFunction = [library newFunctionWithName:fs];
        d.vertexDescriptor = vd;
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        if (blend) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        }
        d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        NSError *e = nil;
        id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:d error:&e];
        if (!pso) throw Slic3r::RuntimeError(std::string("Metal pipeline: ") + (e.localizedDescription.UTF8String ?: "?"));
        return pso;
    };
    MTLVertexDescriptor *mesh_vd = [MTLVertexDescriptor new];
    mesh_vd.attributes[0].format = MTLVertexFormatFloat3; mesh_vd.attributes[0].offset = 0; mesh_vd.attributes[0].bufferIndex = 0;
    mesh_vd.attributes[1].format = MTLVertexFormatFloat3; mesh_vd.attributes[1].offset = 12; mesh_vd.attributes[1].bufferIndex = 0;
    mesh_vd.layouts[0].stride = 24;
    MTLVertexDescriptor *flat_vd = [MTLVertexDescriptor new];
    flat_vd.attributes[0].format = MTLVertexFormatFloat3; flat_vd.attributes[0].offset = 0; flat_vd.attributes[0].bufferIndex = 0;
    flat_vd.layouts[0].stride = 12;
    mesh_pso = pipeline(@"mesh_vertex", @"mesh_fragment", mesh_vd, true);
    gizmo_wire_pso = pipeline(@"mesh_vertex", @"mesh_color_fragment", mesh_vd, true);
    if ([dev supportsShaderBarycentricCoordinates]) wire_pso = pipeline(@"mesh_vertex", @"mesh_wire_fragment", mesh_vd, true);
    else edge_pso = pipeline(@"mesh_vertex", @"mesh_edge_fragment", mesh_vd, true);   // line fill mode instead
    xray_pso = pipeline(@"xray_vertex", @"xray_fragment", mesh_vd, true);
    outline_pso = pipeline(@"mesh_vertex", @"mesh_outline_fragment", mesh_vd, true);
    phong_pso = pipeline(@"phong_vertex", @"phong_fragment", mesh_vd, true);
    mesh_shadow_pso = pipeline(@"mesh_vertex", @"mesh_shadow_fragment", mesh_vd, true);
    {   // the shadow map's depth pass: no colour target
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"shadow_vertex"];
        d.fragmentFunction = [library newFunctionWithName:@"shadow_fragment"];
        d.vertexDescriptor = mesh_vd;
        d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        NSError *e = nil;
        shadow_pso = [device newRenderPipelineStateWithDescriptor:d error:&e];
        if (!shadow_pso) throw Slic3r::RuntimeError(std::string("Metal pipeline: ") + (e.localizedDescription.UTF8String ?: "?"));
        d.vertexFunction = [library newFunctionWithName:@"path_shadow_vertex"];   // T59: the toolpaths as casters
        d.vertexDescriptor = nil;
        path_shadow_pso = [device newRenderPipelineStateWithDescriptor:d error:&e];
        if (!path_shadow_pso) throw Slic3r::RuntimeError(std::string("Metal pipeline: ") + (e.localizedDescription.UTF8String ?: "?"));
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:1 height:1 mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        shadow_dummy = [device newTextureWithDescriptor:td];
        shadow_map = nil;
    }
    {   // the outline's depth pass: no colour target
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"mesh_vertex"];
        d.vertexDescriptor = mesh_vd;
        d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        NSError *e = nil;
        depth_only_pso = [device newRenderPipelineStateWithDescriptor:d error:&e];
        if (!depth_only_pso) throw Slic3r::RuntimeError(std::string("Metal pipeline: ") + (e.localizedDescription.UTF8String ?: "?"));
    }
    flat_pso = pipeline(@"flat_vertex", @"flat_fragment", flat_vd, true);
    plate_shadow_pso = pipeline(@"plate_shadow_vertex", @"plate_shadow_fragment", flat_vd, true);
    {   // the SSAO composite: a colour target only (the scene's depth is read, not attached)
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [library newFunctionWithName:@"ssao_vertex"];
        d.fragmentFunction = [library newFunctionWithName:@"ssao_fragment"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        NSError *e = nil;
        ssao_pso = [device newRenderPipelineStateWithDescriptor:d error:&e];
        if (!ssao_pso) throw Slic3r::RuntimeError(std::string("Metal pipeline: ") + (e.localizedDescription.UTF8String ?: "?"));
        ssao_color = nil;
        d.fragmentFunction = [library newFunctionWithName:@"fxaa_fragment"];   // T29: the same triangle, FXAA on the frame
        fxaa_pso = [device newRenderPipelineStateWithDescriptor:d error:&e];
        if (!fxaa_pso) throw Slic3r::RuntimeError(std::string("Metal pipeline: ") + (e.localizedDescription.UTF8String ?: "?"));
        fxaa_src = nil;
    }
    path_pso = pipeline(@"path_vertex", @"path_fragment", nil, false);
    path_cut_pso = pipeline(@"path_vertex", @"path_cut_fragment", nil, false);
    option_pso = pipeline(@"option_vertex", @"option_fragment", nil, false);
    {   // OptionTemplate.cpp's diamond: vertex 0 its top, 1 its bottom, 2 to 17 the ring
        uint16_t indices[96], *at = indices;
        for (uint16_t k = 0; k < 16; ++k)
            for (const int i : {0, 2 + k, 2 + (k + 1) % 16, 1, 2 + (k + 1) % 16, 2 + k}) *at++ = uint16_t(i);
        option_indices = [device newBufferWithBytes:indices length:sizeof indices options:MTLResourceStorageModeShared];
    }
    {   // T82; a GPU without these functions draws every segment
        NSError *e = nil;
        auto kernel = [&](NSString *name) -> id<MTLComputePipelineState> {
            id<MTLFunction> f = [library newFunctionWithName:name];
            id<MTLComputePipelineState> k = f ? [device newComputePipelineStateWithFunction:f error:&e] : nil;
            return k.maxTotalThreadsPerThreadgroup >= PATH_BLOCK ? k : nil;
        };
        path_base_cs = kernel(@"path_pyramid_base");
        path_level_cs = kernel(@"path_pyramid_level");
        path_cull_cs = kernel(@"path_cull");
        path_blocks_cs = kernel(@"path_block_offsets");
        path_groups_cs = kernel(@"path_group_offsets");
        path_gather_cs = kernel(@"path_gather");
        path_chunk_cs = kernel(@"path_chunk_cull");
        path_work_cs = kernel(@"path_chunk_work");
        path_fresh_cs = kernel(@"path_fresh_args");
        if (path_base_cs && path_level_cs && path_cull_cs && path_blocks_cs && path_groups_cs && path_gather_cs && path_chunk_cs && path_work_cs && path_fresh_cs) {
            path_visible_pso = pipeline(@"path_visible_vertex", @"path_fragment", nil, false);
            path_visible_cut_pso = pipeline(@"path_visible_vertex", @"path_cut_fragment", nil, false);
            static const uint16_t corners[24] = {0, 1, 2, 0, 2, 3, 0, 3, 4, 0, 4, 5, 0, 5, 6, 0, 6, 1, 5, 4, 7, 5, 7, 6};   // VG_INDICES
            std::vector<uint16_t> indices;
            for (size_t i = 0; i < PATH_BATCH * 24; ++i) indices.push_back(uint16_t(i / 24 * 8 + corners[i % 24]));
            path_indices = [device newBufferWithBytes:indices.data() length:indices.size() * sizeof(uint16_t) options:MTLResourceStorageModeShared];
        } else
            __android_log_print(ANDROID_LOG_WARN, "metal", "toolpaths are drawn without culling: %s", e.localizedDescription.UTF8String ?: "?");
    }
    td_shaded_pso = pipeline(@"texdisp_vertex", @"texdisp_shaded_fragment", nil, true);
    td_uvcheck_pso = pipeline(@"texdisp_vertex", @"texdisp_uvcheck_fragment", nil, true);
    td_flat_pso = pipeline(@"texdisp_vertex", @"texdisp_flat_fragment", nil, true);
    MTLVertexDescriptor *tex_vd = [MTLVertexDescriptor new];
    tex_vd.attributes[0].format = MTLVertexFormatFloat3; tex_vd.attributes[0].offset = 0; tex_vd.attributes[0].bufferIndex = 0;
    tex_vd.attributes[1].format = MTLVertexFormatFloat2; tex_vd.attributes[1].offset = 12; tex_vd.attributes[1].bufferIndex = 0;
    tex_vd.layouts[0].stride = 20;
    tex_pso = pipeline(@"tex_vertex", @"tex_fragment", tex_vd, true);
    layers_pso = pipeline(@"layers_vertex", @"layers_fragment", mesh_vd, false);
    layers_bar_pso = pipeline(@"layers_bar_vertex", @"layers_fragment", tex_vd, false);
    layers_tex = nil;
    layers_held = 0;
    MTLVertexDescriptor *im_vd = [MTLVertexDescriptor new];   // ImDrawVert: pos, uv, col (RGBA8)
    im_vd.attributes[0].format = MTLVertexFormatFloat2; im_vd.attributes[0].offset = offsetof(ImDrawVert, pos); im_vd.attributes[0].bufferIndex = 0;
    im_vd.attributes[1].format = MTLVertexFormatFloat2; im_vd.attributes[1].offset = offsetof(ImDrawVert, uv); im_vd.attributes[1].bufferIndex = 0;
    im_vd.attributes[2].format = MTLVertexFormatUChar4Normalized; im_vd.attributes[2].offset = offsetof(ImDrawVert, col); im_vd.attributes[2].bufferIndex = 0;
    im_vd.layouts[0].stride = sizeof(ImDrawVert);
    imgui_pso = pipeline(@"imgui_vertex", @"imgui_fragment", im_vd, true);
    imgui_font = nil;
    imgui_font_gen = ~0u;
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = MTLSamplerMinMagFilterLinear; sd.magFilter = MTLSamplerMinMagFilterLinear; sd.mipFilter = MTLSamplerMipFilterLinear;
    sd.sAddressMode = MTLSamplerAddressModeClampToEdge; sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
    sampler = [device newSamplerStateWithDescriptor:sd];
    icons.clear();
    bed_texture = nil;
    bed_texture_rev = ~0u;
    auto depth_state = [&](bool test, bool write) {
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = test ? MTLCompareFunctionLessEqual : MTLCompareFunctionAlways;
        d.depthWriteEnabled = write;
        return [device newDepthStencilStateWithDescriptor:d];
    };
    depth_write = depth_state(true, true);
    depth_read = depth_state(true, false);
    depth_off = depth_state(false, false);
    {
        MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
        d.depthCompareFunction = MTLCompareFunctionLess;
        d.depthWriteEnabled = YES;
        depth_less = [device newDepthStencilStateWithDescriptor:d];
    }
    for (auto &b : frame_ring) b = [device newBufferWithLength:sizeof(FrameUniforms) options:MTLResourceStorageModeShared];
    meshes.clear();
    td_buffers.clear();
    td_textures.clear();
    td_samplers.clear();
    td_black = nil;
    bed_key.clear();
    path_signature = 0;
    return true;
}

// the plates' fill, 10 mm grid and outlines (Viewport::draw_bed's default bed: Bed3D::render_default)
void MetalRenderer::Impl::update_bed()
{
    {
        Core &core = Core::get();
        std::unique_lock<std::recursive_mutex> lock(core.mutex, std::try_to_lock);
        if (lock.owns_lock() && core.preset_bundle) {
            Plater &p = Plater::get();
            bed_shape = p.bed_shape();
            plate_origins.clear();
            for (size_t i = 0; i < p.plates.size(); ++i) plate_origins.push_back(p.plate_origin(int(i)));
            current_plate = p.current_plate;
            exclude_regions = get_bed_excluded_regions(core.full_config());
            {   // GUI::build_plate_tilt_up_direction: the tilted "up" (belt and tilted-bed printers), else +Z
                const DynamicPrintConfig &pc = core.preset_bundle->printers.get_edited_preset().config;
                const auto *tx = pc.option<ConfigOptionFloat>("build_plate_tilt_x"), *ty = pc.option<ConfigOptionFloat>("build_plate_tilt_y");
                const double ax = tx ? tx->value : 0., ay = ty ? ty->value : 0.;
                gravity_up = ax == 0. && ay == 0. ? Vec3d::UnitZ() : Vec3d(std::tan(Geometry::deg2rad(ay)), std::tan(Geometry::deg2rad(ax)), 1.).normalized();
            }
            {
                std::string ck = std::to_string(p.revision.load()) + (core.app_config->get_bool("show_collision_volumes") ? "a" : "n") +
                                 std::to_string(p.plates.size());
                for (const BedExcludeRegion &r : exclude_regions) {
                    ck += "|" + std::to_string(r.z_min) + "," + std::to_string(r.z_max) + (r.is_collision_volume() ? "v" : "a");
                    for (const auto &pt : r.polygon.points) ck += ":" + std::to_string(pt.x()) + "," + std::to_string(pt.y());
                }
                if (ck != collision_key) {
                    collision_key = ck;
                    std::vector<float> prisms, hits;
                    Viewport::get().collision_previews(prisms, hits);
                    vol_prisms_count = prisms.size() / 3;
                    vol_hits_count = hits.size() / 3;
                    vol_prisms = prisms.empty() ? nil : [device newBufferWithBytes:prisms.data() length:prisms.size() * sizeof(float) options:MTLResourceStorageModeShared];
                    vol_hits = hits.empty() ? nil : [device newBufferWithBytes:hits.data() length:hits.size() * sizeof(float) options:MTLResourceStorageModeShared];
                }
            }
            // round 6: the printer's bed model and texture (Bed3D / PartPlate's logo) and the plates' icon states
            Viewport &vp = Viewport::get();
            vp.update_bed_assets();
            vp.update_plate_flags();
            plate_locked = vp.m_plate_locked;
            plate_settings = vp.m_plate_has_settings;
            plate_names = vp.m_plate_names;
            bed_model = vp.m_bed_model;
            bed_model_bbl = vp.m_bed_model_bbl;
            if (vp.m_bed_rgba_rev != bed_texture_rev) {
                bed_texture_rev = vp.m_bed_rgba_rev;
                bed_texture = vp.m_bed_rgba.empty() ? nil : make_texture(vp.m_bed_rgba, vp.m_bed_rgba_w, vp.m_bed_rgba_h);
            }
        }
    }
    if (bed_shape.size() < 3 || plate_origins.empty()) return;
    {   // the current plate's box, as Viewport::draw_bed sets it: focus mode and the section view read it
        const BoundingBoxf b(bed_shape);
        if (current_plate >= 0 && current_plate < int(plate_origins.size())) {
            const Vec3d &o = plate_origins[current_plate];
            Viewport::get().m_current_plate_box = BoundingBoxf3(Vec3d(b.min.x() + o.x(), b.min.y() + o.y(), -1e10), Vec3d(b.max.x() + o.x(), b.max.y() + o.y(), 1e10));
        }
    }
    std::string key = std::to_string(bed_shape.size()) + ":" + std::to_string(current_plate);
    for (auto &v : bed_shape) key += ":" + std::to_string(v.x()) + "," + std::to_string(v.y());
    for (auto &o : plate_origins) key += ";" + std::to_string(o.x()) + "," + std::to_string(o.y());
    for (auto &r : exclude_regions) {
        key += r.is_collision_volume() ? "|v" : "|a";
        for (auto &pt : r.polygon.points) key += ":" + std::to_string(pt.x()) + "," + std::to_string(pt.y());
    }
    if (key == bed_key) return;
    bed_key = key;
    std::vector<float> fill, fill_other, grid, outline, outline_cur;
    BoundingBoxf box(bed_shape);
    for (size_t pi = 0; pi < plate_origins.size(); ++pi) {
        const float ox = float(plate_origins[pi].x()), oy = float(plate_origins[pi].y());
        // fan triangulation of the (convex) bed shape: the current plate's is Bed3D's (set_bed_position), the others'
        // PartPlate::render_background
        auto &fl = int(pi) == current_plate ? fill : fill_other;
        for (size_t i = 1; i + 1 < bed_shape.size(); ++i)
            for (size_t k : {size_t(0), i, i + 1}) {
                fl.push_back(float(bed_shape[k].x()) + ox); fl.push_back(float(bed_shape[k].y()) + oy); fl.push_back(-0.02f);
            }
        auto &ol = int(pi) == current_plate ? outline_cur : outline;
        for (size_t i = 0; i < bed_shape.size(); ++i) {
            const Vec2d &a = bed_shape[i], &b = bed_shape[(i + 1) % bed_shape.size()];
            for (const Vec2d *v : {&a, &b}) { ol.push_back(float(v->x()) + ox); ol.push_back(float(v->y()) + oy); ol.push_back(0.f); }
        }
    }
    // round 6: Bed_2D's grid (Viewport::plate_grid): a step from the bed's size, every fifth line bold, clipped to the bed
    std::vector<float> grid_bold, grid_other, grid_bold_other;
    {
        Polylines thin, bold;
        Viewport::plate_grid(bed_shape, thin, bold);
        for (size_t pi = 0; pi < plate_origins.size(); ++pi) {
            const float ox = float(plate_origins[pi].x()), oy = float(plate_origins[pi].y());
            auto add = [&](const Polylines &pls, std::vector<float> &out) {
                for (const Polyline &pl : pls)
                    for (size_t k = 0; k + 1 < pl.points.size(); ++k)
                        for (const Slic3r::Point *pt : {&pl.points[k], &pl.points[k + 1]})
                            out.insert(out.end(), {float(unscale<double>(pt->x())) + ox, float(unscale<double>(pt->y())) + oy, -0.01f});
            };
            const bool cur = int(pi) == current_plate;
            add(thin, cur ? grid : grid_other);
            add(bold, cur ? grid_bold : grid_bold_other);
        }
    }
    auto buf = [&](const std::vector<float> &v, NSUInteger &count) -> id<MTLBuffer> {
        count = v.size() / 3;
        return v.empty() ? nil : [device newBufferWithBytes:v.data() length:v.size() * sizeof(float) options:MTLResourceStorageModeShared];
    };
    // the exclusions on every plate: keep-out areas (z -0.012), volume floors (-0.008) and their 1.6 mm ribbon (-0.004),
    // above the bed fill (-0.02), drawn without depth writes as PartPlate does
    std::vector<float> ex_cur, ex_other, fl_cur, fl_other, ribbon, ribbon_other;
    auto add_tris = [](std::vector<float> &out, const std::vector<Vec3d> &tris, const Vec3d &o) {
        for (const Vec3d &v : tris) out.insert(out.end(), {float(v.x() + o.x()), float(v.y() + o.y()), float(v.z())});
    };
    for (size_t pi = 0; pi < plate_origins.size(); ++pi) {
        const bool cur = int(pi) == current_plate;
        const Vec3d o(plate_origins[pi].x(), plate_origins[pi].y(), 0);
        for (const BedExcludeRegion &r : exclude_regions) {
            Polygon footprint = r.polygon;
            footprint.make_counter_clockwise();
            const ExPolygon ex(footprint);
            if (!r.is_collision_volume()) {
                add_tris(cur ? ex_cur : ex_other, triangulate_expolygon_3d(ex, -0.012), o);
                continue;
            }
            // a volume from the plate up gets the floor, one that starts higher the 1.6 mm ribbon
            if (!r.has_z_range || r.z_min <= EPSILON) {
                add_tris(cur ? fl_cur : fl_other, triangulate_expolygon_3d(ex, -0.008), o);
                continue;
            }
            const Polygons inner = offset(Polygons{footprint}, float(-scale_(1.6)));   // the default miter join
            const ExPolygons band = inner.empty() ? ExPolygons{ex} : diff_ex(Polygons{footprint}, inner);
            add_tris(cur ? ribbon : ribbon_other, triangulate_expolygons_3d(band, -0.004), o);
        }
    }
    excl_cur = buf(ex_cur, excl_cur_count);
    excl_other = buf(ex_other, excl_other_count);
    vol_floor_cur = buf(fl_cur, vol_floor_cur_count);
    vol_floor_other = buf(fl_other, vol_floor_other_count);
    vol_ribbon = buf(ribbon, vol_ribbon_count);
    vol_ribbon_other = buf(ribbon_other, vol_ribbon_other_count);
    bed_fill = buf(fill, bed_fill_count);
    bed_fill_other = buf(fill_other, bed_fill_other_count);
    bed_grid = buf(grid, bed_grid_count);
    bed_grid_bold = buf(grid_bold, bed_grid_bold_count);
    bed_grid_other = buf(grid_other, bed_grid_other_count);
    bed_grid_bold_other = buf(grid_bold_other, bed_grid_bold_other_count);
    bed_outline = buf(outline, bed_outline_count);
    bed_outline_current = buf(outline_cur, bed_outline_current_count);
}

// round 6: a shader-readable RGBA texture with its mipmaps (icons and the bed texture are seen at every zoom)
id<MTLTexture> MetalRenderer::Impl::make_texture(const std::vector<unsigned char> &rgba, int w, int h)
{
    if (w <= 0 || h <= 0 || rgba.size() < size_t(w) * h * 4) return nil;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:YES];
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [device newTextureWithDescriptor:td];
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:rgba.data() bytesPerRow:NSUInteger(w) * 4];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit generateMipmapsForTexture:t];
    [blit endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    return t;
}

// PartPlate's icon textures: resources/images/<name>.svg at 128 px, once each
// PartPlate::generate_plate_name_texture: the label's text in the bold system font, #f2754e on clear (64 px tall: the
// label is a few mm on the bed, the mipmaps take it down)
std::pair<id<MTLTexture>, float> MetalRenderer::Impl::name_texture(const std::string &text)
{
    auto it = name_textures.find(text);
    if (it != name_textures.end()) return it->second;
    if (name_textures.size() > 64) name_textures.clear();   // renamed plates: keep the cache small
    NSString *s = [NSString stringWithUTF8String:text.c_str()] ?: @"";
    NSDictionary *attrs = @{NSFontAttributeName: [UIFont boldSystemFontOfSize:56],
                            NSForegroundColorAttributeName: [UIColor colorWithRed:0xf2 / 255.0 green:0x75 / 255.0 blue:0x4e / 255.0 alpha:1]};
    const CGSize sz = [s sizeWithAttributes:attrs];
    const int w = std::max(1, int(std::ceil(sz.width))), h = std::max(1, int(std::ceil(sz.height)));
    std::vector<unsigned char> rgba(size_t(w) * h * 4, 0);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba.data(), w, h, 8, size_t(w) * 4, cs, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (ctx) {
        CGContextTranslateCTM(ctx, 0, h);   // UIKit's top-left origin: the first row in memory is the text's top
        CGContextScaleCTM(ctx, 1, -1);
        UIGraphicsPushContext(ctx);
        [s drawAtPoint:CGPointZero withAttributes:attrs];
        UIGraphicsPopContext();
        CGContextRelease(ctx);
    }
    for (size_t i = 0; i < rgba.size(); i += 4)   // straight alpha for the source-alpha blend
        if (const int a = rgba[i + 3]; a > 0 && a < 255)
            for (int c = 0; c < 3; ++c) rgba[i + c] = (unsigned char) std::min(255, rgba[i + c] * 255 / a);
    auto r = std::make_pair(make_texture(rgba, w, h), float(w) / float(h));
    name_textures[text] = r;
    return r;
}

id<MTLTexture> MetalRenderer::Impl::icon(const std::string &name)
{
    auto it = icons.find(name);
    if (it != icons.end()) return it->second;
    std::vector<unsigned char> px;
    int w = 0, h = 0;
    id<MTLTexture> t = load_rgba(resources_dir() + "/images/" + name + ".svg", px, w, h, 128) ? make_texture(px, w, h) : nil;
    icons[name] = t;
    return t;
}

id<MTLBuffer> MetalRenderer::Impl::mesh_buffer(const std::shared_ptr<const TriangleMesh> &mesh, NSUInteger &count)
{
    auto it = meshes.find(mesh.get());
    if (it != meshes.end() && !it->second.mesh.expired() && it->second.mesh.lock() == mesh) {
        count = it->second.count;
        return it->second.buffer;
    }
    // GLModel::init_from(its): flat triangles with face normals
    const indexed_triangle_set &its = mesh->its;
    std::vector<float> v;
    v.reserve(its.indices.size() * 18);
    for (const auto &f : its.indices) {
        const Vec3f &a = its.vertices[f[0]], &b = its.vertices[f[1]], &c = its.vertices[f[2]];
        Vec3f n = (b - a).cross(c - a);
        const float len = n.norm();
        if (len > 0) n /= len;
        for (const Vec3f *p : {&a, &b, &c}) { v.insert(v.end(), {p->x(), p->y(), p->z(), n.x(), n.y(), n.z()}); }
    }
    count = v.size() / 6;
    id<MTLBuffer> b = v.empty() ? nil : [device newBufferWithBytes:v.data() length:v.size() * sizeof(float) options:MTLResourceStorageModeShared];
    meshes[mesh.get()] = {mesh, b, count};
    return b;
}

// the G-code preview: one instance per visible segment of libvgcode's data, coloured by its view type
void MetalRenderer::Impl::update_paths()
{
    Preview &pv = Preview::get();
    pv.update();
    auto lock = pv.lock_viewer();
    libvgcode::Viewer *v = pv.viewer();
    if (!v || v->get_vertices_count() < 2) {
        segments = options = nil;
        segment_vertices.clear();
        option_vertices.clear();
        segment_first = segment_count = option_first = option_count = 0;
        path_signature = segments_key = 0;
        path_visible[0] = path_visible[1] = path_found = path_fresh = path_stamps = nil;
        paths_box = Slic3r::BoundingBoxf3();
        return;
    }
    const libvgcode::Interval &vis = v->get_view_visible_range();
    const libvgcode::Interval &lay = v->get_layers_view_range();
    const libvgcode::Interval &full = v->get_view_full_range();
    // T34 (libvgcode update_enabled_entities / set_layer_colors, no dimming): with the top layer only view the segments
    // start at the full range, the layers below the top one in dark grey (64) while the moves slider is short of the end
    const bool top_only = v->is_top_layer_only_view_range();
    const bool grey = full[1] != vis[1];
    const uint32_t grey_below = grey && top_only ? uint32_t(lay[1]) : 0;
    const size_t kept_vertex = v->is_spiral_vase_mode() ? size_t(v->get_view_enabled_range()[0]) : SIZE_MAX;
    size_t sig = v->get_vertices_count() * 1000003u;
    auto mix = [&sig](size_t x) { sig ^= x + 0x9e3779b97f4a7c15ull + (sig << 6) + (sig >> 2); };
    auto mix_color = [&mix](const libvgcode::Color &c) { mix(size_t(c[0]) << 16 | size_t(c[1]) << 8 | c[2]); };
    // libvgcode's positions are already in world coordinates (the result is converted with its plate's offset)
    const int plate = pv.plate();
    const bool all = g_all_paths;
    mix(size_t(plate + 1));
    mix(pv.loads());
    mix(size_t(v)); mix(size_t(v->get_view_type())); mix(size_t(v->get_time_mode()));
    for (size_t i = 0; i < libvgcode::GCODE_EXTRUSION_ROLES_COUNT; ++i) {
        mix(v->is_extrusion_role_visible(libvgcode::EGCodeExtrusionRole(i)));
        mix_color(v->get_extrusion_role_color(libvgcode::EGCodeExtrusionRole(i)));
    }
    for (size_t i = 0; i < size_t(libvgcode::EOptionType::COUNT); ++i) mix(v->is_option_visible(libvgcode::EOptionType(i)));   // the colour ranges too
    for (const auto *palette : {&v->get_tool_colors(), &v->get_color_print_colors()})
        for (const auto &c : *palette) mix(size_t(c[0]) << 24 | size_t(c[1]) << 16 | size_t(c[2]) << 8 | c[3]);
    if (all) { mix(vis[0]); mix(vis[1]); mix(lay[0]); mix(lay[1]); }   // the times to compare with: a new list for each step
    const size_t key = sig;                                            // what the segments and their colours depend on
    mix(vis[0]); mix(vis[1]); mix(lay[0]); mix(lay[1]);
    mix(top_only); mix(full[0]); mix(full[1]);
    if (sig == path_signature) return;
    path_signature = sig;
    {   // T59: GCodeViewer::load's m_paths_bounding_box (get_extrusion_bounding_box of these roles), then _render_shadows
        // lowers its top to the highest enabled layer (corner by corner: a single layer print keeps a zero Z extent)
        const libvgcode::AABox &bb = pv.extrusions_box();
        paths_box = Slic3r::BoundingBoxf3();
        if (bb[0][0] <= bb[1][0] && bb[0][1] <= bb[1][1] && bb[0][2] <= bb[1][2]) {
            paths_box.merge(Slic3r::Vec3d(bb[0][0], bb[0][1], bb[0][2]));
            paths_box.merge(Slic3r::Vec3d(bb[1][0], bb[1][1], bb[1][2]));
            const std::vector<float> zs = v->get_layers_zs();
            if (!zs.empty() && !Preview::get().is_belt_view()) {   // T65: a belt's layers are tilted
                const size_t top = std::min<size_t>(lay[1], zs.size() - 1), bottom = std::min<size_t>(lay[0], top);
                const double max_z = *std::max_element(zs.begin() + bottom, zs.begin() + top + 1);
                paths_box.max.z() = std::max(paths_box.min.z(), std::min(paths_box.max.z(), max_z));
            }
        }
    }
    if (key != segments_key) {
        segments_key = key;
        const bool travels = v->is_option_visible(libvgcode::EOptionType::Travels), wipes = v->is_option_visible(libvgcode::EOptionType::Wipes);
        std::vector<Segment> out;
        std::vector<OptionMark> marks;
        segment_vertices.clear();
        option_vertices.clear();
        out.reserve(v->get_vertices_count());
        segment_vertices.reserve(v->get_vertices_count());
        // libvgcode's is_line and is_joint (ViewerImpl.cpp): the lines that meet at vertex i, also across the vertex repeated in
        // place that starts a split path, and the tip of the cap the segment on either side of them ends in: on the outside of
        // the turn, or straight on by half a width where nothing follows (Segments_Vertex_Shader)
        const size_t count = v->get_vertices_count();
        const auto same = [v, count](size_t i) { return i + 1 < count && v->get_vertex_at(i + 1).type == v->get_vertex_at(i).type; };
        const auto stays = [v, same](size_t i) { return same(i) && v->get_vertex_at(i + 1).position == v->get_vertex_at(i).position; };
        const auto line = [v, same](size_t i) { return same(i) && v->get_vertex_at(i + 1).position != v->get_vertex_at(i).position; };
        const auto cap = [v, line, stays](size_t i, int8_t *tip) {
            tip[0] = 127, tip[1] = 0;
            const size_t before = i > 0 && line(i - 1) ? i - 1 : i > 1 && stays(i - 1) && line(i - 2) ? i - 2 : SIZE_MAX;
            const size_t after = line(i) ? i : stays(i) && line(i + 1) ? i + 1 : SIZE_MAX;
            if (before == SIZE_MAX || after == SIZE_MAX) return;
            float into[3], onto[3];
            for (int k = 0; k < 3; ++k) {
                into[k] = v->get_vertex_at(before + 1).position[k] - v->get_vertex_at(before).position[k];
                onto[k] = v->get_vertex_at(after + 1).position[k] - v->get_vertex_at(after).position[k];
            }
            const float angle = std::atan2(into[0] * onto[1] - into[1] * onto[0], into[0] * onto[0] + into[1] * onto[1] + into[2] * onto[2]);
            if (angle == 0.f) return;
            tip[0] = int8_t(std::lround(127.f * std::sin(0.5f * std::abs(angle))));
            tip[1] = int8_t(std::lround(std::copysign(127.f * std::cos(0.5f * std::abs(angle)), angle)));
        };
        for (size_t i = 1; i < count; ++i) {
            const libvgcode::PathVertex &cur = v->get_vertex_at(i);
            if (cur.is_option()) {
                if (!v->is_option_visible(libvgcode::move_type_to_option(cur.type))) continue;
                const libvgcode::Color c = v->get_vertex_color(cur);
                marks.push_back({{cur.position[0], cur.position[1], cur.position[2]}, __fp16(cur.width), __fp16(cur.height), {c[0], c[1], c[2], 255}, cur.layer_id});
                option_vertices.push_back(uint32_t(i));
                continue;
            }
            const bool extrusion = cur.is_extrusion() && v->is_extrusion_role_visible(cur.role);
            const bool travel = travels && cur.is_travel();
            const bool wipe = wipes && cur.is_wipe();
            if ((!extrusion && !travel && !wipe) || !line(i - 1)) continue;
            const libvgcode::PathVertex &prev = v->get_vertex_at(i - 1);
            const libvgcode::Color c = v->get_vertex_color(cur);
            Segment s;
            for (int k = 0; k < 3; ++k) { s.p0[k] = prev.position[k]; s.p1[k] = cur.position[k]; }
            const float thin = travel ? v->get_travels_radius() : v->get_wipes_radius();
            s.width = extrusion ? cur.width : thin;
            s.height = extrusion ? cur.height : thin;
            if (!extrusion) { s.p0[2] += 0.5f * thin; s.p1[2] += 0.5f * thin; }   // only extrusions lie half a height under their points
            s.color[0] = c[0]; s.color[1] = c[1]; s.color[2] = c[2]; s.color[3] = 255;
            s.layer = cur.layer_id;
            cap(i - 1, s.caps);
            cap(i, s.caps + 2);
            out.push_back(s);
            segment_vertices.push_back(uint32_t(i));
        }
        segments = out.empty() ? nil : [device newBufferWithBytes:out.data() length:out.size() * sizeof(Segment) options:MTLResourceStorageModeShared];
        options = marks.empty() ? nil : [device newBufferWithBytes:marks.data() length:marks.size() * sizeof(OptionMark) options:MTLResourceStorageModeShared];
        path_boxes = out.size() < PATH_CULL_MIN ? nil : chunk_boxes(out);
        path_visible[0] = path_visible[1] = path_found = path_fresh = path_stamps = nil;   // cull_paths makes them for the new count
        path_listed = false;
    }
    seg_plate = plate;
    const size_t first = std::max<size_t>(top_only ? std::min<size_t>(full[0], vis[0]) : vis[0], 1);
    const auto begin = segment_vertices.begin(), end = segment_vertices.end();
    const auto from = std::lower_bound(begin, end, uint32_t(first)), to = std::upper_bound(from, end, uint32_t(vis[1]));
    segment_first = size_t(from - begin);
    segment_count = size_t(to - from);
    path_grey_below = grey_below;    // the shader's: decode_color's rgb = vec3(64.0)
    const auto kept = kept_vertex < size_t(UINT32_MAX) ? std::lower_bound(begin, end, uint32_t(kept_vertex)) : end;
    path_kept = kept != end && *kept == kept_vertex ? uint32_t(kept - begin) : UINT32_MAX;
    // the options of update_enabled_entities' range, [low, high): one more step shows the mark at the tool's position, and a
    // single layer of a spiral vase starts one step earlier
    size_t low = top_only ? full[0] : vis[0], high = vis[1];
    if (high + 1 < v->get_vertices_count() && v->get_vertex_at(high).is_option()) ++high;
    if (v->is_spiral_vase_mode() && lay[0] > 0 && lay[0] == lay[1] && low > 0) --low;
    const auto marks = option_vertices.begin(), marks_end = option_vertices.end();
    const auto mark = std::lower_bound(marks, marks_end, uint32_t(low));
    option_first = size_t(mark - marks);
    option_count = size_t(std::lower_bound(mark, marks_end, uint32_t(high)) - mark);
    const auto kept_mark = kept_vertex < size_t(UINT32_MAX) ? std::lower_bound(marks, marks_end, uint32_t(kept_vertex)) : marks_end;
    option_kept = kept_mark != marks_end && *kept_mark == kept_vertex ? uint32_t(kept_mark - marks) : UINT32_MAX;
}

// ViewerImpl::render_options: a small diamond for each mark, over the segments
void MetalRenderer::Impl::draw_options(id<MTLRenderCommandEncoder> enc, PathUniforms pu)
{
    if (!options || !option_count) return;
    pu.first = uint32_t(option_first);
    pu.last = uint32_t(option_first + option_count);
    pu.kept = option_kept;
    [enc setRenderPipelineState:option_pso];
    [enc setCullMode:MTLCullModeBack];
    [enc setFrontFacingWinding:MTLWindingCounterClockwise];
    [enc setVertexBuffer:options offset:0 atIndex:0];
    [enc setVertexBytes:&pu length:sizeof pu atIndex:3];
    [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:96 indexType:MTLIndexTypeUInt16 indexBuffer:option_indices indexBufferOffset:0
                 instanceCount:option_count];
    [enc setCullMode:MTLCullModeNone];
}

// T84: a box around everything each run of PATH_CHUNK segments draws, with path_can_be_seen's centre lines and reach
id<MTLBuffer> MetalRenderer::Impl::chunk_boxes(const std::vector<Segment> &all)
{
    struct Box { float lo[3], hi[3]; };
    const size_t count = (all.size() + PATH_CHUNK - 1) / PATH_CHUNK;
    id<MTLBuffer> buffer = [device newBufferWithLength:count * sizeof(Box) options:MTLResourceStorageModeShared];
    Box *boxes = (Box *) buffer.contents;
    if (!boxes) return nil;
    tbb::parallel_for(tbb::blocked_range<size_t>(0, count, 1024), [&](const tbb::blocked_range<size_t> &range) {
        for (size_t i = range.begin(); i < range.end(); ++i) {
            simd_float3 lo = simd_make_float3(FLT_MAX, FLT_MAX, FLT_MAX), hi = -lo;
            for (size_t k = i * PATH_CHUNK; k < std::min(all.size(), (i + 1) * size_t(PATH_CHUNK)); ++k) {
                const Segment &s = all[k];
                const simd_float3 p0 = simd_make_float3(s.p0[0], s.p0[1], s.p0[2]), p1 = simd_make_float3(s.p1[0], s.p1[1], s.p1[2]), line = p1 - p0;
                const float len = simd_length(line);
                const simd_float3 bx = len > 1e-6f ? line / len : simd_make_float3(1.f, 0.f, 0.f);
                const simd_float3 up = std::abs(bx.z) > 0.99f ? simd_make_float3(1.f, 0.f, 0.f) : simd_make_float3(0.f, 0.f, 1.f);
                const simd_float3 down = simd_cross(bx, simd_normalize(simd_cross(up, bx))) * (0.5f * s.height);
                const float r = 0.505f * std::max<float>(s.width, s.height) + 2e-3f;   // and the shader's rounding
                lo = simd_min(lo, simd_min(p0, p1) - down - r);
                hi = simd_max(hi, simd_max(p0, p1) - down + r);
            }
            boxes[i] = {{lo.x, lo.y, lo.z}, {hi.x, hi.y, hi.z}};
        }
    });
    return buffer;
}

PathUniforms MetalRenderer::Impl::path_uniforms(Viewport &vp, int w, int h)
{
    PathUniforms pu{};
    pu.first = uint32_t(segment_first);
    pu.last = uint32_t(segment_first + segment_count);
    pu.grey_below = path_grey_below;
    pu.kept = path_kept;
    pu.width = uint32_t(w);
    pu.height = uint32_t(h);
    pu.levels = uint32_t(PATH_LEVELS);
    Vec3d n;
    double d;
    // GLCanvas3D::_render_gcode: GCodeViewer::set_clipping_plane(_get_section_view_plane())
    pu.clip = vp.clipping_plane(n, d) ? simd_make_float4(float(-n.x()), float(-n.y()), float(-n.z()), float(d)) : simd_make_float4(0.f, 0.f, 0.f, 1.f);
    return pu;
}

// T82, T85: a large print is drawn in two parts. First what the last frame has seen and the top layers (draw_known_paths): with
// their depth, cull_paths finds what can be seen in this frame, path_visible[path_list] for the next one, and what of it is
// not drawn yet, path_fresh. That is the second part. False when every segment is to be drawn
bool MetalRenderer::Impl::can_cull_paths(PathUniforms &pu)
{
    if (!path_visible_pso || !segments || !path_boxes || segment_count < PATH_CULL_MIN || g_all_paths) {
        path_listed = false;
        return false;
    }
    const NSUInteger total = segment_vertices.size();
    if (!path_found) {
        auto make = [&](NSUInteger n) { return [device newBufferWithLength:std::max<NSUInteger>(n, 1) * sizeof(uint32_t) options:MTLResourceStorageModePrivate]; };
        const NSUInteger most = total / PATH_BLOCK + 2;
        path_found = make(most * PATH_BLOCK);
        path_counts = make(most);
        path_offsets = make(most);
        path_group_counts = make(most / PATH_BLOCK + 1);
        path_chunks = make(total / PATH_CHUNK + 1);
        path_chunk_args = make(6);
        path_work = make(7);
        path_blocks_left = make(1);
        for (int i = 0; i < 2; ++i) {
            path_visible[i] = make(total);
            path_args[i] = make(6);
        }
        path_stamps = make(total / 2 + 1);
        path_fresh = make(total);
        path_fresh_count = [device newBufferWithLength:sizeof(uint32_t) options:MTLResourceStorageModeShared];   // (the tests read it)
        path_fresh_args = make(6);
        path_stamp = 0;
        path_listed = false;
    }
    // the levels halve without a remainder: a texel of level n is 2^(n+1) pixels
    const NSUInteger unit = NSUInteger(1) << (PATH_LEVELS - 1), pw = ((pu.width + 1) / 2 + unit - 1) / unit * unit, ph = ((pu.height + 1) / 2 + unit - 1) / unit * unit;
    if (!path_pyramid || path_pyramid.width != pw || path_pyramid.height != ph) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:pw height:ph mipmapped:YES];
        td.mipmapLevelCount = std::min<NSUInteger>(td.mipmapLevelCount, PATH_LEVELS);
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
        td.storageMode = MTLStorageModePrivate;
        path_pyramid = [device newTextureWithDescriptor:td];
        NSMutableArray *levels = [NSMutableArray array];
        for (NSUInteger i = 0; i < path_pyramid.mipmapLevelCount; ++i)
            [levels addObject:[path_pyramid newTextureViewWithPixelFormat:MTLPixelFormatR32Float textureType:MTLTextureType2D levels:NSMakeRange(i, 1) slices:NSMakeRange(0, 1)]];
        path_levels = levels;
    }
    pu.levels = uint32_t(path_levels.count);
    return true;
}

// the first segment of the top layers is returned. The pipeline and the segments are set
uint32_t MetalRenderer::Impl::draw_known_paths(id<MTLRenderCommandEncoder> enc, PathUniforms pu)
{
    [enc setVertexBuffer:path_visible[path_list] offset:0 atIndex:4];
    [enc setVertexBuffer:path_args[path_list] offset:0 atIndex:5];
    if (path_listed)
        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:path_indices indexBufferOffset:0
                    indirectBuffer:path_args[path_list] indirectBufferOffset:0];
    // the range's top layers: seen for the first time when the layer slider goes up. In order, after those of the list
    const Segment *all = (const Segment *) segments.contents;
    const uint32_t top = all[pu.last - 1].layer;
    const size_t most = std::min<size_t>(segment_count, 60000);
    PathUniforms tu = pu;
    tu.source = 1;
    tu.first = uint32_t(std::partition_point(all + pu.last - most, all + pu.last, [top](const Segment &s) { return s.layer + 3 < top; }) - all);
    [enc setVertexBytes:&tu length:sizeof tu atIndex:3];
    [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:PATH_BATCH * 24 indexType:MTLIndexTypeUInt16 indexBuffer:path_indices indexBufferOffset:0
                 instanceCount:(tu.last - tu.first + PATH_BATCH - 1) / PATH_BATCH];
    return tu.first;
}

void MetalRenderer::Impl::cull_paths(id<MTLCommandBuffer> cmd, id<MTLBuffer> frame, PathUniforms pu, uint32_t top)
{
    const int now = 1 - path_list;
    // where two touching lines are at the same depth, the later one of the print is to be seen. A fresh one is drawn after
    // both, so a frame that moved may have some of these pixels the other way round (T82 counts them): one more frame follows
    const decltype(path_look) look = {last_view_projection, pu};
    path_unsettled = !path_listed || memcmp(&look, &path_look, sizeof look) != 0;
    path_look = look;
    if (path_stamp == UINT16_MAX) path_stamp = 0, path_listed = false;   // (the stamps of 65535 frames ago are cleared below)
    if (path_stamp == 0) {
        id<MTLBlitCommandEncoder> clear = [cmd blitCommandEncoder];
        [clear fillBuffer:path_stamps range:NSMakeRange(0, path_stamps.length) value:0];
        [clear endEncoding];
    }
    struct { uint32_t top; uint16_t now, last; } drawn = {top, uint16_t(path_stamp + 1), uint16_t(path_listed ? path_stamp : UINT16_MAX)};
    ++path_stamp;

    id<MTLComputeCommandEncoder> ce = [cmd computeCommandEncoder];
    for (NSUInteger i = 0; i < path_levels.count; ++i) {
        [ce setComputePipelineState:i == 0 ? path_base_cs : path_level_cs];
        [ce setTexture:i == 0 ? depth : path_levels[i - 1] atIndex:0];
        [ce setTexture:path_levels[i] atIndex:1];
        [ce dispatchThreadgroups:MTLSizeMake((path_levels[i].width + 7) / 8, (path_levels[i].height + 7) / 8, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    }
    // T84: first the runs of segments, by their boxes, then the segments of the runs that are left. Both ways the blocks'
    // finds are put together in order
    const MTLSize group = MTLSizeMake(PATH_BLOCK, 1, 1), one = MTLSizeMake(1, 1, 1);
    const NSUInteger runs = (pu.last - 1) / PATH_CHUNK - pu.first / PATH_CHUNK + 1, blocks = (runs + PATH_BLOCK - 1) / PATH_BLOCK;
    const uint32_t count = uint32_t(blocks);
    [ce setTexture:path_pyramid atIndex:0];
    [ce setThreadgroupMemoryLength:PATH_BLOCK * 2 * sizeof(uint32_t) atIndex:0];
    [ce setThreadgroupMemoryLength:16 atIndex:1];
    [ce setBuffer:path_fresh_count offset:0 atIndex:9];
    for (int pass = 0; pass < 2; ++pass) {
        const bool chunks = pass == 0;
        [ce setComputePipelineState:chunks ? path_chunk_cs : path_cull_cs];
        [ce setBuffer:chunks ? path_boxes : segments offset:0 atIndex:0];
        [ce setBuffer:frame offset:0 atIndex:1];
        [ce setBytes:&pu length:sizeof pu atIndex:3];
        [ce setBuffer:path_found offset:0 atIndex:4];
        [ce setBuffer:path_counts offset:0 atIndex:5];
        if (chunks) [ce dispatchThreadgroups:MTLSizeMake(blocks, 1, 1) threadsPerThreadgroup:group];
        else {
            [ce setBuffer:path_chunks offset:0 atIndex:6];
            [ce setBuffer:path_work offset:0 atIndex:7];
            [ce setTexture:depth atIndex:1];
            [ce setBytes:&drawn length:sizeof drawn atIndex:2];
            [ce setBuffer:path_stamps offset:0 atIndex:8];
            [ce setBuffer:path_fresh offset:0 atIndex:10];
            [ce dispatchThreadgroupsWithIndirectBuffer:path_work indirectBufferOffset:0 threadsPerThreadgroup:group];
        }
        [ce setComputePipelineState:path_blocks_cs];
        if (chunks) [ce setBytes:&count length:sizeof count atIndex:0];
        else [ce setBuffer:path_blocks_left offset:0 atIndex:0];
        [ce setBuffer:path_counts offset:0 atIndex:1];
        [ce setBuffer:path_offsets offset:0 atIndex:2];
        [ce setBuffer:path_group_counts offset:0 atIndex:3];
        if (chunks) [ce dispatchThreadgroups:MTLSizeMake((blocks + PATH_BLOCK - 1) / PATH_BLOCK, 1, 1) threadsPerThreadgroup:group];
        else [ce dispatchThreadgroupsWithIndirectBuffer:path_work indirectBufferOffset:3 * sizeof(uint32_t) threadsPerThreadgroup:group];
        [ce setComputePipelineState:path_groups_cs];
        [ce setBuffer:chunks ? path_chunk_args : path_args[now] offset:0 atIndex:5];
        [ce dispatchThreadgroups:one threadsPerThreadgroup:one];
        [ce setComputePipelineState:path_gather_cs];
        [ce setBuffer:chunks ? path_chunks : path_visible[now] offset:0 atIndex:6];
        if (chunks) [ce dispatchThreadgroups:MTLSizeMake(blocks, 1, 1) threadsPerThreadgroup:group];
        else [ce dispatchThreadgroupsWithIndirectBuffer:path_work indirectBufferOffset:0 threadsPerThreadgroup:group];
        if (chunks) {
            [ce setComputePipelineState:path_work_cs];
            [ce setBuffer:path_work offset:0 atIndex:6];
            [ce setBuffer:path_blocks_left offset:0 atIndex:8];
            [ce dispatchThreadgroups:one threadsPerThreadgroup:one];
        }
    }
    [ce setComputePipelineState:path_fresh_cs];
    [ce setBuffer:path_fresh_args offset:0 atIndex:5];
    [ce dispatchThreadgroups:one threadsPerThreadgroup:one];
    [ce endEncoding];
    path_list = now;
    path_listed = true;
}

// _render_plate_switcher's thumbnails (Plater::update_plate_thumbnails): read under the engine lock when it is free, each
// plate redrawn only when what it shows changed (its parts, where they are, their colours)
void MetalRenderer::Impl::update_switcher()
{
    std::unique_lock<std::recursive_mutex> lock(Core::get().mutex, std::try_to_lock);
    if (!lock.owns_lock()) return;
    Plater &p = Plater::get();
    if (p.revision == switcher_rev && switcher.size() == p.plates.size()) return;
    switcher_rev = p.revision;
    switcher.resize(p.plates.size());
    imgui_textures.clear();
    for (size_t i = 0; i < p.plates.size(); ++i) {
        SwitcherThumb &t = switcher[i];
        t.name = p.plates[i].name;
        const ThumbScene sc = thumb_scene(int(i));
        t.empty = sc.items.empty();
        size_t h = sc.items.size() + 1;
        auto combine = [&h](size_t v) { h ^= v + 0x9e3779b9 + (h << 6) + (h >> 2); };
        for (const ThumbScene::Item &it : sc.items) {
            combine(std::hash<const void *>()(it.mesh.get()));
            for (int k = 0; k < 16; ++k) combine(std::hash<double>()(it.matrix.matrix().data()[k]));
            for (int k = 0; k < 4; ++k) combine(std::hash<float>()(it.color.data()[k]));
        }
        for (double v : {sc.plate_box.min.x(), sc.plate_box.min.y(), sc.plate_box.max.x(), sc.plate_box.max.y()}) combine(std::hash<double>()(v));
        if (h != t.hash || !t.tex) {
            t.hash = h;
            const ThumbnailData d = render_thumbnail(sc, 256, 256, ThumbView::Iso);
            t.tex = d.is_valid() ? make_texture(d.pixels, int(d.width), int(d.height)) : nil;
        }
        if (t.tex) imgui_textures.insert((__bridge void *) t.tex);
    }
}

// GLCanvas3D::_render_shadows (Viewport::draw_shadows on GLES) in Prepare: the printable model parts as drawn, clipped
// as drawn, into the light's depth map (Realistic::fit_shadow places the light; a static light keeps its map while
// nothing moves), and the plate mask of the shown plates for the plate pass. Not in the Assembly view. Sets the frame's
// shadow uniforms; their intensity stays 0 when there is no map. In Preview the toolpaths cast instead (T59).
void MetalRenderer::Impl::shadow_pass(id<MTLCommandBuffer> cmd, const Eigen::Matrix4f &view, bool preview, FrameUniforms *fu)
{
    Viewport &vp = Viewport::get();
    Realistic &rv = Realistic::get();
    rv.invalidate();
    fu->shadow = simd_make_float4(0.f, 0.f, 0.f, 0.f);
    plate_mask.clear();
    if (rv.shadow_mode(preview) == 0 || Plater::get().assemble_view || Viewport::get().m_cad_revision || !shadow_pso || bed_shape.size() < 3 || (preview && !path_shadow_pso)) {
        shadow_map = nil;   // 16 MB: kept only while shadows are on
        return;
    }
    // Viewport::draw_bed's plate mask (fans at z = 0) and the plates' extent; focus mode shows the current plate only
    const BoundingBoxf box(bed_shape);
    const Vec2d c = box.center();
    BoundingBoxf3 plates;
    for (size_t i = 0; i < plate_origins.size(); ++i) {
        if (vp.m_focus_mode && int(i) != current_plate) continue;
        const Vec3d &o = plate_origins[i];
        for (size_t k = 0; k < bed_shape.size(); ++k) {
            const Vec2d &a = bed_shape[k], &b = bed_shape[(k + 1) % bed_shape.size()];
            plate_mask.insert(plate_mask.end(), {float(c.x() + o.x()), float(c.y() + o.y()), 0.f, float(a.x() + o.x()), float(a.y() + o.y()), 0.f,
                                                 float(b.x() + o.x()), float(b.y() + o.y()), 0.f});
        }
        plates.merge(Vec3d(box.min.x() + o.x(), box.min.y() + o.y(), 0.));
        plates.merge(Vec3d(box.max.x() + o.x(), box.max.y() + o.y(), 0.));
    }
    struct Caster { id<MTLBuffer> b; NSUInteger count; Eigen::Matrix4f model; simd_float4 clip; };
    std::vector<Caster> casters;
    BoundingBoxf3 box3;
    size_t key = 1;
    auto combine = [&key](size_t v) { key ^= v + 0x9e3779b9 + (key << 6) + (key >> 2); };
    // T59: in Preview the toolpaths are the casters (GCodeViewer::render_shadow_casters; shells never cast), keyed by
    // shadow_casters_signature (the drawn segments' signature and the paths box)
    if (preview) {
        if (!segments || !segment_count || !paths_box.defined) { shadow_map = nil; return; }
        box3 = paths_box;
        combine(path_signature);
        const simd_float4 clip = path_uniforms(vp, 0, 0).clip;
        for (int i = 0; i < 4; ++i) combine(std::hash<float>()(clip[i]));
        for (double v : {box3.min.x(), box3.min.y(), box3.min.z(), box3.max.x(), box3.max.y(), box3.max.z()}) combine(std::hash<double>()(v));
    }
    std::vector<RenderVolume> vols;
    unsigned revision = 0;
    if (!preview) {
        std::lock_guard<std::mutex> l(vp.m_scene_mutex);
        vols = vp.m_volumes;
        revision = vp.m_volumes_revision;
    }
    if (!preview) Viewport::hide_for_tool(vols);
    const Transform3d gizmo = vp.m_gizmo_drag ? Gizmos::get().drag_transform() : Transform3d::Identity();
    Vec3d cut_n;
    double cut_d;
    const bool cut_on = vp.clipping_plane(cut_n, cut_d);
    for (const RenderVolume &r : vols) {
        if (!r.mesh || !r.printable || !r.model_part || r.wipe_tower) continue;
        if (Simplify::get().hides(r.obj, r.inst, r.vol) || Gizmos::get().cut_parts_hide(r.obj)) continue;
        NSUInteger count = 0;
        id<MTLBuffer> b = mesh_buffer(r.mesh, count);
        if (!b) continue;
        const Transform3d m = vp.drawn_matrix(r, revision, gizmo);
        box3.merge(r.bbox.transformed(m * r.matrix.inverse()));   // the world box, moved as drawn
        float cp[4];
        simd_float4 clip = simd_make_float4(0.f, 0.f, 1.f, FLT_MAX);   // _render_shadows clips the casters as drawn
        if (Gizmos::get().clip(r.obj, cp)) clip = simd_make_float4(cp[0], cp[1], cp[2], cp[3]);
        else if (cut_on) clip = simd_make_float4(float(-cut_n.x()), float(-cut_n.y()), float(-cut_n.z()), float(cut_d));
        casters.push_back({b, count, m.matrix().cast<float>(), clip});
        // _shadow_casters_signature: the volumes, their meshes, where they are and how they are cut
        combine(std::hash<const void *>()(r.mesh.get()));
        for (int k = 0; k < 16; ++k) combine(std::hash<double>()(m.matrix().data()[k]));
        for (int k = 0; k < 4; ++k) combine(std::hash<float>()(clip[k]));
    }
    Realistic::ShadowFit fit;
    if (!rv.fit_shadow(preview, box3, plates, view, key, fit)) return;
    if (!shadow_map) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                      width:Realistic::SIZE height:Realistic::SIZE mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        shadow_map = [device newTextureWithDescriptor:td];
        rv.forget_shadow_map();
        if (!shadow_map) return;
    }
    if (!rv.shadow_cached(fit.key)) {
        MTLRenderPassDescriptor *sp = [MTLRenderPassDescriptor renderPassDescriptor];
        sp.depthAttachment.texture = shadow_map;
        sp.depthAttachment.clearDepth = 1.0;
        sp.depthAttachment.loadAction = MTLLoadActionClear;
        sp.depthAttachment.storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> se = [cmd renderCommandEncoderWithDescriptor:sp];
        [se setViewport:(MTLViewport){0, 0, double(Realistic::SIZE), double(Realistic::SIZE), 0, 1}];
        [se setRenderPipelineState:shadow_pso];
        [se setDepthStencilState:depth_less];
        [se setCullMode:MTLCullModeNone];
        [se setDepthBias:4.f slopeScale:4.f clamp:0.f];   // glPolygonOffset(4, 4)
        const Eigen::Matrix4f light = gl_to_metal_depth() * fit.proj * fit.view;
        if (preview) {   // Segments_Shadow_Caster_Vertex_Shader: one light-facing ribbon per segment
            DrawUniforms du{};
            du.view_model = to_simd(light);
            du.color = simd_make_float4(fit.view(2, 0), fit.view(2, 1), fit.view(2, 2), 0.f);   // to_light: the light view's z row
            du.clip_plane = path_uniforms(vp, 0, 0).clip;
            [se setRenderPipelineState:path_shadow_pso];
            [se setVertexBuffer:segments offset:segment_first * sizeof(Segment) atIndex:0];
            [se setVertexBytes:&du length:sizeof du atIndex:2];
            [se setFragmentBytes:&du length:sizeof du atIndex:2];
            [se drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6 instanceCount:segment_count];
        }
        for (const Caster &k : casters) {
            DrawUniforms du{};
            du.model = to_simd(k.model);
            du.view_model = to_simd(light * k.model);   // shadow_vertex: the light's clip matrix
            du.clip_plane = k.clip;
            [se setVertexBuffer:k.b offset:0 atIndex:0];
            [se setVertexBytes:&du length:sizeof du atIndex:2];
            [se setFragmentBytes:&du length:sizeof du atIndex:2];
            [se drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:k.count];
        }
        [se endEncoding];
    }
    rv.shadow_drawn(fit.key);
    fu->shadow_vp = to_simd(rv.light_vp());
    fu->shadow = simd_make_float4(Realistic::SHADOW_INTENSITY, rv.texel(), 0.f, 0.f);
    const float *b = rv.shadow_bounds();
    fu->shadow_bounds = simd_make_float4(b[0], b[1], b[2], b[3]);
}

bool MetalRenderer::Impl::encode(id<MTLCommandBuffer> cmd, MTLRenderPassDescriptor *pass, int w, int h)
{
    Viewport &vp = Viewport::get();
    // round 5b: the main thread never waits for the engine lock; while another thread holds it the zoom waits a frame
    if (vp.win().zoom_to_bed.exchange(false) && !vp.zoom_to("plate", false)) vp.win().zoom_to_bed = true;
    vp.snapshot();
    const bool cad = vp.m_cad_revision != 0;   // T72: the Design view, with its own bed and none of the plates' tools
    // T43 Benchmark 3D Scene (SceneBenchmarkDialog::on_idle): this frame's camera or layers, and the last frame's times
    Benchmark &bench = Benchmark::get();
    if (bench.running()) {
        bench.set_gpu(gpu_name(), gpu_family(), 1);
        bench.add_timing(cpu_ms, gpu_ms, wait_ms);
    }
    const bool benchmark = bench.frame();
    vp.update_clipping_plane();   // GLCanvas3D::_get_volumes_clipping_plane for this frame (the section view)
    Camera cam = vp.camera();
    // the camera follows the view's size (resize()), not the render target's: during a live resize the drawable
    // keeps its old size, is drawn with the new aspect and the layer scales it to the new bounds without distortion
    if (cam.width <= 1 || cam.height <= 1) {
        vp.resize(w, h);
        cam = vp.camera();
    }
    const double near_z = cam.near_z(), far_z = cam.far_z();
    const Eigen::Matrix4f view = cam.view().cast<float>();
    const Eigen::Matrix4f proj = gl_to_metal_depth() * cam.projection(near_z, far_z).cast<float>();
    id<MTLBuffer> fb = frame_ring[frame_index];
    frame_index = (frame_index + 1) % kFramesInFlight;
    FrameUniforms *fu = (FrameUniforms *) fb.contents;
    fu->view = to_simd(view);
    fu->projection = to_simd(proj);
    fu->view_projection = to_simd(proj * view);
    last_view_projection = fu->view_projection;

    update_bed();
    const bool preview = drew_preview = vp.win().preview;
    if (preview) update_paths();
    // the realistic view (Realistic.hpp): static shadows also light the objects from their light (_static_light_dir_eye)
    Realistic &rv = Realistic::get();
    Vec3f static_light;
    fu->light = rv.static_light_eye(preview, view, static_light)
                    ? simd_make_float4(static_light.x(), static_light.y(), static_light.z(), 1.f) : simd_make_float4(0.f, 0.f, 1.f, 0.f);

    // T59, _render_gcode: the toolpaths' tone (set_tone) and gloss (set_gloss); light_top_dir is fu->light's
    fu->tone = simd_make_float4(rv.exposure(preview), Realistic::SATURATION, rv.gloss(preview), 0.f);
    shadow_pass(cmd, view, preview, fu);   // before the scene's pass: the map is its own render pass
    PathUniforms pu = path_uniforms(vp, w, h);
    const bool culled = preview && can_cull_paths(pu);

    // DEFAULT_BG_LIGHT_COLOR, DEFAULT_BG_LIGHT_COLOR_DARK (GLCanvas3D.cpp)
    const bool dark = Core::get().app_config && Core::get().app_config->get("dark_color_mode") == "1";   // Viewport's dark_mode
    pass.colorAttachments[0].clearColor = dark ? MTLClearColorMake(0.329, 0.329, 0.353, 1.0) : MTLClearColorMake(0.906, 0.906, 0.906, 1.0);
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.depthAttachment.texture = depth;
    pass.depthAttachment.clearDepth = 1.0;
    pass.depthAttachment.loadAction = MTLLoadActionClear;
    // Show outline: the selected volumes are drawn again in a later pass that tests against this depth
    bool outline = vp.m_show_outline && !preview && outline_pso && depth_only_pso;
    if (outline) {
        bool any = false;
        std::lock_guard<std::mutex> l(vp.m_scene_mutex);
        for (const RenderVolume &r : vp.m_volumes) any |= r.selected && !r.wipe_tower && r.mesh;
        outline = any;
    }
    // SSAO (_is_ssao_enabled): the scene goes to ssao_color; apply_ssao composites it into the target before the gizmos
    id<MTLTexture> target = pass.colorAttachments[0].texture;
    bool ssao = rv.ssao(preview) && ssao_pso && target && depth;
    if (ssao) {
        if (!ssao_color || ssao_color.width != target.width || ssao_color.height != target.height) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                          width:target.width height:target.height mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            td.storageMode = MTLStorageModePrivate;
            ssao_color = [device newTextureWithDescriptor:td];
        }
        ssao = ssao_color != nil;
    } else
        ssao_color = nil;
    if (ssao) pass.colorAttachments[0].texture = ssao_color;
    pass.depthAttachment.storeAction = outline || ssao || culled ? MTLStoreActionStore : MTLStoreActionDontCare;
    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:pass];
    [enc setViewport:(MTLViewport){0, 0, double(w), double(h), 0, 1}];
    [enc setVertexBuffer:fb offset:0 atIndex:1];
    [enc setFragmentBuffer:fb offset:0 atIndex:1];   // phong_fragment's light
    const bool shadows = fu->shadow.x > 0.f && shadow_map;
    [enc setFragmentTexture:shadows ? shadow_map : shadow_dummy atIndex:4];

    // bed (Bed3D::DEFAULT_MODEL_COLOR x 0.8, PartPlate::LINE_TOP_COLOR / LINE_TOP_SEL_COLOR)
    auto flat = [&](id<MTLBuffer> b, NSUInteger count, MTLPrimitiveType type, simd_float4 color) {
        if (!b || !count) return;
        DrawUniforms du{};
        du.model = matrix_identity_float4x4;
        du.color = color;
        [enc setRenderPipelineState:flat_pso];
        [enc setVertexBuffer:b offset:0 atIndex:0];
        [enc setVertexBytes:&du length:sizeof du atIndex:2];
        [enc setFragmentBytes:&du length:sizeof du atIndex:2];
        [enc drawPrimitives:type vertexStart:0 vertexCount:count];
    };
    // round 6 (GLES Viewport::draw_bed): the printer's bed model when it has one, else the flat bed; then its texture
    const BoundingBoxf bbox(bed_shape.size() >= 3 ? BoundingBoxf(bed_shape) : BoundingBoxf());
    const bool focus = vp.m_focus_mode && !preview;   // GLCanvas3D::_hides_inactive_plates
    const int hover_icon = vp.win().hover_icon.load();     // IP.4: the plate icon under a hovering pointer (plate * 16 + icon)
    // _render_bed / _render_platelist(bottom = !camera.is_looking_downward()): seen from below, Bed3D draws no model or
    // background and PartPlate no background, logo or exclusions, so the bed is see-through (the grid stays)
    const bool bottom = (Vec3d(cam.target) - cam.eye()).z() >= 0.;
    [enc setDepthStencilState:depth_write];
    // GLCanvas3D::_render: the Assembly view has no bed, plates, icons or axes (its _render_plane is empty)
    if (!Plater::get().assemble_view && !cad) {
    // the other plates: PartPlate::render_background, UNSELECT_COLOR / UNSELECT_DARK_COLOR (the current plate's returns
    // at once: Bed3D is there). The desktop draws the bed after the opaque objects without depth writes; drawn first
    // here, it writes depth so the parts of sinking objects below it stay hidden as there
    if (!focus && !bottom)
        flat(bed_fill_other, bed_fill_other_count, MTLPrimitiveTypeTriangle,
             dark ? simd_make_float4(0.384f, 0.384f, 0.412f, 1.f) : simd_make_float4(0.82f, 0.82f, 0.82f, 1.f));
    // Bed3D: the one bed, under the current plate (PartPlateList::select_plate -> set_bed_position)
    if (bottom) {
    } else if (bed_model && bed_shape.size() >= 3 && current_plate >= 0 && current_plate < int(plate_origins.size())) {
        NSUInteger count = 0;
        if (id<MTLBuffer> b = mesh_buffer(bed_model, count)) {
            [enc setRenderPipelineState:mesh_pso];
            [enc setCullMode:MTLCullModeBack];
            [enc setFrontFacingWinding:MTLWindingCounterClockwise];
            for (size_t pi = size_t(current_plate); pi == size_t(current_plate); ++pi) {
                Eigen::Matrix4f m = Eigen::Matrix4f::Identity();
                m(0, 3) = float(plate_origins[pi].x() + bbox.center().x());
                m(1, 3) = float(plate_origins[pi].y() + bbox.center().y());
                m(2, 3) = -0.41f - 0.03f;
                if (bed_model_bbl) { m(0, 3) -= float(bed_shape[2].x() / 2.0); m(1, 3) -= float(bed_shape[2].y() / 2.0); }
                const Eigen::Matrix4f vm = view * m;
                const Eigen::Matrix3f nm = vm.block<3, 3>(0, 0).inverse().transpose();
                DrawUniforms du{};
                du.model = to_simd(m);
                du.view_model = to_simd(vm);
                for (int c = 0; c < 3; ++c) du.normal_matrix.columns[c] = simd_make_float3(nm(0, c), nm(1, c), nm(2, c));
                du.color = dark ? simd_make_float4(0.255f, 0.255f, 0.283f, 1.f) : simd_make_float4(0.3255f, 0.337f, 0.337f, 1.f);
                [enc setVertexBuffer:b offset:0 atIndex:0];
                [enc setVertexBytes:&du length:sizeof du atIndex:2];
                [enc setFragmentBytes:&du length:sizeof du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
            }
            [enc setCullMode:MTLCullModeNone];
        }
    } else {   // Bed3D::render_default: DEFAULT_MODEL_COLOR (_DARK) a darker tone (depth written, as above)
        const float k = 0.8f;
        flat(bed_fill, bed_fill_count, MTLPrimitiveTypeTriangle,
             dark ? simd_make_float4(0.255f * k, 0.255f * k, 0.283f * k, 1.f) : simd_make_float4(0.3255f * k, 0.337f * k, 0.337f * k, 1.f));
    }
    [enc setDepthStencilState:depth_off];
    // textured quads on the bed plane: x0, y0, x1, y1 at z, the image's top row at y1
    auto tex_quad = [&](id<MTLTexture> t, float x0, float y0, float x1, float y1, float z) {
        if (!t) return;
        const float q[] = {x0, y0, z, 0, 1, x1, y0, z, 1, 1, x1, y1, z, 1, 0, x0, y0, z, 0, 1, x1, y1, z, 1, 0, x0, y1, z, 0, 0};
        [enc setRenderPipelineState:tex_pso];
        [enc setVertexBytes:q length:sizeof q atIndex:0];
        [enc setFragmentTexture:t atIndex:0];
        [enc setFragmentSamplerState:sampler atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    };
    // PartPlate::render: the logo only on the selected plate (m_selected)
    if (bed_texture && !bottom && bed_shape.size() >= 3 && current_plate >= 0 && current_plate < int(plate_origins.size()))
        for (size_t pi = size_t(current_plate); pi == size_t(current_plate); ++pi) {
            const Vec3d &o = plate_origins[pi];
            tex_quad(bed_texture, float(bbox.min.x() + o.x()), float(bbox.min.y() + o.y()), float(bbox.max.x() + o.x()), float(bbox.max.y() + o.y()), -0.02f);
        }
    // the bed exclusions: PartPlate's colours, the current plate's "selected", the others' "unselected"
    if (!bottom) {
        flat(excl_cur, excl_cur_count, MTLPrimitiveTypeTriangle, simd_make_float4(.9f, .86f, .82f, .7f));
        // focus mode (_hides_inactive_plates): the other plates' exclusions go with their plates (IP.4)
        if (!focus) flat(excl_other, excl_other_count, MTLPrimitiveTypeTriangle, simd_make_float4(.6f, .6f, .6f, .3f));
        flat(vol_floor_cur, vol_floor_cur_count, MTLPrimitiveTypeTriangle, simd_make_float4(.86f, .86f, .86f, .70f));
        if (!focus) flat(vol_floor_other, vol_floor_other_count, MTLPrimitiveTypeTriangle, simd_make_float4(.6f, .6f, .6f, .3f));
        flat(vol_ribbon, vol_ribbon_count, MTLPrimitiveTypeTriangle, simd_make_float4(.6f, .6f, .6f, .7f));
        if (!focus) flat(vol_ribbon_other, vol_ribbon_other_count, MTLPrimitiveTypeTriangle, simd_make_float4(.6f, .6f, .6f, .7f));
    }
    if (vol_prisms && !preview && !bottom) {   // render_exclusion_volume_previews: the prisms, translucent grey, no depth writes
        [enc setCullMode:MTLCullModeNone];
        [enc setDepthStencilState:depth_read];
        flat(vol_prisms, vol_prisms_count, MTLPrimitiveTypeTriangle, simd_make_float4(.52f, .52f, .52f, .38f));
        [enc setDepthStencilState:depth_off];
    }
    // PartPlate::render_grid: LINE_TOP_SEL_COLOR on the current plate, LINE_TOP_COLOR on the others, LINE_BOTTOM_COLOR from below
    const simd_float4 line_sel = dark ? simd_make_float4(0.298f, 0.298f, 0.3333f, 1.f) : simd_make_float4(0.5294f, 0.5451f, 0.5333f, 1.f);
    const simd_float4 line_top = dark ? simd_make_float4(0.431f, 0.431f, 0.463f, 1.f) : simd_make_float4(0.89f, 0.89f, 0.89f, 1.f);
    if (vp.m_show_gridlines) {   // GUI_App::show_plate_gridlines: Bed_2D's thin lines (Metal's are one pixel wide: lighter), then the bold ones
        auto grid = [&](id<MTLBuffer> thin, NSUInteger thin_n, id<MTLBuffer> bold, NSUInteger bold_n, simd_float4 c) {
            if (bottom) c = simd_make_float4(0.8f, 0.8f, 0.8f, 0.4f);
            flat(thin, thin_n, MTLPrimitiveTypeLine, simd_make_float4(c.x, c.y, c.z, c.w * 0.6f));
            flat(bold, bold_n, MTLPrimitiveTypeLine, c);
        };
        if (!focus) grid(bed_grid_other, bed_grid_other_count, bed_grid_bold_other, bed_grid_bold_other_count, line_top);
        grid(bed_grid, bed_grid_count, bed_grid_bold, bed_grid_bold_count, line_sel);
    }
    if (!focus) flat(bed_outline, bed_outline_count, MTLPrimitiveTypeLine, line_top);
    flat(bed_outline_current, bed_outline_current_count, MTLPrimitiveTypeLine, line_sel);
    // PartPlate::render_icons: delete, orient, arrange, lock, plate settings, move to front, in their slots right of each
    // plate (Viewport::plate_icon_rect, where picking finds them); the lock and settings icons show their state, a
    // pressed icon its hover form, dark mode its dark form
    if (!preview && bed_shape.size() >= 3 && !Plater::get().assemble_view)
        for (size_t pi = 0; pi < plate_origins.size(); ++pi) {
            if (focus && int(pi) != current_plate) continue;
            const Vec3d &o = plate_origins[pi];
            const bool dual = vp.plates_have_grouping();
            for (int k : {0, 1, 2, 3, 4, 5, Viewport::PLATE_ICON_GROUPING}) {
                if (k == Viewport::PLATE_ICON_GROUPING && !dual) continue;
                std::string name = Viewport::plate_icon(k);
                if (k == 3) name = pi < plate_locked.size() && plate_locked[pi] ? "plate_locked" : "plate_unlocked";
                if (k == 4 && pi < plate_settings.size() && plate_settings[pi]) name = "plate_settings_changed";
                if (vp.m_pressed_icon == std::make_pair(int(pi), k) || hover_icon == int(pi) * 16 + k) name += "_hover";   // IP.4
                if (dark) name += "_dark";
                const BoundingBoxf r = Viewport::plate_icon_rect(bbox, k, dual);
                tex_quad(icon(name), float(r.min.x() + o.x()), float(r.min.y() + o.y()), float(r.max.x() + o.x()), float(r.max.y() + o.y()), -0.01f);
            }
            // PartPlate::render_plate_name_texture above the plate's top-left corner, the edit icon after it
            if (pi < plate_names.size()) {
                const auto [tex, aspect] = name_texture(plate_names[pi]);
                const BoundingBoxf n = Viewport::plate_name_rect(bbox, aspect), e = Viewport::plate_name_edit_rect(bbox, aspect);
                tex_quad(tex, float(n.min.x() + o.x()), float(n.min.y() + o.y()), float(n.max.x() + o.x()), float(n.max.y() + o.y()), -0.01f);
                const bool edit_hover = hover_icon == int(pi) * 16 + 7;   // IP.4: the pointer over the name
                tex_quad(icon(std::string("plate_name_edit") + (edit_hover ? "_hover" : "") + (dark ? "_dark" : "")), float(e.min.x() + o.x()), float(e.min.y() + o.y()),
                         float(e.max.x() + o.x()), float(e.max.y() + o.y()), -0.01f);
                if (tex) vp.set_plate_name_aspect(pi, aspect);
            }
            // PartPlate::render_only_numbers: "01", "02"... (m_idx_textures: the bold font, #f2754e on clear) at the bottom-right
            if (pi < 36) {   // MAX_PLATE_COUNT
                char num[8];
                snprintf(num, sizeof num, "%02d", int(pi) + 1);
                const BoundingBoxf r = Viewport::plate_number_rect(bbox);
                tex_quad(name_texture(num).first, float(r.min.x() + o.x()), float(r.min.y() + o.y()), float(r.max.x() + o.x()), float(r.max.y() + o.y()), -0.01f);
            }
        }
    // Bed3D::Axes::render: flat cylinders 0.1 x the bed's size long from the origin (the current plate's in focus mode)
    if (vp.m_show_axes && bed_shape.size() >= 3) {
        const float len = 0.1f * float(std::max(bbox.size().x(), bbox.size().y()));
        if (len != axes_len) {
            axes_len = len;
            axes_tris.clear();
            const indexed_triangle_set cyl = its_make_cylinder(len / 75.f, len, 2. * PI / 16.);
            for (const Vec3i32 &f : cyl.indices)
                for (int k = 0; k < 3; ++k) { const Vec3f &v = cyl.vertices[f[k]]; axes_tris.insert(axes_tris.end(), {v.x(), v.y(), v.z()}); }
        }
        const Vec3d at = focus && current_plate < int(plate_origins.size()) ? plate_origins[current_plate] : Vec3d::Zero();
        const Vec3d origin(at.x(), at.y(), -0.04);
        const std::pair<Transform3d, simd_float4> axes[3] = {
            {Geometry::assemble_transform(origin, {0.0, 0.5 * PI, 0.0}), simd_make_float4(0.75f, 0.f, 0.f, 1.f)},
            {Geometry::assemble_transform(origin, {-0.5 * PI, 0.0, 0.0}), simd_make_float4(0.f, 0.75f, 0.f, 1.f)},
            {Geometry::assemble_transform(origin), simd_make_float4(0.f, 0.f, 0.75f, 1.f)}};
        [enc setDepthStencilState:depth_write];
        [enc setRenderPipelineState:flat_pso];
        for (const auto &[t, c] : axes) {
            DrawUniforms du{};
            du.model = to_simd(t.matrix().cast<float>());
            du.color = c;
            id<MTLBuffer> b = [device newBufferWithBytes:axes_tris.data() length:axes_tris.size() * sizeof(float) options:MTLResourceStorageModeShared];
            [enc setVertexBuffer:b offset:0 atIndex:0];
            [enc setVertexBytes:&du length:sizeof du atIndex:2];
            [enc setFragmentBytes:&du length:sizeof du atIndex:2];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:axes_tris.size() / 3];
        }
    }
    // PartPlate::render_height_limit (the current plate, HEIGHT_LIMIT_BOTH): posts at the plate's corners up to the rod
    // height and a loop there (HEIGHT_LIMIT_BOTTOM_COLOR), then posts on to the lid height and a loop there
    // (HEIGHT_LIMIT_TOP_COLOR), when the print sequence makes them matter
    if (!preview && bed_shape.size() >= 3 && current_plate >= 0 && current_plate < int(plate_origins.size())) {
        const PlateValidation hv = plate_validation_copy();
        if (hv.height_limits && hv.plate == current_plate) {
            const Vec3d &o = plate_origins[current_plate];
            const float rod = float(hv.height_to_rod), lid = float(hv.height_to_lid);
            std::vector<float> lower, upper;
            for (size_t i = 0; i < bed_shape.size(); ++i) {
                const Vec2d &a = bed_shape[i], &b = bed_shape[(i + 1) % bed_shape.size()];
                const float ax = float(a.x() + o.x()), ay = float(a.y() + o.y()), bx = float(b.x() + o.x()), by = float(b.y() + o.y());
                lower.insert(lower.end(), {ax, ay, 0.02f, ax, ay, rod, ax, ay, rod, bx, by, rod});
                upper.insert(upper.end(), {ax, ay, rod, ax, ay, lid, ax, ay, lid, bx, by, lid});
            }
            [enc setRenderPipelineState:flat_pso];
            [enc setDepthStencilState:depth_read];
            for (const auto &[v, c] : {std::make_pair(&lower, simd_make_float4(0.4f, 0.4f, 1.f, 1.f)), std::make_pair(&upper, simd_make_float4(0.6f, 0.6f, 1.f, 1.f))}) {
                DrawUniforms du{};
                du.model = matrix_identity_float4x4;
                du.color = c;
                id<MTLBuffer> b = [device newBufferWithBytes:v->data() length:v->size() * sizeof(float) options:MTLResourceStorageModeShared];   // a round bed has many corners
                [enc setVertexBuffer:b offset:0 atIndex:0];
                [enc setVertexBytes:&du length:sizeof du atIndex:2];
                [enc setFragmentBytes:&du length:sizeof du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:v->size() / 3];
            }
            [enc setDepthStencilState:depth_write];
        }
    }
    // Bed3D::render_gravity_arrow: on a tilted bed, a yellow line 0.6 x the axes' length along the tilted "up" from the
    // axes' origin (drawn whether or not the axes are)
    if (bed_shape.size() >= 3 && !gravity_up.isApprox(Vec3d::UnitZ())) {
        const float len = 0.6f * 0.1f * float(std::max(bbox.size().x(), bbox.size().y()));
        if (len != gravity_len) {
            gravity_len = len;
            gravity_tris.clear();
            const indexed_triangle_set cyl = its_make_cylinder(len / 75.f, len, 2. * PI / 16.);
            for (const Vec3i32 &f : cyl.indices)
                for (int k = 0; k < 3; ++k) { const Vec3f &v = cyl.vertices[f[k]]; gravity_tris.insert(gravity_tris.end(), {v.x(), v.y(), v.z()}); }
        }
        const Vec3d at = focus && current_plate < int(plate_origins.size()) ? plate_origins[current_plate] : Vec3d::Zero();
        Transform3d t = Geometry::translation_transform(Vec3d(at.x(), at.y(), -0.04));
        const double dot = Vec3d::UnitZ().dot(gravity_up);
        if (dot < -0.9999) t = t * Transform3d(Eigen::AngleAxisd(PI, Vec3d::UnitX()));
        else if (dot < 0.9999) t = t * Transform3d(Eigen::AngleAxisd(std::acos(std::clamp(dot, -1.0, 1.0)), Vec3d::UnitZ().cross(gravity_up).normalized()));
        DrawUniforms du{};
        du.model = to_simd(t.matrix().cast<float>());
        du.color = simd_make_float4(1.f, 0.85f, 0.f, 1.f);
        [enc setDepthStencilState:depth_write];
        [enc setRenderPipelineState:flat_pso];
        [enc setVertexBytes:gravity_tris.data() length:gravity_tris.size() * sizeof(float) atIndex:0];
        [enc setVertexBytes:&du length:sizeof du atIndex:2];
        [enc setFragmentBytes:&du length:sizeof du atIndex:2];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:gravity_tris.size() / 3];
    }
    // _render_shadows after the bed and plates: the unified plate shadow over the shown plates, blended, depth tested
    // without depth writes, pulled a little off the bed (Realistic::draw_plate_shadow)
    if (shadows && !plate_mask.empty() && plate_shadow_pso) {
        [enc setRenderPipelineState:plate_shadow_pso];
        [enc setCullMode:MTLCullModeNone];
        [enc setDepthStencilState:depth_read];
        [enc setDepthBias:-1.f slopeScale:-1.f clamp:0.f];
        [enc setVertexBytes:plate_mask.data() length:plate_mask.size() * sizeof(float) atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:plate_mask.size() / 3];
        [enc setDepthBias:0.f slopeScale:0.f clamp:0.f];
    }
    }   // !assemble_view
    [enc setDepthStencilState:depth_write];

    auto resume = [&]() {   // a new pass that goes on with the frame
        MTLRenderPassDescriptor *p3 = [pass copy];
        p3.colorAttachments[0].loadAction = MTLLoadActionLoad;
        p3.depthAttachment.loadAction = MTLLoadActionLoad;
        enc = [cmd renderCommandEncoderWithDescriptor:p3];
        [enc setViewport:(MTLViewport){0, 0, double(w), double(h), 0, 1}];
        [enc setVertexBuffer:fb offset:0 atIndex:1];
        [enc setFragmentBuffer:fb offset:0 atIndex:1];
        [enc setFragmentTexture:shadows ? shadow_map : shadow_dummy atIndex:4];
        [enc setDepthStencilState:depth_write];
    };
    // _render_ssao_pass: ends the scene's pass, composites the scene with its occlusion into the target (a colour-only
    // pass: the depth is read), then reopens the target with the scene's depth for what is drawn over it. Before the
    // gizmos (some clear the depth, as on the desktop, where that leaves the scene without its occlusion), after the
    // objects, outline and selection; GLES Realistic::end_scene's place.
    auto apply_ssao = [&]() {
        if (!ssao) return;
        ssao = false;
        [enc endEncoding];
        MTLRenderPassDescriptor *cp = [MTLRenderPassDescriptor renderPassDescriptor];
        cp.colorAttachments[0].texture = target;
        cp.colorAttachments[0].loadAction = MTLLoadActionDontCare;   // the triangle covers every pixel
        cp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> ce = [cmd renderCommandEncoderWithDescriptor:cp];
        struct { simd_float4x4 inv_projection; simd_float4 up_view; simd_float2 inv_tex_size; float z_far, pad; } su;
        su.inv_projection = to_simd(Eigen::Matrix4f(proj.inverse()));
        const Eigen::Vector3f up = (view.block<3, 3>(0, 0) * Eigen::Vector3f::UnitZ()).normalized();
        su.up_view = simd_make_float4(up.x(), up.y(), up.z(), 0.f);
        su.inv_tex_size = simd_make_float2(1.f / float(target.width), 1.f / float(target.height));
        su.z_far = float(cam.frustrum().far_z);   // Camera::get_far_z: sets the occlusion radius
        su.pad = 0.f;
        [ce setRenderPipelineState:ssao_pso];
        [ce setFragmentBytes:&su length:sizeof su atIndex:0];
        [ce setFragmentTexture:ssao_color atIndex:0];
        [ce setFragmentTexture:depth atIndex:1];
        [ce drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [ce endEncoding];
        pass.colorAttachments[0].texture = target;   // the later passes (the gizmos') draw on the target
        resume();
    };

    bool more = false;
    if (preview) {
        if (segments && segment_count) {
            const bool cut = pu.clip.x != 0 || pu.clip.y != 0 || pu.clip.z != 0;   // the section view
            auto set_paths = [&]() {
                [enc setRenderPipelineState:culled ? (cut ? path_visible_cut_pso : path_visible_pso) : (cut ? path_cut_pso : path_pso)];
                [enc setCullMode:MTLCullModeNone];   // the diamond's winding turns with the side the camera sees
                [enc setVertexBuffer:segments offset:0 atIndex:0];
                [enc setFragmentBuffer:segments offset:0 atIndex:0];
                [enc setVertexBytes:&pu length:sizeof pu atIndex:3];
                [enc setFragmentBytes:&pu length:sizeof pu atIndex:3];
            };
            set_paths();
            if (culled) {
                const uint32_t top = draw_known_paths(enc, pu);
                [enc endEncoding];
                cull_paths(cmd, fb, pu, top);
                pass.depthAttachment.storeAction = ssao ? MTLStoreActionStore : MTLStoreActionDontCare;
                resume();
                set_paths();
                [enc setVertexBuffer:path_fresh offset:0 atIndex:4];
                [enc setVertexBuffer:path_fresh_args offset:0 atIndex:5];
                [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexType:MTLIndexTypeUInt16 indexBuffer:path_indices indexBufferOffset:0
                            indirectBuffer:path_fresh_args indirectBufferOffset:0];
            } else
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:24 instanceCount:segment_count];   // VG_INDICES
        }
        draw_options(enc, pu);
    } else {
        std::vector<RenderVolume> vols;
        unsigned revision;
        {
            std::lock_guard<std::mutex> l(vp.m_scene_mutex);
            vols = vp.m_volumes;
            revision = vp.m_volumes_revision;
        }
        const Transform3d gizmo = vp.m_gizmo_drag ? Gizmos::get().drag_transform() : Transform3d::Identity();
        // GLCanvas3D::_is_xray_view_active: X-ray replaces the shaded pass; Show wireframe draws the triangle edges
        // (not under a painting gizmo, as GLES draw_volumes)
        const int painted = Painter::get().object();
        // T63: Variable layer height draws the object's parts in the profile's stripes (GLCanvas3D::LayersEditing::render_volumes)
        LayersEditing::MetalFrame layers;
        LayersUniforms            layers_u{};
        if (LayersEditing::get().metal_frame(layers, layers_held)) {
            if (!layers.pixels.empty()) {
                MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                              width:layers.width height:layers.height mipmapped:YES];
                td.mipmapLevelCount = 2;   // two levels of detail: the stripes and their average (GL_TEXTURE_MAX_LEVEL 1)
                td.usage = MTLTextureUsageShaderRead;
                layers_tex = [device newTextureWithDescriptor:td];   // a new one: a frame in flight may still read the old
                const size_t half_w = layers.width / 2, half_h = layers.height / 2, level0 = size_t(layers.width) * layers.height * 4;
                [layers_tex replaceRegion:MTLRegionMake2D(0, 0, layers.width, layers.height) mipmapLevel:0 withBytes:layers.pixels.data()
                              bytesPerRow:NSUInteger(layers.width) * 4];
                if (layers.pixels.size() >= level0 + half_w * half_h * 4)
                    [layers_tex replaceRegion:MTLRegionMake2D(0, 0, half_w, half_h) mipmapLevel:1 withBytes:layers.pixels.data() + level0
                                  bytesPerRow:half_w * 4];
                layers_held = layers.texture;
            }
            layers_u.z_to_texture_row            = layers.z_to_texture_row;
            layers_u.z_texture_row_to_normalized = layers.z_texture_row_to_normalized;
            layers_u.z_cursor                    = layers.z_cursor;
            layers_u.z_cursor_band_width         = layers.z_cursor_band_width;
        }
        const bool xray = vp.m_show_xray && xray_pso && painted < 0 && layers.object < 0;
        const bool wire = vp.m_show_wireframe && wire_pso && !xray;
        const bool edges = vp.m_show_wireframe && !wire_pso && edge_pso && !xray;   // no barycentrics: a line pass
        // _render_objects: "phong" in the realistic view with Phong shading (Prepare, Assemble; Preview by its opt-in)
        // ("gouraud" with the shadow map when Phong is off)
        id<MTLRenderPipelineState> shaded_pso = !rv.enabled(preview) ? mesh_pso : rv.phong() && phong_pso ? phong_pso : shadows ? mesh_shadow_pso : mesh_pso;
        [enc setRenderPipelineState:xray ? xray_pso : wire ? wire_pso : shaded_pso];
        [enc setCullMode:xray ? MTLCullModeNone : MTLCullModeBack];
        if (xray) [enc setDepthStencilState:depth_read];
        [enc setFrontFacingWinding:MTLWindingCounterClockwise];
        // focus mode (GLCanvas3D::_update_inactive_plates_visibility): the objects off the current plate are hidden
        const BoundingBoxf3 focus_box = vp.m_current_plate_box;
        const bool focus_objects = vp.m_focus_mode;
        // GLCanvas3D::_get_volumes_clipping_plane (the section view) and GLGizmoCut3D's part colours
        Vec3d cut_n;
        double cut_d;
        const bool cut_on = vp.clipping_plane(cut_n, cut_d);
        const bool groove = Gizmos::get().cut_plane().groove;   // CUT_PLANE_DEF_COLOR for both parts in the dovetail mode
        const simd_float4 clip_color1 = groove ? simd_make_float4(0.9f, 0.9f, 0.9f, 0.5f) : simd_make_float4(0.f, 1.f, 1.f, 1.f);
        const simd_float4 clip_color2 = groove ? simd_make_float4(0.9f, 0.9f, 0.9f, 0.5f) : simd_make_float4(1.f, 0.f, 1.f, 1.f);
        struct OutlineItem { id<MTLBuffer> b; NSUInteger count; DrawUniforms du; bool mirrored; };
        std::vector<OutlineItem> outlined;
        std::vector<RenderVolume> shown = vols;   // InstancesHider: an open painting, ears, boolean or cut tool shows its instance only
        const bool tool_hides = !preview && Viewport::hide_for_tool(shown);
        for (const RenderVolume &r : shown) {
            if (!r.mesh) continue;   // the prime tower too (GLVolumeCollection draws it; pick() already finds it)
            if (r.obj == painted && r.model_part) continue;              // drawn by the painter in its state colours
            if (Simplify::get().hides(r.obj, r.inst, r.vol)) continue;   // the simplify preview replaces it (T12)
            if (Gizmos::get().cut_parts_hide(r.obj)) continue;           // the cut's part selection replaces it
            if (focus_objects && !r.selected && !r.wipe_tower &&
                !(r.bbox.max.x() >= focus_box.min.x() && r.bbox.min.x() <= focus_box.max.x() && r.bbox.max.y() >= focus_box.min.y() &&
                  r.bbox.min.y() <= focus_box.max.y()))
                continue;
            NSUInteger count = 0;
            id<MTLBuffer> b = mesh_buffer(r.mesh, count);
            if (!b) continue;
            const Eigen::Matrix4f model = vp.drawn_matrix(r, revision, gizmo).matrix().cast<float>();
            const Eigen::Matrix4f vm = view * model;
            const Eigen::Matrix3f nm = vm.block<3, 3>(0, 0).inverse().transpose();
            DrawUniforms du{};
            du.model = to_simd(model);
            du.view_model = to_simd(vm);
            for (int c = 0; c < 3; ++c) du.normal_matrix.columns[c] = simd_make_float3(nm(0, c), nm(1, c), nm(2, c));
            du.color = volume_color(r, r.obj == hover_obj && (hover_inst < 0 || r.inst == hover_inst));
            // Show overhang (GLCanvas3D's slope detection on the model parts)
            du.slope = simd_make_float4(vp.m_show_overhang && r.model_part ? 1.f : 0.f, vp.m_overhang_normal_z.load(), 0.f, 0.f);
            const Eigen::Matrix3f wn = model.block<3, 3>(0, 0).inverse().transpose();
            for (int c = 0; c < 3; ++c) du.world_normal.columns[c] = simd_make_float3(wn(0, c), wn(1, c), wn(2, c));
            // gouraud.vs/.fs: a gizmo's clipper or the section view, the cut's part colours, the part outside the plate darker
            float cp[4];
            du.clip_plane = simd_make_float4(0.f, 0.f, 1.f, FLT_MAX);   // ClippingPlane::ClipsNothing
            if (Gizmos::get().clip(r.obj, cp)) du.clip_plane = simd_make_float4(cp[0], cp[1], cp[2], cp[3]);
            else if (cut_on) du.clip_plane = simd_make_float4(float(-cut_n.x()), float(-cut_n.y()), float(-cut_n.z()), float(cut_d));
            if (Gizmos::get().color_clip(r.obj, cp)) {
                du.color_clip = simd_make_float4(cp[0], cp[1], cp[2], cp[3]);
                du.clip_color1 = clip_color1;
                du.clip_color2 = clip_color2;
                du.print_z.w = 1.f;
            }
            if (r.outside) {   // partly_inside: print_volume.type 0 (rectangle)
                du.print_xy = simd_make_float4(r.print_volume[0], r.print_volume[1], r.print_volume[2], r.print_volume[3]);
                du.print_z = simd_make_float4(r.print_volume[4], r.print_volume[5], 1.f, du.print_z.w);
            }
            // a mirrored volume turns its triangles round (glFrontFace(GL_CW) in GLVolume::render)
            const bool mirrored = model.block<3, 3>(0, 0).determinant() < 0;
            [enc setFrontFacingWinding:mirrored ? MTLWindingClockwise : MTLWindingCounterClockwise];
            if (outline && r.selected && !r.wipe_tower) outlined.push_back({b, count, du, mirrored});
            [enc setVertexBuffer:b offset:0 atIndex:0];
            [enc setVertexBytes:&du length:sizeof du atIndex:2];
            [enc setFragmentBytes:&du length:sizeof du atIndex:2];
            if (r.obj == layers.object && r.model_part && layers_tex) {   // T63
                [enc setRenderPipelineState:layers_pso];
                [enc setFragmentBytes:&layers_u length:sizeof layers_u atIndex:3];
                [enc setFragmentTexture:layers_tex atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
                [enc setRenderPipelineState:shaded_pso];
                continue;
            }
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
            if (edges) {   // the triangle edges over the shaded surface, pulled towards the eye so they win the depth test
                [enc setRenderPipelineState:edge_pso];
                [enc setTriangleFillMode:MTLTriangleFillModeLines];
                [enc setDepthBias:-1.f slopeScale:-1.f clamp:0.f];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
                [enc setTriangleFillMode:MTLTriangleFillModeFill];
                [enc setDepthBias:0.f slopeScale:0.f clamp:0.f];
                [enc setRenderPipelineState:shaded_pso];
            }
        }
        if (xray) [enc setDepthStencilState:depth_write];
        [enc setFrontFacingWinding:MTLWindingCounterClockwise];
        // render_exclusion_volume_intersections: the object parts inside a keep-out region, translucent red
        if (vol_hits && vol_hits_count) {
            DrawUniforms du{};
            du.model = matrix_identity_float4x4;
            du.color = simd_make_float4(.68f, .02f, .02f, .58f);
            [enc setRenderPipelineState:flat_pso];
            [enc setCullMode:MTLCullModeNone];
            [enc setDepthStencilState:depth_read];
            [enc setDepthBias:-1.f slopeScale:-1.f clamp:0.f];
            [enc setVertexBuffer:vol_hits offset:0 atIndex:0];
            [enc setVertexBytes:&du length:sizeof du atIndex:2];
            [enc setFragmentBytes:&du length:sizeof du atIndex:2];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vol_hits_count];
            [enc setDepthBias:0.f slopeScale:0.f clamp:0.f];
            [enc setDepthStencilState:depth_write];
        }
        // _render_section_view_caps: the cut faces in dark grey, where the section view crosses the model parts
        if (!xray) {
            const std::vector<float> &caps = vp.section_caps(vols, revision, gizmo);
            if (!caps.empty()) {
                id<MTLBuffer> cb = [device newBufferWithBytes:caps.data() length:caps.size() * sizeof(float) options:MTLResourceStorageModeShared];
                DrawUniforms du{};
                du.model = matrix_identity_float4x4;
                du.color = simd_make_float4(0.25f, 0.25f, 0.25f, 1.f);
                [enc setRenderPipelineState:flat_pso];
                [enc setCullMode:MTLCullModeNone];
                [enc setDepthStencilState:depth_write];
                [enc setVertexBuffer:cb offset:0 atIndex:0];
                [enc setVertexBytes:&du length:sizeof du atIndex:2];
                [enc setFragmentBytes:&du length:sizeof du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:caps.size() / 3];
            }
        }
        // GLVolume::render_with_outline: the selected volumes' depth alone into a texture, then the volumes again over
        // the scene, keeping the silhouette that texture's depth steps make
        if (!outlined.empty()) {
            if (!outline_depth || outline_depth.width != NSUInteger(w) || outline_depth.height != NSUInteger(h)) {
                MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
                td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                td.storageMode = MTLStorageModePrivate;
                outline_depth = [device newTextureWithDescriptor:td];
            }
            [enc endEncoding];
            MTLRenderPassDescriptor *dp = [MTLRenderPassDescriptor renderPassDescriptor];
            dp.depthAttachment.texture = outline_depth;
            dp.depthAttachment.loadAction = MTLLoadActionClear;
            dp.depthAttachment.clearDepth = 1.0;
            dp.depthAttachment.storeAction = MTLStoreActionStore;
            enc = [cmd renderCommandEncoderWithDescriptor:dp];
            [enc setViewport:(MTLViewport){0, 0, double(w), double(h), 0, 1}];
            [enc setVertexBuffer:fb offset:0 atIndex:1];
            [enc setRenderPipelineState:depth_only_pso];
            [enc setDepthStencilState:depth_write];
            [enc setCullMode:MTLCullModeBack];
            for (const OutlineItem &it : outlined) {
                [enc setFrontFacingWinding:it.mirrored ? MTLWindingClockwise : MTLWindingCounterClockwise];
                [enc setVertexBuffer:it.b offset:0 atIndex:0];
                [enc setVertexBytes:&it.du length:sizeof it.du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:it.count];
            }
            [enc endEncoding];
            MTLRenderPassDescriptor *p2 = [pass copy];
            p2.colorAttachments[0].loadAction = MTLLoadActionLoad;
            p2.depthAttachment.loadAction = MTLLoadActionLoad;
            enc = [cmd renderCommandEncoderWithDescriptor:p2];
            [enc setViewport:(MTLViewport){0, 0, double(w), double(h), 0, 1}];
            [enc setVertexBuffer:fb offset:0 atIndex:1];
            [enc setRenderPipelineState:outline_pso];
            [enc setDepthStencilState:depth_read];
            [enc setCullMode:MTLCullModeBack];
            [enc setDepthBias:-1.f slopeScale:-1.f clamp:0.f];
            const OutlineUniforms ou{simd_make_float2(float(w), float(h)), float(near_z), float(far_z)};
            [enc setFragmentBytes:&ou length:sizeof ou atIndex:3];
            [enc setFragmentTexture:outline_depth atIndex:0];
            for (const OutlineItem &it : outlined) {
                [enc setFrontFacingWinding:it.mirrored ? MTLWindingClockwise : MTLWindingCounterClockwise];
                [enc setVertexBuffer:it.b offset:0 atIndex:0];
                [enc setVertexBytes:&it.du length:sizeof it.du atIndex:2];
                [enc setFragmentBytes:&it.du length:sizeof it.du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:it.count];
            }
            [enc setDepthBias:0.f slopeScale:0.f clamp:0.f];
            [enc setFrontFacingWinding:MTLWindingCounterClockwise];
            [enc setDepthStencilState:depth_write];
        }
        // GLVolumeCollection::render: the sinking contours of the parts partly below the bed, white, depth tested (not in the
        // Assembly view, nor while a painting or cut tool hides the instances)
        if (!preview && !cad && !Plater::get().assemble_view && !Painter::get().active() && Gizmos::get().active() != "cut") {
            const unsigned sink_key = revision + (tool_hides ? 0x80000000u : 0u);   // which objects are shown counts too
            const std::vector<float> &sink = vp.sinking_contours(shown, sink_key);
            if (!sink.empty()) {
                if (sink_rev != sink_key || !sink_buffer) {
                    sink_buffer = [device newBufferWithBytes:sink.data() length:sink.size() * sizeof(float) options:MTLResourceStorageModeShared];
                    sink_rev = sink_key;
                }
                DrawUniforms du{};
                du.model = matrix_identity_float4x4;
                du.color = simd_make_float4(1.f, 1.f, 1.f, 1.f);
                [enc setRenderPipelineState:flat_pso];
                [enc setDepthStencilState:depth_read];
                [enc setCullMode:MTLCullModeNone];
                [enc setVertexBuffer:sink_buffer offset:0 atIndex:0];
                [enc setVertexBytes:&du length:sizeof du atIndex:2];
                [enc setFragmentBytes:&du length:sizeof du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:sink.size() / 3];
                [enc setDepthStencilState:depth_write];
            }
        }
        // GLCanvas3D::_render_sequential_clearance: the by-object clearance (outlines while an object is dragged, the clashing
        // hulls filled at rest), depth tested and blended: the perimeter, the fill, then the height polygons
        if (!preview && !cad && !Plater::get().assemble_view) {
            std::vector<float> fill, lines, heights;
            bool filled = false;
            vp.sequential_clearance(vols, revision, gizmo, fill, lines, heights, filled);
            const simd_float4 edge = filled ? simd_make_float4(0.7f, 0.7f, 1.f, 0.5f) : simd_make_float4(0.75f, 0.75f, 0.75f, 0.75f);
            auto draw = [&](const std::vector<float> &v, MTLPrimitiveType type, simd_float4 c) {
                if (v.empty()) return;
                id<MTLBuffer> b = [device newBufferWithBytes:v.data() length:v.size() * sizeof(float) options:MTLResourceStorageModeShared];
                DrawUniforms du{};
                du.model = matrix_identity_float4x4;
                du.color = c;
                [enc setVertexBuffer:b offset:0 atIndex:0];
                [enc setVertexBytes:&du length:sizeof du atIndex:2];
                [enc setFragmentBytes:&du length:sizeof du atIndex:2];
                [enc drawPrimitives:type vertexStart:0 vertexCount:v.size() / 3];
            };
            if (!lines.empty() || !fill.empty() || !heights.empty()) {
                [enc setRenderPipelineState:flat_pso];
                [enc setDepthStencilState:depth_read];
                [enc setCullMode:MTLCullModeNone];
                draw(lines, MTLPrimitiveTypeLine, edge);
                draw(fill, MTLPrimitiveTypeTriangle, simd_make_float4(0.8f, 0.8f, 1.f, 0.5f));
                draw(heights, MTLPrimitiveTypeTriangle, edge);
                [enc setDepthStencilState:depth_write];
            }
        }
        // GLCanvas3D::_render_selection (no tool open): Selection::render_bounding_box, the corner brackets a fifth of the
        // box long in its reference system, white (yellow in the Assembly view), depth tested; with Auto Drop off an arrow
        // under each bottom corner
        if (!preview && !Gizmos::get().any_open()) {
            Transform3d frame;
            Vec3d half;
            if (Gizmos::get().selection_frame(vols, revision, frame, half)) {
                bool auto_drop = true;
                for (const RenderVolume &r : vols)
                    if (r.selected && !r.wipe_tower && !r.auto_drop) auto_drop = false;
                const Vec3f mn = (-half).cast<float>(), mx = half.cast<float>(), sz = (0.4 * half).cast<float>();
                std::vector<Vec3f> v;
                for (int k = 0; k < 8; ++k) {   // the corners, in the order of render_bounding_box
                    const bool top = k >= 4, px = k % 4 == 1 || k % 4 == 2, py = k % 4 >= 2;
                    const Vec3f c(px ? mx.x() : mn.x(), py ? mx.y() : mn.y(), top ? mx.z() : mn.z());
                    v.insert(v.end(), {c, c + Vec3f(px ? -sz.x() : sz.x(), 0, 0), c, c + Vec3f(0, py ? -sz.y() : sz.y(), 0),
                                       c, c + Vec3f(0, 0, top ? -sz.z() : sz.z())});
                }
                if (!auto_drop) {
                    const float s = Gizmos::get().ui_scale(), head = 2.f * s, gap = 1.f * s, stem = 5.f * s;
                    for (int k = 0; k < 4; ++k) {
                        const bool px = k == 1 || k == 2, py = k >= 2;
                        const Vec3f tip(px ? mx.x() : mn.x(), py ? mx.y() : mn.y(), mn.z() - gap), base = tip - Vec3f(0, 0, stem);
                        v.insert(v.end(), {base, tip, tip, tip + Vec3f(px ? -head : head, 0, -head), tip, tip + Vec3f(0, py ? -head : head, -head)});
                    }
                }
                for (Vec3f &p : v) p = (frame * p.cast<double>()).cast<float>();
                DrawUniforms du{};
                du.model = matrix_identity_float4x4;
                du.color = Plater::get().assemble_view ? simd_make_float4(1.f, 1.f, 0.f, 1.f) : simd_make_float4(1.f, 1.f, 1.f, 1.f);
                [enc setRenderPipelineState:flat_pso];
                [enc setDepthStencilState:depth_read];
                [enc setVertexBytes:v.data() length:v.size() * sizeof(Vec3f) atIndex:0];
                [enc setVertexBytes:&du length:sizeof du atIndex:2];
                [enc setFragmentBytes:&du length:sizeof du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:v.size()];
                [enc setDepthStencilState:depth_write];
            }
        }
        // round 5b (core item 4): the gizmos, Gizmos::render's list played here: Move, Rotate, Scale, Lay on face and
        // the others, over the scene as the desktop's on_render() draws them
        apply_ssao();
        GizmoDrawList gizmo_list;
        // round 6 T12: the tools Viewport::draw_volumes draws before the gizmos, in its order
        if (!cad) {
        Simplify::get().render(view, proj, &gizmo_list);
        render_mesh_boolean(view, proj, &gizmo_list);
        BrimEarsGizmo::get().render(view, proj, &gizmo_list);
        MeasureGizmo::get().render(cam, view, proj, &gizmo_list);
        if (layers.object >= 0 && layers_tex) {   // T63: LayersEditing::render_overlay, the colour bar and the profile on it
            const float *q = layers.bar;
            const float quad[30] = {q[0], q[1], 0, 0, 0, q[2], q[1], 0, 1, 0, q[2], q[3], 0, 1, 1,
                                    q[0], q[1], 0, 0, 0, q[2], q[3], 0, 1, 1, q[0], q[3], 0, 0, 1};
            LayersUniforms bar_u = layers_u;
            bar_u.object_max_z = layers.object_max_z;
            [enc setRenderPipelineState:layers_bar_pso];
            [enc setCullMode:MTLCullModeNone];
            [enc setDepthStencilState:depth_off];
            [enc setVertexBytes:quad length:sizeof quad atIndex:0];
            [enc setVertexBytes:&bar_u length:sizeof bar_u atIndex:3];
            [enc setFragmentBytes:&bar_u length:sizeof bar_u atIndex:3];
            [enc setFragmentTexture:layers_tex atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [enc setDepthStencilState:depth_write];
            LayersEditing::get().metal_profile(gizmo_list);
        }
        Painter::get().render(view, proj, &gizmo_list);   // the painting gizmos and Texture displacement (round 6)
        Gizmos::get().render(vols, revision, cam, view, proj, &gizmo_list);
        }   // !cad
        if (!gizmo_list.items.empty()) enc = draw_gizmos(cmd, pass, enc, fb, gizmo_list, cam, view, proj, w, h);
        // forget meshes the model dropped
        for (auto it = meshes.begin(); it != meshes.end();) it = it->second.mesh.expired() ? meshes.erase(it) : std::next(it);
        for (auto it = td_buffers.begin(); it != td_buffers.end();) it = it->second.of.expired() ? td_buffers.erase(it) : std::next(it);
        for (auto it = td_textures.begin(); it != td_textures.end();) it = it->second.of.expired() ? td_textures.erase(it) : std::next(it);
    }
    apply_ssao();   // Preview: after the toolpaths
    if (preview) {   // T34: GCodeViewer::render's SequentialView::Marker after the toolpaths (Viewport::draw_tool_markers on GLES)
        GizmoDrawList marker_list;
        vp.record_tool_markers(marker_list);
        if (!marker_list.items.empty()) enc = draw_gizmos(cmd, pass, enc, fb, marker_list, cam, view, proj, w, h);
    }
    // GLCanvas3D::CenterOfMass::render: the markers over the scene, seen through the objects (depth test off)
    {
        std::vector<CenterOfMass::Draw> markers;
        CenterOfMass::get().record(cam, preview, markers);
        if (!markers.empty()) {
            [enc setRenderPipelineState:mesh_pso];
            [enc setDepthStencilState:depth_off];
            [enc setCullMode:MTLCullModeBack];
            [enc setFrontFacingWinding:MTLWindingCounterClockwise];
            const Eigen::Matrix4f inv_view = view.inverse();
            for (const CenterOfMass::Draw &m : markers) {
                if (!m.tris || m.tris->size() < 18) continue;
                __strong id<MTLBuffer> &b = marker_buffers[m.tris];
                if (!b || b.length != m.tris->size() * sizeof(float))
                    b = [device newBufferWithBytes:m.tris->data() length:m.tris->size() * sizeof(float) options:MTLResourceStorageModeShared];
                DrawUniforms du{};
                du.view_model = to_simd(m.view_model);
                du.model = to_simd(inv_view * m.view_model);
                for (int c = 0; c < 3; ++c) du.normal_matrix.columns[c] = simd_make_float3(view(0, c), view(1, c), view(2, c));   // view_normal_matrix
                du.color = simd_make_float4(m.color[0], m.color[1], m.color[2], m.color[3]);
                du.slope.z = 0.1f;   // emission_factor
                [enc setVertexBuffer:b offset:0 atIndex:0];
                [enc setVertexBytes:&du length:sizeof du atIndex:2];
                [enc setFragmentBytes:&du length:sizeof du atIndex:2];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:m.tris->size() / 6];
            }
            [enc setDepthStencilState:depth_write];
        }
    }
    // round 6 (GLES Viewport::draw's ImGui frame): the 3D navigator in its corner, the center of mass details and the
    // Assembly view's overlay, drawn from ImGui's draw lists; the navigator turns the camera
    bool overlay_more = false;
    // IP.4: focus mode's plate switcher (its thumbnails first) and the hovered plate icon's tooltip
    std::vector<PlateSwitcherItem> switcher_items;
    if (plate_switcher_shown(int(plate_origins.size()), focus)) {
        update_switcher();
        for (const SwitcherThumb &t : switcher) switcher_items.push_back({t.tex ? (__bridge void *) t.tex : nullptr, t.empty, t.name});
    }
    {
        Camera c = cam;
        bool ortho = false, persp = false;
        const float ui = Gizmos::get().ui_scale();
        const bool imgui_more = ImGuiOverlay::get().frame(cam.width, cam.height, ui, [&] {
            if (vp.m_show_navigator) overlay_more |= navigator_content(c, dark, ui, ortho, persp);
            if (cad) {   // the bed, the sketch tool's lines and handles, its labels; the last list while the engine works
                std::unique_lock<std::recursive_mutex> lock(Core::get().mutex, std::try_to_lock);
                if (lock.owns_lock()) {
                    cad_list.items.clear();
                    cad_view::render(cad_list);
                } else
                    overlay_more = true;
                return;
            }
            CenterOfMass::get().render_details(c, preview);
            if (Plater::get().assemble_view) render_assemble_overlay(c, dark);
            selection_rectangle_content(cam.width, cam.height);
            if (!switcher_items.empty()) overlay_more |= plate_switcher_content(switcher_items, current_plate, dark, vp.m_show_navigator);
            if (hover_icon >= 0 && !preview && !Plater::get().assemble_view)
                plate_icon_tooltip(hover_icon & 15, size_t(hover_icon >> 4) < plate_locked.size() && plate_locked[hover_icon >> 4]);
            // GLCanvas3D::Labels::render (Show Labels): each name in a semi-transparent box at its object's centre, the
            // selected ones outlined; the last list while the engine holds its lock
            {
                std::unique_lock<std::recursive_mutex> lock(Core::get().mutex, std::try_to_lock);
                if (lock.owns_lock()) labels = vp.object_labels(c);
            }
            if (vp.m_show_labels && !preview)
                for (const Viewport::ObjectLabel &l : labels) {
                    ImGui::SetNextWindowPos(ImVec2(float(l.at.x()), float(l.at.y())), ImGuiCond_Always, ImVec2(0.5f, 0.5f));
                    ImGui::SetNextWindowBgAlpha(0.5f);
                    // the selected one framed 3 px orange, the others 1.5 px grey (Labels::render's border)
                    ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, (l.selected ? 3.f : 1.5f) * ui);
                    ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, 0.f);
                    ImGui::PushStyleColor(ImGuiCol_Border, l.selected ? ImVec4(0.757f, 0.404f, 0.216f, 1.f) : ImVec4(0.75f, 0.75f, 0.75f, 1.f));
                    const std::string id = l.text + "##label" + std::to_string(l.obj) + "_" + std::to_string(l.inst);
                    ImGui::Begin(id.c_str(), nullptr, ImGuiWindowFlags_NoMouseInputs | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoDecoration |
                                                          ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoSavedSettings |
                                                          ImGuiWindowFlags_NoFocusOnAppearing | ImGuiWindowFlags_NoNav);
                    const float win_w = ImGui::GetWindowWidth();
                    ImGui::AlignTextToFramePadding();
                    ImGui::TextUnformatted(l.text.c_str());
                    if (!l.order.empty()) {   // the print order, centred under a separator
                        ImGui::Separator();
                        ImGui::SetCursorPosX(0.5f * (win_w - ImGui::CalcTextSize(l.order.c_str()).x));
                        ImGui::AlignTextToFramePadding();
                        ImGui::TextUnformatted(l.order.c_str());
                    }
                    ImGui::End();
                    ImGui::PopStyleColor();
                    ImGui::PopStyleVar(2);
                }
        }, [&](ImDrawData *dd) {
            if (cad && !cad_list.items.empty()) enc = draw_gizmos(cmd, pass, enc, fb, cad_list, cam, view, proj, w, h);
            draw_imgui(enc, dd, w, h);
        });
        overlay_more |= imgui_more;   // with the navigator's request from inside the frame, not over it (GLES: animate |=)
        assemble_note_frame(overlay_more);   // Assemble.cpp: logs the frame requests after a touch in the Assembly view
        if (c.azimuth != cam.azimuth || c.elevation != cam.elevation || c.roll != cam.roll || ortho || persp) {
            std::lock_guard<std::mutex> l(vp.m_cam_mutex);
            vp.win().cam.azimuth = c.azimuth;
            vp.win().cam.elevation = c.elevation;
            vp.win().cam.roll = c.roll;
            if (ortho) vp.auto_type(true);
            else if (persp) vp.auto_type(false);
            overlay_more = true;   // the scene follows the new camera next frame
        }
    }
    [enc endEncoding];
    // another frame when the engine held the lock (the scene or bed could not be read) or a result is loading
    if (!preview && LayersEditing::get().tick()) overlay_more = true;   // T63: a held touch keeps changing the layers
    more = overlay_more || (culled && path_unsettled) || vp.m_bed_stale || vp.win().zoom_to_bed.load() || Plater::get().revision.load() != vp.m_revision.load() ||
           (cad_view::open() ? cad_view::revision() : 0) != vp.m_cad_revision.load() || (preview && Preview::get().pending());
    return more || benchmark;
}

// T64: Painter::draw_shader_mesh for Metal: Texture displacement's mesh with its shader, uniforms and textures
void MetalRenderer::Impl::draw_texdisp(id<MTLRenderCommandEncoder> enc, const GizmoDrawList::Item &it, const Eigen::Matrix4f &view)
{
    if (!it.shader || !it.shader->data || it.shader->data->size() < 24) return;
    const GizmoDrawList::ShaderDraw &sd = *it.shader;
    id<MTLRenderPipelineState> pso = sd.shader == "texture_displacement_shaded" ? td_shaded_pso : sd.shader == "texture_displacement_uvcheck" ? td_uvcheck_pso
                                   : sd.shader == "flat" ? td_flat_pso : nil;
    if (!pso) return;
    auto &vb = td_buffers[sd.data.get()];
    if (vb.of.lock() != sd.data)
        vb = {sd.data, [device newBufferWithBytes:sd.data->data() length:sd.data->size() * sizeof(float) options:MTLResourceStorageModeShared]};
    auto f = [&](const std::string &name, size_t i = 0, float def = 0.f) {
        auto u = sd.uniforms.find(name);
        return u != sd.uniforms.end() && i < u->second.size() ? u->second[i] : def;
    };
    auto on = [&](const char *name) { return f(name) != 0.f ? 1 : 0; };
    const Eigen::Matrix4f model = it.matrix.matrix().cast<float>(), eye = view.inverse();
    TexDispUniforms tu{};
    tu.world = to_simd(model);
    tu.view_model = to_simd(Eigen::Matrix4f(view * model));
    for (int c = 0; c < 3; ++c) tu.view_normal.columns[c] = simd_make_float3(view(0, c), view(1, c), view(2, c));
    tu.color = simd_make_float4(f("uniform_color", 0, 1.f), f("uniform_color", 1, 1.f), f("uniform_color", 2, 1.f), f("uniform_color", 3, 1.f));
    tu.clip_plane = simd_make_float4(it.clip[0], it.clip[1], it.clip[2], it.clip[3]);
    tu.place = simd_make_float4(f("tiling_scale"), f("tex_aspect"), f("rotation_rad"), f("depth_mm"));
    tu.uv = simd_make_float4(f("uv_offset"), f("uv_offset", 1), f("height_tex_texel"), f("height_tex_texel", 1));
    const Vec3f anchor(f("tex_anchor"), f("tex_anchor", 1), f("tex_anchor", 2));
    tu.anchor = simd_make_float4(anchor.x(), anchor.y(), anchor.z(), f("midlevel"));
    tu.eye = simd_make_float4(eye(0, 3) - anchor.x(), eye(1, 3) - anchor.y(), eye(2, 3) - anchor.z(), f("prefer_pure_de"));
    tu.patch_center = simd_make_float4(f("patch_center"), f("patch_center", 1), f("patch_center", 2), f("checker_freq"));
    tu.patch_axis = simd_make_float4(f("patch_axis"), f("patch_axis", 1), f("patch_axis", 2), 0.f);
    tu.island_lin = simd_make_float4(f("island_delta_lin"), f("island_delta_lin", 1), f("island_delta_lin", 2), f("island_delta_lin", 3));
    tu.island_tr = simd_make_float4(f("island_delta_tr"), f("island_delta_tr", 1), 0.f, 0.f);
    tu.flags = simd_make_int4(on("use_vertex_uv"), on("invert"), on("volume_mirrored"), int(f("projection_mode")));
    tu.palette = simd_make_int4(std::min(64, int(f("palette_count"))), on("has_color_tex"), on("pure_only"), int(f("mode")));
    for (int i = 0; i < tu.palette.x; ++i) {
        const std::string k = "[" + std::to_string(i) + "]";
        tu.palette_rgb[i] = simd_make_float4(f("palette_rgb" + k), f("palette_rgb" + k, 1), f("palette_rgb" + k, 2), f("palette_a" + k));
        tu.palette_lab[i] = simd_make_float4(f("palette_lab" + k), f("palette_lab" + k, 1), f("palette_lab" + k, 2), f("palette_b" + k));
    }
    static_assert(sizeof(TexDispUniforms) <= 4096, "setVertexBytes takes 4 KB");
    auto wrap_sampler = [&](int wrap) {
        __strong id<MTLSamplerState> &s = td_samplers[wrap];
        if (!s) {
            MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
            d.minFilter = MTLSamplerMinMagFilterLinear;
            d.magFilter = MTLSamplerMinMagFilterLinear;
            d.sAddressMode = d.tAddressMode = wrap == 0x812D /* GL_CLAMP_TO_BORDER, its border 0 */ ? MTLSamplerAddressModeClampToZero
                                            : wrap == 0x812F /* GL_CLAMP_TO_EDGE */ ? MTLSamplerAddressModeClampToEdge
                                            : wrap == 0x8370 /* GL_MIRRORED_REPEAT */ ? MTLSamplerAddressModeMirrorRepeat : MTLSamplerAddressModeRepeat;
            s = [device newSamplerStateWithDescriptor:d];
        }
        return s;
    };
    for (int unit = 0; unit < 2; ++unit) {   // the height map, then the picture's colours (upstream wraps the first only)
        id<MTLTexture> tex = nil;
        if (auto t = sd.textures.find(unit); t != sd.textures.end() && t->second.rgba && t->second.w > 0 && t->second.h > 0) {
            auto &held = td_textures[t->second.rgba.get()];
            if (held.of.lock() != t->second.rgba) held = {t->second.rgba, make_texture(*t->second.rgba, t->second.w, t->second.h)};
            tex = held.res;
        }
        if (!tex) {
            if (!td_black) td_black = make_texture({0, 0, 0, 255}, 1, 1);
            tex = td_black;
        }
        [enc setFragmentTexture:tex atIndex:unit];
        [enc setFragmentSamplerState:wrap_sampler(unit == 0 ? sd.wrap : 0) atIndex:unit];
    }
    [enc setRenderPipelineState:pso];
    [enc setCullMode:MTLCullModeBack];
    [enc setFrontFacingWinding:model.block<3, 3>(0, 0).determinant() < 0 ? MTLWindingClockwise : MTLWindingCounterClockwise];
    [enc setDepthStencilState:it.depth_write ? depth_write : depth_read];
    if (it.bias != 0.f) [enc setDepthBias:it.bias slopeScale:it.bias clamp:0.f];
    [enc setVertexBuffer:vb.res offset:0 atIndex:0];
    [enc setVertexBytes:&tu length:sizeof tu atIndex:2];
    [enc setFragmentBytes:&tu length:sizeof tu atIndex:2];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:sd.data->size() / 8];
    if (it.bias != 0.f) [enc setDepthBias:0.f slopeScale:0.f clamp:0.f];
    [enc setFrontFacingWinding:MTLWindingCounterClockwise];
}

// round 5b: Gizmos::render's draw list. A depth clear ends the pass and starts one that keeps the colour and clears the
// depth (a Metal pass can't clear its depth halfway). Metal lines are one pixel wide, so the lines become quads facing the
// camera, 2 px x the UI scale wide like the GLES build's glLineWidth(2) on a touch-sized gizmo.
id<MTLRenderCommandEncoder> MetalRenderer::Impl::draw_gizmos(id<MTLCommandBuffer> cmd, MTLRenderPassDescriptor *pass, id<MTLRenderCommandEncoder> enc,
                                                             id<MTLBuffer> fb, const GizmoDrawList &list, const Camera &cam,
                                                             const Eigen::Matrix4f &view, const Eigen::Matrix4f &proj, int w, int h)
{
    const Eigen::Matrix4f vpm = proj * view;
    const double line_px = 2.0 * std::max(1.f, Gizmos::get().ui_scale());
    const double px_per_unit_at_w1 = std::max(1e-6, double(proj(1, 1)) * 0.5 * std::max(1, cam.height));   // pixels per world unit at clip w 1
    const Vec3d eye = cam.eye(), forward = -Vec3d(view(2, 0), view(2, 1), view(2, 2));
    auto start_pass = [&](bool clear_depth) {
        [enc endEncoding];
        MTLRenderPassDescriptor *p2 = [pass copy];
        p2.colorAttachments[0].loadAction = MTLLoadActionLoad;
        p2.depthAttachment.loadAction = clear_depth ? MTLLoadActionClear : MTLLoadActionLoad;
        p2.depthAttachment.clearDepth = 1.0;
        enc = [cmd renderCommandEncoderWithDescriptor:p2];
        [enc setViewport:(MTLViewport){0, 0, double(w), double(h), 0, 1}];
        [enc setVertexBuffer:fb offset:0 atIndex:1];
    };
    auto flat_tris = [&](const std::vector<float> &xyz, const std::array<float, 4> &c, bool depth = true, bool write = true) {
        if (xyz.size() < 9) return;
        id<MTLBuffer> b = [device newBufferWithBytes:xyz.data() length:xyz.size() * sizeof(float) options:MTLResourceStorageModeShared];
        DrawUniforms du{};
        du.model = matrix_identity_float4x4;
        du.color = simd_make_float4(c[0], c[1], c[2], c[3]);
        [enc setRenderPipelineState:flat_pso];
        [enc setCullMode:MTLCullModeNone];
        [enc setDepthStencilState:!depth ? depth_off : write ? depth_write : depth_read];
        [enc setVertexBuffer:b offset:0 atIndex:0];
        [enc setVertexBytes:&du length:sizeof du atIndex:2];
        [enc setFragmentBytes:&du length:sizeof du atIndex:2];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:xyz.size() / 3];
    };
    for (const GizmoDrawList::Item &it : list.items) {
        switch (it.kind) {
        case GizmoDrawList::ClearDepth: start_pass(true); break;
        case GizmoDrawList::Triangles: {
            std::vector<float> xyz;
            for (const Vec3f &p : it.pts) xyz.insert(xyz.end(), {p.x(), p.y(), p.z()});
            flat_tris(xyz, it.color, it.depth, it.depth_write);
            break;
        }
        case GizmoDrawList::Ndc: {   // T12: GL NDC as given, through a frame whose view_projection is the identity
            std::vector<float> xyz;
            for (const Vec3f &p : it.pts) xyz.insert(xyz.end(), {p.x(), p.y(), 0.5f});
            FrameUniforms ndc = *static_cast<const FrameUniforms *>([fb contents]);
            ndc.view_projection = matrix_identity_float4x4;
            [enc setVertexBytes:&ndc length:sizeof ndc atIndex:1];
            flat_tris(xyz, it.color, false);
            [enc setVertexBuffer:fb offset:0 atIndex:1];
            break;
        }
        case GizmoDrawList::Lines: {
            std::vector<float> xyz;
            auto half_width = [&](const Vec3d &p) {   // world units for half the line width at p
                const Eigen::Vector4f c = vpm * Eigen::Vector4f(float(p.x()), float(p.y()), float(p.z()), 1.f);
                return 0.5 * line_px * std::max(1e-6, double(c.w())) / px_per_unit_at_w1;
            };
            for (size_t k = 0; k + 1 < it.pts.size(); k += 2) {
                const Vec3d a = it.pts[k].cast<double>(), b = it.pts[k + 1].cast<double>(), dir = b - a;
                const Vec3d look = cam.ortho ? forward : Vec3d(0.5 * (a + b) - eye);
                Vec3d n = dir.cross(look);
                if (dir.norm() < 1e-9 || n.norm() < 1e-12) continue;
                n.normalize();
                const Vec3d oa = n * half_width(a), ob = n * half_width(b);
                for (const Vec3d &q : {Vec3d(a + oa), Vec3d(a - oa), Vec3d(b + ob), Vec3d(b + ob), Vec3d(a - oa), Vec3d(b - ob)})
                    xyz.insert(xyz.end(), {float(q.x()), float(q.y()), float(q.z())});
            }
            flat_tris(xyz, it.color, it.depth, it.depth_write);
            break;
        }
        case GizmoDrawList::Mesh: {
            if (!it.mesh) break;
            NSUInteger count = 0;
            id<MTLBuffer> b = mesh_buffer(it.mesh, count);
            if (!b) break;
            const Eigen::Matrix4f model = it.matrix.matrix().cast<float>();
            const Eigen::Matrix4f vm = view * model;
            const Eigen::Matrix3f nm = vm.block<3, 3>(0, 0).inverse().transpose();
            DrawUniforms du{};
            du.model = to_simd(model);
            du.view_model = to_simd(vm);
            for (int c = 0; c < 3; ++c) du.normal_matrix.columns[c] = simd_make_float3(nm(0, c), nm(1, c), nm(2, c));
            du.color = simd_make_float4(it.color[0], it.color[1], it.color[2], it.color[3]);
            // round 6, the painter's items: mm_gouraud's clipping plane and slope, a triangle range, the polygon offset,
            // depth writes off, the wireframe over the fill
            du.clip_plane = simd_make_float4(it.clip[0], it.clip[1], it.clip[2], it.clip[3]);
            du.slope = simd_make_float4(it.slope[0], it.slope[1], 0.f, 0.f);
            const Eigen::Matrix3f wn = model.block<3, 3>(0, 0).inverse().transpose();
            for (int c = 0; c < 3; ++c) du.world_normal.columns[c] = simd_make_float3(wn(0, c), wn(1, c), wn(2, c));
            const NSUInteger start = std::min<NSUInteger>(NSUInteger(it.first) * 3, count);
            const NSUInteger n = it.count ? std::min<NSUInteger>(NSUInteger(it.count) * 3, count - start) : count - start;
            if (n == 0) break;
            const bool fill_edges = it.edges && !it.wire && wire_pso;    // barycentric edges in the fill's fragment
            const bool line_edges = it.edges && !it.wire && !wire_pso && edge_pso;   // no barycentrics: a line pass
            [enc setRenderPipelineState:it.wire ? gizmo_wire_pso : fill_edges ? wire_pso : mesh_pso];
            [enc setCullMode:it.cull && !it.wire ? MTLCullModeBack : MTLCullModeNone];
            // a mirrored part turns its triangles round (Painter::render's glFrontFace(GL_CW))
            [enc setFrontFacingWinding:model.block<3, 3>(0, 0).determinant() < 0 ? MTLWindingClockwise : MTLWindingCounterClockwise];
            // depth_write tests LEQUAL, as the wireframe wants
            [enc setDepthStencilState:!it.depth ? depth_off : it.depth_write ? depth_write : depth_read];
            if (it.bias != 0.f) [enc setDepthBias:it.bias slopeScale:it.bias clamp:0.f];
            if (it.wire) [enc setTriangleFillMode:MTLTriangleFillModeLines];
            [enc setVertexBuffer:b offset:0 atIndex:0];
            [enc setVertexBytes:&du length:sizeof du atIndex:2];
            [enc setFragmentBytes:&du length:sizeof du atIndex:2];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:start vertexCount:n];
            if (it.wire) [enc setTriangleFillMode:MTLTriangleFillModeFill];
            if (line_edges) {   // the triangle edges over the fill, pulled toward the eye (the object loop's edge pass)
                [enc setRenderPipelineState:edge_pso];
                [enc setTriangleFillMode:MTLTriangleFillModeLines];
                [enc setDepthBias:it.bias - 1.f slopeScale:it.bias - 1.f clamp:0.f];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:start vertexCount:n];
                [enc setTriangleFillMode:MTLTriangleFillModeFill];
            }
            if (it.bias != 0.f || line_edges) [enc setDepthBias:0.f slopeScale:0.f clamp:0.f];
            [enc setFrontFacingWinding:MTLWindingCounterClockwise];
            break;
        }
        case GizmoDrawList::Shader: draw_texdisp(enc, it, view); break;
        }
    }
    return enc;
}

// imgui_impl_metal's RenderDrawData: the font atlas as a texture, an orthographic projection over the display, a scissor
// rectangle per command (ImGui's display is the camera's size; the target may differ during a live resize)
void MetalRenderer::Impl::draw_imgui(id<MTLRenderCommandEncoder> enc, ImDrawData *dd, int w, int h)
{
    if (!dd || dd->CmdListsCount == 0 || dd->DisplaySize.x <= 0 || dd->DisplaySize.y <= 0) return;
    unsigned char *px = nullptr;
    int fw = 0, fh = 0;
    unsigned gen = 0;
    if (ImGuiOverlay::font_atlas(&px, &fw, &fh, &gen) && gen != imgui_font_gen) {
        imgui_font_gen = gen;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:fw height:fh mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        imgui_font = [device newTextureWithDescriptor:td];
        [imgui_font replaceRegion:MTLRegionMake2D(0, 0, fw, fh) mipmapLevel:0 withBytes:px bytesPerRow:NSUInteger(fw) * 4];
    }
    if (!imgui_font) return;
    const float L = dd->DisplayPos.x, R = L + dd->DisplaySize.x, T = dd->DisplayPos.y, B = T + dd->DisplaySize.y;
    const simd_float4x4 proj = {{{2.f / (R - L), 0, 0, 0}, {0, 2.f / (T - B), 0, 0}, {0, 0, 0.5f, 0}, {(R + L) / (L - R), (T + B) / (B - T), 0.5f, 1}}};
    const float sx = float(w) / dd->DisplaySize.x, sy = float(h) / dd->DisplaySize.y;
    [enc setRenderPipelineState:imgui_pso];
    [enc setDepthStencilState:depth_off];
    [enc setCullMode:MTLCullModeNone];
    [enc setVertexBytes:&proj length:sizeof proj atIndex:3];
    [enc setFragmentTexture:imgui_font atIndex:0];
    [enc setFragmentSamplerState:sampler atIndex:0];
    for (int n = 0; n < dd->CmdListsCount; ++n) {
        const ImDrawList *cl = dd->CmdLists[n];
        if (cl->VtxBuffer.Size == 0 || cl->IdxBuffer.Size == 0) continue;
        id<MTLBuffer> vb = [device newBufferWithBytes:cl->VtxBuffer.Data length:NSUInteger(cl->VtxBuffer.Size) * sizeof(ImDrawVert) options:MTLResourceStorageModeShared];
        id<MTLBuffer> ib = [device newBufferWithBytes:cl->IdxBuffer.Data length:NSUInteger(cl->IdxBuffer.Size) * sizeof(ImDrawIdx) options:MTLResourceStorageModeShared];
        [enc setVertexBuffer:vb offset:0 atIndex:0];
        for (int c = 0; c < cl->CmdBuffer.Size; ++c) {
            const ImDrawCmd &cmd = cl->CmdBuffer[c];
            if (cmd.UserCallback || cmd.ElemCount == 0) continue;
            const float x0 = std::max(0.f, (cmd.ClipRect.x - L) * sx), y0 = std::max(0.f, (cmd.ClipRect.y - T) * sy);
            const float x1 = std::min(float(w), (cmd.ClipRect.z - L) * sx), y1 = std::min(float(h), (cmd.ClipRect.w - T) * sy);
            if (x1 <= x0 || y1 <= y0) continue;
            [enc setScissorRect:(MTLScissorRect){NSUInteger(x0), NSUInteger(y0), NSUInteger(x1 - x0), NSUInteger(y1 - y0)}];
            // IP.4: a plate thumbnail (one of ours), else the font atlas (whose TexID is the GLES name)
            const bool own = cmd.TextureId && imgui_textures.count(cmd.TextureId);
            [enc setFragmentTexture:own ? (__bridge id<MTLTexture>) cmd.TextureId : imgui_font atIndex:0];
            [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:cmd.ElemCount
                             indexType:sizeof(ImDrawIdx) == 2 ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32
                           indexBuffer:ib indexBufferOffset:cmd.IdxOffset * sizeof(ImDrawIdx)
                         instanceCount:1 baseVertex:NSInteger(cmd.VtxOffset) baseInstance:0];
        }
    }
    [enc setScissorRect:(MTLScissorRect){0, 0, NSUInteger(w), NSUInteger(h)}];
}

MetalRenderer::MetalRenderer(std::string resources) : d(std::make_unique<Impl>()) { d->resources = std::move(resources); }
MetalRenderer::~MetalRenderer() = default;

void MetalRenderer::attach(CAMetalLayer *layer, id<MTLDevice> device)
{
    d->setup(device);
    d->layer = layer;
    layer.device = device;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.framebufferOnly = YES;
    layer.maximumDrawableCount = 3;
    Preview::get().ensure_viewer();
    Viewport::get().win().zoom_to_bed = true;
}

void MetalRenderer::resize(int w, int h)
{
    d->width = d->view_w = std::max(1, w);
    d->height = d->view_h = std::max(1, h);
    // a live resize keeps the drawable (no reallocation per step); set_live_resize(false) applies the final size
    if (d->layer && !d->live_resize) d->layer.drawableSize = CGSizeMake(d->width, d->height);
    Viewport::get().resize(d->width, d->height);
    Viewport::get().request_redraw();
}

void MetalRenderer::set_live_resize(bool on)
{
    d->live_resize = on;
    if (!on && d->layer && d->view_w > 0) {
        d->layer.drawableSize = CGSizeMake(d->view_w, d->view_h);
        Viewport::get().request_redraw();
    }
}

void MetalRenderer::set_contents_scale(double scale)
{
    if (d->layer && scale > 0 && d->layer.contentsScale != scale) d->layer.contentsScale = scale;
}

static id<MTLTexture> make_depth(id<MTLDevice> device, int w, int h)
{
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;   // SSAO reads the scene's depth
    td.storageMode = MTLStorageModePrivate;
    return [device newTextureWithDescriptor:td];
}

bool MetalRenderer::draw()
{
    @autoreleasepool {   // one pool per frame: the drawable and command buffer are autoreleased
        return draw_frame();
    }
}

bool MetalRenderer::draw_frame()
{
    Impl &m = *d;
    if (!m.layer || !m.device) return false;
    const auto t0 = std::chrono::steady_clock::now();
    dispatch_semaphore_wait(m.inflight, DISPATCH_TIME_FOREVER);
    id<CAMetalDrawable> drawable = [m.layer nextDrawable];
    if (!drawable) {
        dispatch_semaphore_signal(m.inflight);
        return true;
    }
    // with every image of the layer queued for the screen, the two lines above sleep until one is shown
    const auto t1 = std::chrono::steady_clock::now();
    m.wait_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
    const int w = int(drawable.texture.width), h = int(drawable.texture.height);
    if (!m.depth || int(m.depth.width) != w || int(m.depth.height) != h) m.depth = make_depth(m.device, w, h);
    id<MTLCommandBuffer> cmd = [m.queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    // T29 FXAA (GLCanvas3D::_render_fxaa): the frame goes to a texture of the drawable's size, then one pass draws it
    // through the FXAA shader into the drawable
    const bool fxaa = Viewport::get().fxaa() && m.fxaa_pso;
    if (fxaa && (!m.fxaa_src || int(m.fxaa_src.width) != w || int(m.fxaa_src.height) != h)) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModePrivate;
        m.fxaa_src = [m.device newTextureWithDescriptor:td];
    } else if (!fxaa) m.fxaa_src = nil;
    pass.colorAttachments[0].texture = fxaa ? m.fxaa_src : drawable.texture;
    bool more = false;
    try {
        more = m.encode(cmd, pass, w, h);
        m.last_more = more;
        if (fxaa) {
            MTLRenderPassDescriptor *fp = [MTLRenderPassDescriptor renderPassDescriptor];
            fp.colorAttachments[0].texture = drawable.texture;
            fp.colorAttachments[0].loadAction = MTLLoadActionDontCare;   // the triangle covers every pixel
            fp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> fe = [cmd renderCommandEncoderWithDescriptor:fp];
            [fe setRenderPipelineState:m.fxaa_pso];
            [fe setFragmentTexture:m.fxaa_src atIndex:0];
            [fe drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [fe endEncoding];
        }
    } catch (...) {
        dispatch_semaphore_signal(m.inflight);
        throw;   // the bridge's guard reports it
    }
    dispatch_semaphore_t sem = m.inflight;
    Impl *impl = d.get();
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> b) {
        impl->gpu_ms = (b.GPUEndTime - b.GPUStartTime) * 1000.0;
        dispatch_semaphore_signal(sem);
    }];
    if (m.layer.presentsWithTransaction) {
        // during a rotation the app sets presentsWithTransaction: the frame appears in the same Core Animation
        // transaction as the window's own change (no stretched or late frame)
        [cmd commit];
        [cmd waitUntilScheduled];
        [drawable present];
    } else {
        [cmd presentDrawable:drawable];
        [cmd commit];
    }
    m.cpu_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t1).count();
    return more;
}

bool MetalRenderer::render_offscreen(id<MTLDevice> device, int w, int h, std::vector<uint8_t> &bgra)
{
    // the command buffer, pass and blit encoder are autoreleased and keep the frame's texture and readback buffer
    // alive: without a pool here every offscreen frame stayed resident until the caller's pool drained
    @autoreleasepool {
        return render_offscreen_frame(device, w, h, bgra);
    }
}

bool MetalRenderer::render_offscreen_frame(id<MTLDevice> device, int w, int h, std::vector<uint8_t> &bgra)
{
    Impl &m = *d;
    m.setup(device);
    w = std::max(1, w); h = std::max(1, h);
    Viewport::get().resize(w, h);
    Preview::get().ensure_viewer();
    if (!m.offscreen_color || m.offscreen_color.width != NSUInteger(w) || m.offscreen_color.height != NSUInteger(h)) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        m.offscreen_color = [device newTextureWithDescriptor:td];
        m.offscreen_readback = [device newBufferWithLength:NSUInteger(w) * h * 4 options:MTLResourceStorageModeShared];
    }
    id<MTLTexture> color = m.offscreen_color;
    if (!m.depth || m.depth.width != NSUInteger(w) || m.depth.height != NSUInteger(h)) m.depth = make_depth(device, w, h);
    const auto t0 = std::chrono::steady_clock::now();
    dispatch_semaphore_wait(m.inflight, DISPATCH_TIME_FOREVER);
    const auto t1 = std::chrono::steady_clock::now();
    id<MTLCommandBuffer> cmd = [m.queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = color;
    try {
        m.last_more = m.encode(cmd, pass, w, h);
    } catch (...) {
        dispatch_semaphore_signal(m.inflight);
        throw;
    }
    id<MTLBuffer> out = m.offscreen_readback;
    id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
    [blit copyFromTexture:color sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
                 toBuffer:out destinationOffset:0 destinationBytesPerRow:NSUInteger(w) * 4 destinationBytesPerImage:NSUInteger(w) * h * 4];
    [blit endEncoding];
    [cmd commit];
    const auto t2 = std::chrono::steady_clock::now();
    [cmd waitUntilCompleted];
    m.gpu_ms = (cmd.GPUEndTime - cmd.GPUStartTime) * 1000.0;
    m.cpu_ms = std::chrono::duration<double, std::milli>(t2 - t1).count();
    m.wait_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() - m.cpu_ms;
    dispatch_semaphore_signal(m.inflight);
    if (m.view_w > 0) Viewport::get().resize(m.view_w, m.view_h);   // the on-screen view keeps its size
    if (cmd.status != MTLCommandBufferStatusCompleted) return false;
    bgra.assign((const uint8_t *) out.contents, (const uint8_t *) out.contents + NSUInteger(w) * h * 4);
    return true;
}

void MetalRenderer::set_hover(int obj, int inst)
{
    if (obj != d->hover_obj || inst != d->hover_inst) Viewport::get().request_redraw();
    d->hover_obj = obj;
    d->hover_inst = inst;
}

double MetalRenderer::last_cpu_ms() const { return d->cpu_ms; }
double MetalRenderer::last_wait_ms() const { return d->wait_ms; }
bool MetalRenderer::last_more() const { return d->last_more; }
double MetalRenderer::last_gpu_ms() const { return d->gpu_ms; }
size_t MetalRenderer::last_segments() const { return d->segment_count; }
bool MetalRenderer::last_preview() const { return d->drew_preview; }
size_t MetalRenderer::last_options() const { return d->option_count; }
size_t MetalRenderer::last_fresh_segments() const { return d->path_listed ? *(const uint32_t *) d->path_fresh_count.contents : 0; }

std::string MetalRenderer::path_diagnostics() const
{
    const Impl &m = *d;
    float lo[3] = {1e30f, 1e30f, 1e30f}, hi[3] = {-1e30f, -1e30f, -1e30f}, wh_range[4] = {1e30f, -1e30f, 1e30f, -1e30f};
    const Segment *all = m.segments ? (const Segment *) m.segments.contents + m.segment_first : nullptr;
    for (size_t i = 0; all && i < m.segment_count; ++i) {
        for (int k = 0; k < 3; ++k) { lo[k] = std::min(lo[k], all[i].p0[k]); hi[k] = std::max(hi[k], all[i].p0[k]); }
        wh_range[0] = std::min<float>(wh_range[0], all[i].width); wh_range[1] = std::max<float>(wh_range[1], all[i].width);
        wh_range[2] = std::min<float>(wh_range[2], all[i].height); wh_range[3] = std::max<float>(wh_range[3], all[i].height);
    }
    const simd_float4 c = simd_mul(m.last_view_projection, simd_make_float4((lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2, 1));
    char buf[520];
    snprintf(buf, sizeof buf, "plate %d origin (%.1f %.1f) min (%.1f %.1f %.1f) max (%.1f %.1f %.1f) ndc (%.2f %.2f %.2f w %.1f)",
             m.seg_plate, m.seg_plate >= 0 && m.seg_plate < int(m.plate_origins.size()) ? m.plate_origins[m.seg_plate].x() : -1.0,
             m.seg_plate >= 0 && m.seg_plate < int(m.plate_origins.size()) ? m.plate_origins[m.seg_plate].y() : -1.0,
             lo[0], lo[1], lo[2], hi[0], hi[1], hi[2],
             c.w ? c.x / c.w : 0, c.w ? c.y / c.w : 0, c.w ? c.z / c.w : 0, c.w);
    char wh[120];
    snprintf(wh, sizeof wh, " width %.3f..%.3f height %.3f..%.3f", wh_range[0], wh_range[1], wh_range[2], wh_range[3]);
    return std::string(buf) + wh;
}

} // namespace orca
