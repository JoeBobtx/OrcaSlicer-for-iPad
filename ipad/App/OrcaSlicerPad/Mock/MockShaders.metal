// Shaders for MockViewport: the Metal test pattern used until the real core's renderer
// (OrcaCore.metallib, r2-core) is linked. Plate, grid, axes and shaded meshes; in Preview the
// meshes are clipped to the layer range and colored like Orca's "Line type" view.
#include <metal_stdlib>
using namespace metal;

struct MeshVertex { packed_float3 pos; packed_float3 normal; };

struct Uniforms {
    float4x4 viewProj;
    float4x4 model;
    float4 color;
    float4 params;   // x: clip top z, y: preview (0/1), z: layer height, w: clip bottom z
    float4 eye;      // xyz: camera position (world)
};

struct VOut {
    float4 position [[position]];
    float3 normal;
    float3 world;
};

vertex VOut mesh_vertex(uint vid [[vertex_id]],
                        const device MeshVertex *v [[buffer(0)]],
                        constant Uniforms &u [[buffer(1)]]) {
    VOut o;
    float4 w = u.model * float4(float3(v[vid].pos), 1.0);
    o.world = w.xyz;
    o.normal = normalize((u.model * float4(float3(v[vid].normal), 0.0)).xyz);
    o.position = u.viewProj * w;
    return o;
}

fragment float4 mesh_fragment(VOut in [[stage_in]], bool front [[front_facing]],
                              constant Uniforms &u [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float3 base = u.color.rgb;
    if (u.params.y > 0.5) {
        if (in.world.z > u.params.x + 1e-3 || in.world.z < u.params.w - 1e-3) discard_fragment();
        if (!front) {
            base = float3(0.69, 0.19, 0.16);                       // sparse infill seen through the cut
        } else if (n.z > 0.8) {
            base = float3(0.94, 0.30, 0.30);                       // top surface
        } else if (n.z < -0.8) {
            base = float3(0.40, 0.50, 0.85);                       // bottom surface
        } else {
            base = float3(1.00, 0.55, 0.12);                       // outer wall
        }
        float band = fmod(floor(in.world.z / max(u.params.z, 0.01)), 2.0);
        base *= mix(1.0, 0.86, band);
    }
    if (!front) n = -n;
    // Two directional lights + ambient, roughly the desktop's gouraud shader.
    float3 l1 = normalize(float3(-0.46, -0.46, 0.76));
    float3 l2 = normalize(float3(0.70, 0.20, 0.68));
    float3 v = normalize(u.eye.xyz - in.world);
    float diffuse = 0.35 + 0.55 * max(dot(n, l1), 0.0) + 0.25 * max(dot(n, l2), 0.0);
    float spec = pow(max(dot(reflect(-l1, n), v), 0.0), 24.0) * 0.18;
    return float4(base * diffuse + spec, u.color.a);
}

struct LineVertex { packed_float3 pos; packed_float4 color; };
struct LOut { float4 position [[position]]; float4 color; };

vertex LOut line_vertex(uint vid [[vertex_id]],
                        const device LineVertex *v [[buffer(0)]],
                        constant Uniforms &u [[buffer(1)]]) {
    LOut o;
    o.position = u.viewProj * (u.model * float4(float3(v[vid].pos), 1.0));
    o.color = float4(v[vid].color);
    return o;
}

fragment float4 line_fragment(LOut in [[stage_in]]) { return in.color; }
