import Foundation
import simd

/// The mock project shared by MockEngine (which edits it) and every MockViewport (which draws it).
/// Main thread only. Units are mm, Z up, the plate's front-left corner at the origin, as in libslic3r.
final class MockScene {
    static let shared = MockScene()

    struct Object {
        let id: Int
        var name: String
        var mesh: MockMesh
        var offset: SIMD3<Float>      // world position of the mesh's local origin (bottom center)
        var instances: [SIMD3<Float>] = []   // further instances' offsets (objects.instances)
        var worldMin: SIMD3<Float> { offset + mesh.min }
        var worldMax: SIMD3<Float> { offset + mesh.max }
    }

    /// Qidi X-Plus 4: 305 x 305 x 280 mm.
    var bed = SIMD3<Float>(305, 305, 280)
    var objects: [Object] = []
    var selection: Set<Int> = []
    var hovered: Int? = nil
    var nextId = 1
    var revision = 0                  // bumped on every change; viewports rebuild buffers from it
    var filamentColor = SIMD4<Float>(0.96, 0.66, 0.23, 1)

    // Slicing / Preview
    var slicedRevision = -1           // revision the current G-code belongs to
    var layerHeight: Float = 0.2
    var layerCount: Int {
        let top = objects.map { $0.worldMax.z }.max() ?? 0
        return max(0, Int((top / layerHeight).rounded(.up)))
    }
    var isSliced: Bool { slicedRevision == revision && !objects.isEmpty }
    var preview = false
    var layerRange: (Int, Int) = (0, 0)   // 0-based, inclusive

    var undoStack: [[Object]] = []
    var redoStack: [[Object]] = []

    /// Set by MockEngine: viewport-side edits (drags) report through the engine's events.
    var onEdit: (() -> Void)?

    func changed() { revision += 1 }

    func snapshotForUndo() {
        undoStack.append(objects)
        if undoStack.count > 30 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func object(_ id: Int) -> Object? { objects.first { $0.id == id } }

    func isOutside(_ o: Object) -> Bool {
        o.worldMin.x < 0 || o.worldMin.y < 0 || o.worldMax.x > bed.x || o.worldMax.y > bed.y || o.worldMax.z > bed.z
    }

    /// Puts objects in a row along X in the plate center, like a crude arrange.
    func arrange() {
        let gap: Float = 6
        let total = objects.reduce(Float(0)) { $0 + ($1.mesh.max.x - $1.mesh.min.x) } + gap * Float(max(0, objects.count - 1))
        var x = bed.x / 2 - total / 2
        for i in objects.indices {
            let w = objects[i].mesh.max.x - objects[i].mesh.min.x
            objects[i].offset = SIMD3(x - objects[i].mesh.min.x, bed.y / 2, 0)
            x += w + gap
        }
        changed()
    }
}

/// Triangle soup with flat normals, local origin at the bottom center of its bounding box.
struct MockMesh {
    var vertices: [Float] = []        // x y z nx ny nz per vertex
    var min = SIMD3<Float>(repeating: 0)
    var max = SIMD3<Float>(repeating: 0)
    var triangleCount: Int { vertices.count / 18 }
    var size: SIMD3<Float> { max - min }

    static func cube(_ s: Float) -> MockMesh {
        var tris: [SIMD3<Float>] = []
        let h = s / 2
        let p = [SIMD3<Float>(-h, -h, 0), SIMD3(h, -h, 0), SIMD3(h, h, 0), SIMD3(-h, h, 0),
                 SIMD3(-h, -h, s), SIMD3(h, -h, s), SIMD3(h, h, s), SIMD3(-h, h, s)]
        let faces = [[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7], [0, 1, 5], [0, 5, 4],
                     [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]]
        for f in faces { tris += f.map { p[$0] } }
        return MockMesh(triangles: tris, recenter: false)
    }

    /// Builds the vertex array from a flat triangle list; optionally moves the box to bottom center.
    init(triangles: [SIMD3<Float>], recenter: Bool = true) {
        guard !triangles.isEmpty else { return }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for v in triangles { lo = simd_min(lo, v); hi = simd_max(hi, v) }
        let shift = recenter ? SIMD3((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, lo.z) : .zero
        vertices.reserveCapacity(triangles.count * 6)
        var i = 0
        while i + 2 < triangles.count {
            let a = triangles[i] - shift, b = triangles[i + 1] - shift, c = triangles[i + 2] - shift
            var n = simd_cross(b - a, c - a)
            let len = simd_length(n)
            n = len > 0 ? n / len : SIMD3(0, 0, 1)
            for v in [a, b, c] { vertices += [v.x, v.y, v.z, n.x, n.y, n.z] }
            i += 3
        }
        min = lo - shift
        max = hi - shift
    }

    init() {}
}

/// Reads binary and ASCII STL (the mock's importer; the real core uses libslic3r's).
enum STLReader {
    enum Failure: LocalizedError {
        case unreadable(String)
        var errorDescription: String? { if case .unreadable(let m) = self { return m }; return nil }
    }

    static func read(_ url: URL) throws -> MockMesh {
        let data = try Data(contentsOf: url)
        guard data.count >= 84 else { throw Failure.unreadable("\(url.lastPathComponent) is too short to be an STL file") }
        let count = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) }
        if data.count == 84 + Int(count) * 50 && count > 0 {
            var tris: [SIMD3<Float>] = []
            tris.reserveCapacity(Int(count) * 3)
            data.withUnsafeBytes { raw in
                for t in 0..<Int(count) {
                    let base = 84 + t * 50 + 12
                    for v in 0..<3 {
                        let o = base + v * 12
                        tris.append(SIMD3(raw.loadUnaligned(fromByteOffset: o, as: Float.self),
                                          raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                                          raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self)))
                    }
                }
            }
            return MockMesh(triangles: tris)
        }
        guard let text = String(data: data, encoding: .ascii), text.hasPrefix("solid") else {
            throw Failure.unreadable("\(url.lastPathComponent) is not a valid STL file")
        }
        var tris: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 4, parts[0] == "vertex",
               let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                tris.append(SIMD3(x, y, z))
            }
        }
        guard tris.count >= 3 else { throw Failure.unreadable("\(url.lastPathComponent) has no triangles") }
        return MockMesh(triangles: tris)
    }
}

// MARK: - Camera math (right-handed, Z up, Metal clip depth 0...1)

extension float4x4 {
    static func perspective(fovy: Float, aspect: Float, near: Float, far: Float) -> float4x4 {
        let ys = 1 / tan(fovy / 2), xs = ys / aspect, zs = far / (near - far)
        return float4x4(columns: (SIMD4(xs, 0, 0, 0), SIMD4(0, ys, 0, 0), SIMD4(0, 0, zs, -1), SIMD4(0, 0, zs * near, 0)))
    }

    static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> float4x4 {
        let z = simd_normalize(eye - center)
        let x = simd_normalize(simd_cross(up, z))
        let y = simd_cross(z, x)
        return float4x4(columns: (SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0), SIMD4(x.z, y.z, z.z, 0),
                                  SIMD4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
    }

    static func translation(_ t: SIMD3<Float>) -> float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t.x, t.y, t.z, 1)
        return m
    }
}

/// Orbit camera around a target: yaw around Z, pitch above the plate, distance.
struct MockCamera {
    var target = SIMD3<Float>(152.5, 152.5, 0)
    var yaw: Float = -115 * .pi / 180
    var pitch: Float = 35 * .pi / 180
    var distance: Float = 620
    var fovy: Float = 35 * .pi / 180

    var eye: SIMD3<Float> {
        target + distance * SIMD3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
    }
    var up: SIMD3<Float> {
        // Near the poles use the plate's +Y as up, so top/bottom views keep the plate upright.
        abs(pitch) > 1.5 ? SIMD3(-cos(yaw), -sin(yaw), 0) * (pitch > 0 ? 1 : -1) : SIMD3(0, 0, 1)
    }
    func view() -> float4x4 { .lookAt(eye: eye, center: target, up: up) }
    func projection(aspect: Float) -> float4x4 { .perspective(fovy: fovy, aspect: aspect, near: 1, far: 8000) }

    static func preset(_ name: String, bed: SIMD3<Float>) -> MockCamera {
        var c = MockCamera()
        c.target = SIMD3(bed.x / 2, bed.y / 2, 0)
        let deg: (Float) -> Float = { $0 * .pi / 180 }
        switch name {
        case "top": c.yaw = deg(-90); c.pitch = deg(89.9)
        case "bottom": c.yaw = deg(-90); c.pitch = deg(-89.9)
        case "front": c.yaw = deg(-90); c.pitch = deg(0)
        case "rear": c.yaw = deg(90); c.pitch = deg(0)
        case "left": c.yaw = deg(180); c.pitch = deg(0)
        case "right": c.yaw = deg(0); c.pitch = deg(0)
        default: break   // "iso"
        }
        return c
    }

    /// Linear blend for the short view-change animation.
    static func mix(_ a: MockCamera, _ b: MockCamera, _ t: Float) -> MockCamera {
        var c = b
        c.target = a.target + (b.target - a.target) * t
        var dy = b.yaw - a.yaw
        while dy > .pi { dy -= 2 * .pi }
        while dy < -.pi { dy += 2 * .pi }
        c.yaw = a.yaw + dy * t
        c.pitch = a.pitch + (b.pitch - a.pitch) * t
        c.distance = a.distance + (b.distance - a.distance) * t
        return c
    }
}
