// iOS (round 4): the plate thumbnails rendered offscreen with Metal (the G-code thumbnail blocks, the 3MF plate images).
// The Android core's Thumbnails.cpp renders them with EGL / GLES; this keeps its scene (thumb_scene), camera and colours
// (thumb_camera, thumb_color: GLCanvas3D::render_thumbnail_internal) and draws with OrcaCore.metal's gouraud_light
// port (mesh_vertex / mesh_fragment) or its flat shader for ids and no-light images. The lit image gets 4x MSAA, as
// render_thumbnail_framebuffer's multisampled framebuffer; ids and no-light colours get none (they are data).
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <simd/simd.h>

#include <algorithm>
#include <map>
#include <mutex>

#include "Core.hpp"
#include "Thumbnails.hpp"
#include "MetalUniforms.h"
#include "libslic3r/Utils.hpp"

using namespace Slic3r;

namespace orca {
namespace {

simd_float4x4 to_simd(const Eigen::Matrix4f &m)
{
    simd_float4x4 r;
    for (int c = 0; c < 4; ++c) r.columns[c] = simd_make_float4(m(0, c), m(1, c), m(2, c), m(3, c));
    return r;
}
simd_float3x3 to_simd(const Eigen::Matrix3f &m)
{
    simd_float3x3 r;
    for (int c = 0; c < 3; ++c) r.columns[c] = simd_make_float3(m(0, c), m(1, c), m(2, c));
    return r;
}
// GL clip depth [-1, 1] to Metal's [0, 1]
Eigen::Matrix4d gl_to_metal_depth()
{
    Eigen::Matrix4d m = Eigen::Matrix4d::Identity();
    m(2, 2) = 0.5;
    m(2, 3) = 0.5;
    return m;
}

struct Gpu
{
    id<MTLDevice>              device;
    id<MTLCommandQueue>        queue;
    id<MTLRenderPipelineState> lit, flat;
    id<MTLDepthStencilState>   depth;
    std::mutex                 mutex;   // one render at a time (slicing threads, the engine thread)
    bool                       ok{false};
};

Gpu &gpu()
{
    static Gpu g;
    static std::once_flag once;
    std::call_once(once, [] {
        @autoreleasepool {
            g.device = MTLCreateSystemDefaultDevice();
            if (!g.device) return;
            g.queue = [g.device newCommandQueue];
            NSString *dir = [NSString stringWithUTF8String:resources_dir().c_str()];
            NSError  *err = nil;
            id<MTLLibrary> lib = nil;
            for (NSString *name in @[
#if TARGET_OS_SIMULATOR
                     @"OrcaCore-simulator.metallib",
#endif
                     @"OrcaCore.metallib"]) {
                NSString *path = [dir stringByAppendingPathComponent:name];
                if ([[NSFileManager defaultManager] fileExistsAtPath:path] && (lib = [g.device newLibraryWithURL:[NSURL fileURLWithPath:path] error:&err])) break;
            }
            if (!lib) {   // built without the Metal Toolchain: the shipped source, compiled at runtime (as MetalRenderer)
                NSString *src = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"OrcaCore.metal"] encoding:NSUTF8StringEncoding error:nil];
                if (src) lib = [g.device newLibraryWithSource:src options:[MTLCompileOptions new] error:&err];
            }
            if (!lib) return;
            // pos + normal per triangle corner, as Thumbnails.cpp's buffers (stride 24)
            MTLVertexDescriptor *vd = [MTLVertexDescriptor new];
            vd.attributes[0].format = MTLVertexFormatFloat3; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0;
            vd.attributes[1].format = MTLVertexFormatFloat3; vd.attributes[1].offset = 12; vd.attributes[1].bufferIndex = 0;
            vd.layouts[0].stride = 24;
            auto pipeline = [&](NSString *vs, NSString *fs, NSUInteger samples) -> id<MTLRenderPipelineState> {
                MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
                d.vertexFunction = [lib newFunctionWithName:vs];
                d.fragmentFunction = [lib newFunctionWithName:fs];
                d.vertexDescriptor = vd;
                d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
                d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
                d.rasterSampleCount = samples;
                NSError *e = nil;
                return [g.device newRenderPipelineStateWithDescriptor:d error:&e];
            };
            g.lit  = pipeline(@"mesh_vertex", @"mesh_fragment", 4);
            g.flat = pipeline(@"flat_vertex", @"flat_fragment", 1);
            MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new];
            dd.depthCompareFunction = MTLCompareFunctionLess;
            dd.depthWriteEnabled = YES;
            g.depth = [g.device newDepthStencilStateWithDescriptor:dd];
            g.ok = g.lit && g.flat && g.depth;
        }
    });
    return g;
}

// the meshes of one scene (Thumbnails.cpp's Meshes): flat normals, one buffer per mesh
struct MeshBuffers
{
    std::map<const TriangleMesh *, std::pair<id<MTLBuffer>, NSUInteger>> map;
    std::pair<id<MTLBuffer>, NSUInteger> get(id<MTLDevice> device, const std::shared_ptr<const TriangleMesh> &mesh)
    {
        auto it = map.find(mesh.get());
        if (it != map.end()) return it->second;
        std::vector<float> data;
        data.reserve(mesh->its.indices.size() * 18);
        for (const Vec3i32 &f : mesh->its.indices) {
            const Vec3f &a = mesh->its.vertices[f[0]], &b = mesh->its.vertices[f[1]], &c = mesh->its.vertices[f[2]];
            Vec3f n = (b - a).cross(c - a);
            if (float l = n.norm(); l > 0) n /= l;
            for (const Vec3f *v : {&a, &b, &c}) data.insert(data.end(), {v->x(), v->y(), v->z(), n.x(), n.y(), n.z()});
        }
        id<MTLBuffer> buf = data.empty() ? nil : [device newBufferWithBytes:data.data() length:data.size() * sizeof(float) options:MTLResourceStorageModeShared];
        return map[mesh.get()] = {buf, NSUInteger(data.size() / 6)};
    }
};

ThumbnailData render_metal(Gpu &g, MeshBuffers &meshes, const ThumbScene &scene, unsigned w, unsigned h, ThumbView view, bool for_picking, bool ban_light)
{
    ThumbnailData data;
    if (w == 0 || h == 0 || !g.ok) return data;
    data.set(w, h);
    const bool msaa = !for_picking && !ban_light;
    const bool lit  = msaa;   // ban_light: the colour as it is (its alpha carries the extruder); ids: flat
    @autoreleasepool {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> resolved = [g.device newTextureWithDescriptor:td];
        id<MTLTexture> color = resolved;
        if (msaa) {
            td.textureType = MTLTextureType2DMultisample;
            td.sampleCount = 4;
            color = [g.device newTextureWithDescriptor:td];
        }
        MTLTextureDescriptor *dd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
        dd.usage = MTLTextureUsageRenderTarget;
        dd.storageMode = MTLStorageModePrivate;
        if (msaa) {
            dd.textureType = MTLTextureType2DMultisample;
            dd.sampleCount = 4;
        }
        id<MTLTexture> depth = [g.device newTextureWithDescriptor:dd];
        if (!resolved || !color || !depth) return ThumbnailData();

        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = color;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        if (msaa) {
            rp.colorAttachments[0].resolveTexture = resolved;
            rp.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
        } else
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        rp.depthAttachment.texture = depth;
        rp.depthAttachment.loadAction = MTLLoadActionClear;
        rp.depthAttachment.clearDepth = 1.0;
        rp.depthAttachment.storeAction = MTLStoreActionDontCare;

        Eigen::Matrix4d V, P;
        thumb_camera(scene, w, h, view, V, P);
        const Eigen::Matrix4f Pm = (gl_to_metal_depth() * P).cast<float>();
        FrameUniforms fu{to_simd(Eigen::Matrix4f(V.cast<float>())), to_simd(Pm), to_simd(Eigen::Matrix4f(Pm * V.cast<float>()))};

        id<MTLCommandBuffer> cb = [g.queue commandBuffer];
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setRenderPipelineState:lit ? g.lit : g.flat];
        [enc setDepthStencilState:g.depth];
        [enc setCullMode:MTLCullModeNone];   // closed meshes, depth tested: the same image, mirrored instances included
        [enc setVertexBytes:&fu length:sizeof(fu) atIndex:1];
        for (const auto &it : scene.items) {
            const auto [buf, count] = meshes.get(g.device, it.mesh);
            if (!buf || count == 0) continue;
            const Eigen::Matrix4d vm = V * it.matrix.matrix();
            const Eigen::Matrix3d nm = V.block<3, 3>(0, 0) * it.matrix.matrix().block<3, 3>(0, 0).inverse().transpose();
            const ColorRGBA c = thumb_color(it, for_picking, ban_light);
            DrawUniforms du{to_simd(Eigen::Matrix4f(it.matrix.matrix().cast<float>())), to_simd(Eigen::Matrix4f(vm.cast<float>())),
                            to_simd(Eigen::Matrix3f(nm.cast<float>())), simd_make_float4(c.r(), c.g(), c.b(), c.a())};
            [enc setVertexBytes:&du length:sizeof(du) atIndex:2];
            [enc setFragmentBytes:&du length:sizeof(du) atIndex:2];
            [enc setVertexBuffer:buf offset:0 atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
        }
        [enc endEncoding];
        // read back through a shared buffer (private textures have no CPU access)
        const NSUInteger row = NSUInteger(w) * 4;
        id<MTLBuffer> out = [g.device newBufferWithLength:row * h options:MTLResourceStorageModeShared];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromTexture:resolved sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
                     toBuffer:out destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * h];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) return ThumbnailData();
        // ThumbnailData is bottom row first (glReadPixels); Metal's texture is top row first
        const uint8_t *src = static_cast<const uint8_t *>(out.contents);
        for (unsigned y = 0; y < h; ++y) std::copy_n(src + size_t(h - 1 - y) * row, row, data.pixels.data() + size_t(y) * row);
    }
    return data;
}

} // namespace

ThumbnailData render_thumbnail(const ThumbScene &scene, unsigned w, unsigned h, ThumbView view, bool for_picking, bool ban_light)
{
    Gpu &g = gpu();
    std::lock_guard<std::mutex> l(g.mutex);
    MeshBuffers meshes;
    return render_metal(g, meshes, scene, w, h, view, for_picking, ban_light);
}

ThumbnailsList render_thumbnails(const ThumbScene &scene, const ThumbnailsParams &params)
{
    Gpu &g = gpu();
    std::lock_guard<std::mutex> l(g.mutex);
    MeshBuffers meshes;
    ThumbnailsList out;
    for (const Vec2d &size : params.sizes) {
        Slic3r::Point isize(size);   // round to ints (MacTypes.h has a Point too)
        ThumbnailData d = render_metal(g, meshes, scene, unsigned(isize.x()), unsigned(isize.y()), ThumbView::Iso, false, false);
        if (d.is_valid()) out.push_back(std::move(d));
    }
    return out;
}

} // namespace orca
