import Foundation
import Metal
import QuartzCore
import simd

/// Stand-in for the core's Metal viewport, conforming to OCViewport. It draws real Metal into the
/// app's CAMetalLayer: a clear, the plate with its grid and build volume, the XYZ axes, every
/// object's mesh (or a shaded test cube when the plate is empty) and, in Preview, the meshes
/// clipped to the layer range. Camera, picking and dragging follow the contract's semantics.
final class MockViewport: NSObject, OCViewport {
    private let scene = MockScene.shared
    private weak var layer: CAMetalLayer?
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var meshPipeline: MTLRenderPipelineState?
    private var linePipeline: MTLRenderPipelineState?
    private var depthOn: MTLDepthStencilState?
    private var depthTexture: MTLTexture?

    private var size = CGSize(width: 1, height: 1)
    private var scale: CGFloat = 2
    private var camera = MockCamera()
    private var animation: (from: MockCamera, to: MockCamera, start: CFTimeInterval)?
    private var meshes: [Int: (buffer: MTLBuffer, count: Int)] = [:]
    private var cube: (buffer: MTLBuffer, count: Int)?
    private var plate: (buffer: MTLBuffer, count: Int)?
    private var lines: (buffer: MTLBuffer, count: Int)?
    private var builtBed = SIMD3<Float>(repeating: 0)
    private var preview = false
    private var shift = false
    private var drag: (start: SIMD3<Float>, origins: [Int: SIMD3<Float>])?
    private(set) var frameCount = 0

    // MARK: Surface

    func designTouch(_ kind: OCDesignTouch, atX x: CGFloat, y: CGFloat, modifiers: Int) -> Bool { false }
    func attach(to layer: CAMetalLayer, device: any MTLDevice) {
        self.layer = layer
        self.device = device
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        queue = device.makeCommandQueue()
        guard let lib = Self.shaderLibrary(device) else { return }
        func pipeline(_ v: String, _ f: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.colorAttachments[0].isBlendingEnabled = true
            d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            d.depthAttachmentPixelFormat = .depth32Float
            do { return try device.makeRenderPipelineState(descriptor: d) } catch { log("pipeline \(v): \(error)"); return nil }
        }
        meshPipeline = pipeline("mesh_vertex", "mesh_fragment")
        linePipeline = pipeline("line_vertex", "line_fragment")
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .lessEqual
        ds.isDepthWriteEnabled = true
        depthOn = device.makeDepthStencilState(descriptor: ds)
        camera = fitted(MockCamera.preset("iso", bed: scene.bed), to: (SIMD3(0, 0, 0), scene.bed * SIMD3(1, 1, 0.3)))
    }

    func resize(toWidth width: CGFloat, height: CGFloat, scale: CGFloat) {
        size = CGSize(width: max(1, width), height: max(1, height))
        self.scale = scale
        let px = CGSize(width: size.width * scale, height: size.height * scale)
        layer?.drawableSize = px
        guard let device else { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: Int(px.width), height: Int(px.height), mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .private
        depthTexture = device.makeTexture(descriptor: d)
    }

    func drawFrame() -> Bool {
        guard let layer, let queue, let meshPipeline, let linePipeline, let depthTexture,
              let drawable = layer.nextDrawable(), let cmd = queue.makeCommandBuffer() else { return false }
        var animating = false
        if let a = animation {
            let t = Float(min(1, (CACurrentMediaTime() - a.start) / 0.28))
            let e = t * t * (3 - 2 * t)
            camera = MockCamera.mix(a.from, a.to, e)
            if t >= 1 { animation = nil } else { animating = true }
        }
        rebuildBuffers()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.87, green: 0.88, blue: 0.90, alpha: 1)
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return false }
        enc.setDepthStencilState(depthOn)
        enc.setCullMode(.none)

        let viewProj = camera.projection(aspect: Float(size.width / size.height)) * camera.view()
        var u = Uniforms(viewProj: viewProj, model: matrix_identity_float4x4, color: SIMD4(1, 1, 1, 1),
                         params: SIMD4(0, 0, scene.layerHeight, 0), eye: SIMD4(camera.eye, 1))

        // Plate surface and lines (grid, build volume, axes).
        enc.setRenderPipelineState(linePipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        if let plate { enc.setVertexBuffer(plate.buffer, offset: 0, index: 0); enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: plate.count) }
        if let lines { enc.setVertexBuffer(lines.buffer, offset: 0, index: 0); enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lines.count) }

        // Objects.
        enc.setRenderPipelineState(meshPipeline)
        let showPreview = preview && scene.isSliced
        if showPreview {
            let lo = Float(scene.layerRange.0) * scene.layerHeight
            let hi = Float(scene.layerRange.1 + 1) * scene.layerHeight
            u.params = SIMD4(hi, 1, scene.layerHeight, lo)
        }
        if scene.objects.isEmpty, let cube {
            u.model = .translation(SIMD3(scene.bed.x / 2, scene.bed.y / 2, 0))
            u.color = SIMD4(0.0, 0.59, 0.53, 1)          // test pattern cube in Orca green
            u.params.y = 0
            draw(enc, cube, &u)
        }
        for o in scene.objects {
            guard let m = meshes[o.id] else { continue }
            u.model = .translation(o.offset)
            var c = scene.filamentColor
            if scene.isOutside(o) { c = SIMD4(0.45, 0.55, 0.78, 1) }
            if !showPreview && scene.selection.contains(o.id) { c = simd_mix(c, SIMD4(0.0, 0.59, 0.53, 1), SIMD4(repeating: 0.45)) + SIMD4(0.08, 0.08, 0.08, 0) }
            if !showPreview && scene.hovered == o.id { c = simd_min(c * 1.15, SIMD4(repeating: 1)) }
            if preview && !scene.isSliced { c.w = 0.35 }   // Preview without G-code: a ghost of the model
            u.color = c
            draw(enc, m, &u)
        }
        enc.endEncoding()
        if self.layer?.presentsWithTransaction == true {
            // During a rotation the frame is presented inside the Core Animation transaction.
            cmd.commit()
            cmd.waitUntilScheduled()
            drawable.present()
        } else {
            cmd.present(drawable)
            cmd.commit()
        }
        frameCount += 1
        return animating
    }

    private func draw(_ enc: MTLRenderCommandEncoder, _ m: (buffer: MTLBuffer, count: Int), _ u: inout Uniforms) {
        enc.setVertexBuffer(m.buffer, offset: 0, index: 0)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: m.count)
    }

    // MARK: Camera

    func orbit(byDX dx: CGFloat, dy: CGFloat) {
        animation = nil
        camera.yaw -= Float(dx) * 0.008
        camera.pitch = min(1.5690, max(-1.5690, camera.pitch + Float(dy) * 0.008))
    }

    func pan(byDX dx: CGFloat, dy: CGFloat) {
        animation = nil
        let k = 2 * camera.distance * tan(camera.fovy / 2) / Float(size.height)
        let f = simd_normalize(camera.target - camera.eye)
        let r = simd_normalize(simd_cross(f, camera.up))
        let up = simd_cross(r, f)
        camera.target += -r * Float(dx) * k + up * Float(dy) * k
    }

    func revealSelection(top: CGFloat, bottom: CGFloat, share: CGFloat) -> Bool { false }

    func zoom(by factor: CGFloat, atX x: CGFloat, y: CGFloat) {
        animation = nil
        guard factor.isFinite, factor > 0 else { return }
        let old = camera.distance
        camera.distance = min(4000, max(15, old / Float(factor)))
        let (o, d) = ray(x, y)
        if abs(d.z) > 1e-4 {
            let t = -o.z / d.z
            if t > 0 { camera.target += (o + d * t - camera.target) * (1 - camera.distance / old) * SIMD3(1, 1, 0) }
        }
    }

    func setView(_ name: String) {
        var to = MockCamera.preset(name, bed: scene.bed)
        to.target = camera.target
        to.distance = camera.distance
        animation = (camera, to, CACurrentMediaTime())
    }

    func zoom(to what: String) {
        var lo = SIMD3<Float>(0, 0, 0), hi = scene.bed * SIMD3(1, 1, 0.3)
        let objs = what == "selection" ? scene.objects.filter { scene.selection.contains($0.id) } : (what == "all" ? scene.objects : [])
        if !objs.isEmpty {
            lo = objs.map(\.worldMin).reduce(SIMD3(repeating: .greatestFiniteMagnitude), simd_min)
            hi = objs.map(\.worldMax).reduce(SIMD3(repeating: -.greatestFiniteMagnitude), simd_max)
        }
        animation = (camera, fitted(camera, to: (lo, hi)), CACurrentMediaTime())
    }

    private func fitted(_ c: MockCamera, to box: (SIMD3<Float>, SIMD3<Float>)) -> MockCamera {
        var c = c
        c.target = (box.0 + box.1) / 2
        let radius = max(10, simd_length(box.1 - box.0) / 2)
        let aspect = Float(size.width / size.height)
        let fov = aspect < 1 ? 2 * atan(tan(c.fovy / 2) * aspect) : c.fovy
        c.distance = radius / sin(fov / 2) * 1.05
        return c
    }

    // MARK: Picking and dragging

    private func ray(_ x: CGFloat, _ y: CGFloat) -> (SIMD3<Float>, SIMD3<Float>) {
        let ndc = SIMD2(Float(2 * x / size.width - 1), Float(1 - 2 * y / size.height))
        let inv = (camera.projection(aspect: Float(size.width / size.height)) * camera.view()).inverse
        let p0 = inv * SIMD4(ndc.x, ndc.y, 0, 1), p1 = inv * SIMD4(ndc.x, ndc.y, 1, 1)
        let a = SIMD3(p0.x, p0.y, p0.z) / p0.w, b = SIMD3(p1.x, p1.y, p1.z) / p1.w
        return (a, simd_normalize(b - a))
    }

    private func hitObject(_ x: CGFloat, _ y: CGFloat) -> (index: Int, t: Float)? {
        let (o, d) = ray(x, y)
        var best: (Int, Float)?
        for (i, obj) in scene.objects.enumerated() {
            let inv = SIMD3<Float>(1, 1, 1) / d
            let t0 = (obj.worldMin - o) * inv, t1 = (obj.worldMax - o) * inv
            let tmin = simd_reduce_max(simd_min(t0, t1)), tmax = simd_reduce_min(simd_max(t0, t1))
            if tmax >= max(tmin, 0), best == nil || tmin < best!.1 { best = (i, tmin) }
        }
        return best.map { (index: $0.0, t: $0.1) }
    }

    private func planePoint(_ x: CGFloat, _ y: CGFloat) -> SIMD3<Float>? {
        let (o, d) = ray(x, y)
        guard abs(d.z) > 1e-5 else { return nil }
        let t = -o.z / d.z
        return t > 0 ? o + d * t : nil
    }

    func pickAt(x: CGFloat, y: CGFloat) -> [String: Any] {
        if !preview, let hit = hitObject(x, y) {
            let (o, d) = ray(x, y), p = o + d * hit.t
            return ["kind": "object", "hit": true, "obj": hit.index, "inst": 0, "vol": -1, "plate": 0,
                    "point": [Double(p.x), Double(p.y), Double(p.z)]]
        }
        if let p = planePoint(x, y), p.x >= 0, p.y >= 0, p.x <= scene.bed.x, p.y <= scene.bed.y {
            return ["kind": "plate", "hit": false, "plate": 0]
        }
        return ["kind": "empty", "hit": false, "plate": 0]
    }

    func dragStartAt(x: CGFloat, y: CGFloat) -> Bool {
        guard !preview, let hit = hitObject(x, y), let p = planePoint(x, y) else { return false }
        // As the core's drag_start (round5b-core, the desktop's mouse-down): an unselected object
        // becomes the selection, then moves. The commit's project.state carries it to the app.
        let id = scene.objects[hit.index].id
        if !scene.selection.contains(id) { scene.selection = [id] }
        // (no undo step here: the app's commit, selection.translate, takes it, as on the core)
        var origins: [Int: SIMD3<Float>] = [:]
        for o in scene.objects where scene.selection.contains(o.id) { origins[o.id] = o.offset }
        drag = (p, origins)
        return true
    }

    func dragMoveTo(x: CGFloat, y: CGFloat) {
        guard let drag, let p = planePoint(x, y) else { return }
        var delta = (p - drag.start) * SIMD3(1, 1, 0)
        if shift { delta = (delta / 5).rounded(.toNearestOrAwayFromZero) * 5 }   // Shift snaps to 5 mm
        for i in scene.objects.indices {
            if let origin = drag.origins[scene.objects[i].id] { scene.objects[i].offset = origin + delta }
        }
    }

    /// As the core (round 5 contract): the drag only moved the picture; the result is the move
    /// for the app to commit through selection.translate (one undo step, "Move Object").
    func dragEnd() -> [String: Any] {
        guard let d = drag else { return [:] }
        drag = nil
        var delta = SIMD3<Float>(repeating: 0)
        for i in scene.objects.indices {
            if let origin = d.origins[scene.objects[i].id] { delta = scene.objects[i].offset - origin; scene.objects[i].offset = origin }
        }
        scene.changed()
        let dv = [Double(delta.x), Double(delta.y), 0]
        return ["delta": dv, "commit": ["command": Cmd.selectionTranslate, "args": ["delta": dv]]]
    }

    func hoverAt(x: CGFloat, y: CGFloat) {
        scene.hovered = (x.isNaN || preview) ? nil : hitObject(x, y).map { scene.objects[$0.index].id }
    }

    // The app draws its own native layer slider, so the in-view one is not used.
    func layersPressAt(x: CGFloat, y: CGFloat, action: Int) -> Bool { false }
    func layersMoveTo(x: CGFloat, y: CGFloat) {}
    func layersRelease() {}

    // MARK: Mode and overlays

    func setPreview(_ on: Bool, plate: Int) {
        setPreview(on, plate: plate, shown: on)
    }

    /// Core 041e321 (T26): `shown` replaces slice.preview_shown; the mock keeps no auto re-slice.
    func setPreview(_ on: Bool, plate: Int, shown: Bool) {
        preview = on
        if on { scene.hovered = nil }
    }

    func previewSet(_ args: [String: Any]) {
        let top = max(0, scene.layerCount - 1)
        if let r = args["layer_range"] as? [NSNumber], r.count == 2 {
            scene.layerRange = (min(top, max(0, r[0].intValue)), min(top, max(0, r[1].intValue)))
        } else if args["layer_min"] != nil || args["layer_max"] != nil {
            scene.layerRange = (min(top, max(0, JSON.int(args, "layer_min"))), min(top, max(0, JSON.int(args, "layer_max", top))))
        }
    }

    func overlay() -> [String: Any] {
        ["preview": preview, "layer_range": [scene.layerRange.0, scene.layerRange.1], "layers": scene.layerCount,
         "hover": scene.hovered.flatMap { id in scene.objects.firstIndex { $0.id == id } } ?? -1,
         "frames": frameCount, "mock": true]
    }

    func setUIScale(_ scale: CGFloat) {}
    func setSafeInsetsTop(_ top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {}
    func setShift(_ down: Bool) { shift = down }
    func setControl(_ down: Bool) {}
    func centerOfMassTapAt(x: CGFloat, y: CGFloat) -> Bool { false }
    func navigatorTouchAt(x: CGFloat, y: CGFloat, action: Int) -> Bool { false }
    func paintTapAt(x: CGFloat, y: CGFloat) -> Bool { false }

    // MARK: Geometry buffers

    private func rebuildBuffers() {
        guard let device else { return }
        if builtBed != scene.bed {
            builtBed = scene.bed
            plate = makeColored(device, plateTriangles())
            lines = makeColored(device, lineVertices())
        }
        if cube == nil { cube = makeMesh(device, MockMesh.cube(30)) }
        let ids = Set(scene.objects.map(\.id))
        for id in meshes.keys where !ids.contains(id) { meshes[id] = nil }
        for o in scene.objects where meshes[o.id] == nil { meshes[o.id] = makeMesh(device, o.mesh) }
    }

    private func makeMesh(_ device: MTLDevice, _ mesh: MockMesh) -> (buffer: MTLBuffer, count: Int)? {
        guard !mesh.vertices.isEmpty,
              let b = device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * 4, options: .storageModeShared) else { return nil }
        return (b, mesh.vertices.count / 6)
    }

    private func makeColored(_ device: MTLDevice, _ v: [Float]) -> (buffer: MTLBuffer, count: Int)? {
        guard !v.isEmpty, let b = device.makeBuffer(bytes: v, length: v.count * 4, options: .storageModeShared) else { return nil }
        return (b, v.count / 7)
    }

    private func plateTriangles() -> [Float] {
        let w = scene.bed.x, d = scene.bed.y, c: [Float] = [0.74, 0.75, 0.77, 1]
        let p: [[Float]] = [[0, 0, -0.05], [w, 0, -0.05], [w, d, -0.05], [0, 0, -0.05], [w, d, -0.05], [0, d, -0.05]]
        return p.flatMap { $0 + c }
    }

    private func lineVertices() -> [Float] {
        var v: [Float] = []
        func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: [Float]) { v += [a.x, a.y, a.z] + c + [b.x, b.y, b.z] + c }
        let w = scene.bed.x, d = scene.bed.y, h = scene.bed.z
        let minor: [Float] = [0.64, 0.65, 0.67, 1], major: [Float] = [0.52, 0.53, 0.56, 1]
        var x: Float = 10
        while x < w { line(SIMD3(x, 0, 0), SIMD3(x, d, 0), Int(x) % 50 == 0 ? major : minor); x += 10 }
        var y: Float = 10
        while y < d { line(SIMD3(0, y, 0), SIMD3(w, y, 0), Int(y) % 50 == 0 ? major : minor); y += 10 }
        let border: [Float] = [0.35, 0.36, 0.38, 1], volume: [Float] = [0.55, 0.56, 0.60, 0.55]
        let c = [SIMD3<Float>(0, 0, 0), SIMD3(w, 0, 0), SIMD3(w, d, 0), SIMD3(0, d, 0)]
        for i in 0..<4 {
            line(c[i], c[(i + 1) % 4], border)
            line(c[i] + SIMD3(0, 0, h), c[(i + 1) % 4] + SIMD3(0, 0, h), volume)
            line(c[i], c[i] + SIMD3(0, 0, h), volume)
        }
        line(SIMD3(0, 0, 0.05), SIMD3(40, 0, 0.05), [0.90, 0.20, 0.20, 1])
        line(SIMD3(0, 0, 0.05), SIMD3(0, 40, 0.05), [0.20, 0.75, 0.25, 1])
        line(SIMD3(0, 0, 0.05), SIMD3(0, 0, 40), [0.20, 0.40, 0.90, 1])
        return v
    }
}

extension MockViewport {
    /// The precompiled default.metallib (Xcode builds MockShaders.metal with the Metal Toolchain).
    /// Debug builds can compile the bundled source at run time instead, for shader edits without a
    /// rebuild: launch with `-orcaRuntimeShaders YES` (the source is copied by app-copy-resources.sh).
    static func shaderLibrary(_ device: any MTLDevice) -> MTLLibrary? {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "orcaRuntimeShaders"),
           let url = Bundle.main.url(forResource: "MockShaders", withExtension: "metal", subdirectory: "DebugShaders"),
           let src = try? String(contentsOf: url, encoding: .utf8) {
            do {
                let lib = try device.makeLibrary(source: src, options: nil)
                log("mock viewport: shaders compiled at run time (debug)")
                return lib
            } catch { log("mock viewport: runtime shader compile failed: \(error)") }
        }
        #endif
        guard let lib = device.makeDefaultLibrary(), lib.functionNames.contains("mesh_vertex") else {
            log("mock viewport: default.metallib is missing from the bundle")
            return nil
        }
        return lib
    }
}

/// Matches `Uniforms` in MockShaders.metal.
struct Uniforms {
    var viewProj: float4x4
    var model: float4x4
    var color: SIMD4<Float>
    var params: SIMD4<Float>
    var eye: SIMD4<Float>
}
