import UIKit

/// T79: the iPad's light or dark appearance in the 3D view: background, bed and grid, in Prepare and Preview, and back; the toolbar's icons, and (T80) their contrast on the screen. FLOW_ONLY=t79.
extension ScriptedFlow {
    static let t79Steps = ["t79-dark", "t79-preview", "t79-light", "t79-icons", "t79-contrast"]

    static func partCT79(_ vc: MainViewController) async {
        let app = vc.app
        guard t79Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock, let window = vc.view.window else {
            for s in t79Steps where want(s) { check(s, app.engine.isMock, "mock engine, or no window") }
            return
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        let was = window.overrideUserInterfaceStyle
        let cube = NSTemporaryDirectory() + "t79-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        _ = await wait(10) { !app.objects.isEmpty }
        vc.win.tab = .prepare
        /// The share of the screen in the 3D view's dark and light background colours (84, 84, 90 and 231, 231, 231).
        func shares(_ name: String) async -> (dark: Double, light: Double) {
            try? await Task.sleep(for: .milliseconds(900))
            await screen(name)
            guard let s = shot(name) else { return (0, 0) }
            func near(_ r: Int, _ g: Int, _ b: Int) -> Double {
                Double(s.count { abs($0 - r) < 5 && abs($1 - g) < 5 && abs($2 - b) < 5 }) / Double(s.w * s.h)
            }
            return (near(84, 84, 90), near(231, 231, 231))
        }
        func text(_ p: (dark: Double, light: Double)) -> String { String(format: "dark background %.1f %%, light %.1f %% of the screen", p.dark * 100, p.light * 100) }

        window.overrideUserInterfaceStyle = .dark
        let d = await shares("t79-dark")
        let darkBar = barContrast("t79-dark", window)
        check("t79-dark", app.dark == true && d.dark > 0.1 && d.light < 0.02, text(d))

        app.slicePlate(); _ = await wait(3) { app.slice.isRunning }; _ = await wait(240) { !app.slice.isRunning }
        vc.win.tab = .preview
        let p = await shares("t79-preview")
        check("t79-preview", p.dark > 0.1 && p.light < 0.02, text(p))

        vc.win.tab = .prepare
        window.overrideUserInterfaceStyle = .light
        let l = await shares("t79-light")
        let lightBar = barContrast("t79-light", window)
        check("t79-light", app.dark == false && l.light > 0.1 && l.dark < 0.02, text(l))
        window.overrideUserInterfaceStyle = was

        // The toolbar's icons: the density's size in both appearances, light strokes on dark glass, dark ones on light
        let side = DensityModel.shared.current.icon
        let icon = CanvasController.glyph("toolbar_move")
        func look(_ style: UIUserInterfaceStyle) -> (size: CGSize, brightness: Double) {
            let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.displayScale = window.traitCollection.displayScale }
            guard let img = icon?.imageAsset?.image(with: traits), let cg = img.cgImage else { return (.zero, 0) }
            var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let c = CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let solid = stride(from: 0, to: px.count, by: 4).filter { px[$0 + 3] > 200 }
            return (img.size, solid.isEmpty ? 0 : solid.map { Double(Int(px[$0]) + Int(px[$0 + 1]) + Int(px[$0 + 2])) / 3 }.reduce(0, +) / Double(solid.count))
        }
        let dk = look(.dark), lt = look(.light), want = CGSize(width: side, height: side)
        check("t79-icons", icon?.size == want && dk.size == want && lt.size == want && dk.brightness > 140 && lt.brightness < 110,
              String(format: "icon %.0f pt (density %.0f), brightness %.0f on dark, %.0f on light", icon?.size.width ?? 0, side, dk.brightness, lt.brightness))

        // T80: WCAG contrast of what the screen shows (a half-size JPEG, so hairlines read lower than they are)
        let bars = [darkBar, lightBar]
        check("t79-contrast", bars.allSatisfy { $0.tools >= 4 && $0.icon >= 3 && $0.label >= 4.5 },
              zip(["dark", "light"], bars).map { String(format: "%@: %d tools, faintest icon %.1f (%@), faintest name %.1f", $0, $1.tools, $1.icon, $1.faint, $1.label) }.joined(separator: "; "))
    }

    /// The lowest contrast among the canvas toolbar's icons and among their names in a screenshot: each one's strongest
    /// 3 % of pixels against its median.
    private static func barContrast(_ name: String, _ window: UIWindow) -> (tools: Int, icon: Double, faint: String, label: Double) {
        guard let s = shot(name) else { return (0, 0, "-", 0) }
        var buttons: [UIButton] = []
        func walk(_ v: UIView) {
            if let b = v as? UIButton, b.accessibilityIdentifier?.hasPrefix("tool-") == true, b.isEnabled, !b.isHidden { buttons.append(b) }
            v.subviews.forEach(walk)
        }
        walk(window)
        // The window's coordinates stay portrait in the Simulator's landscape: turned to the screenshot's
        let turned = (s.w > s.h) != (window.bounds.width > window.bounds.height)
        let full = turned ? CGSize(width: window.bounds.height, height: window.bounds.width) : window.bounds.size
        func place(_ v: UIView) -> CGRect {
            let r = v.convert(v.bounds, to: nil)
            return turned ? CGRect(x: r.minY, y: window.bounds.width - r.maxX, width: r.height, height: r.width) : r
        }
        func contrast(_ r: CGRect) -> Double {
            func light(_ i: Int) -> Double {
                let c = (0..<3).map { k -> Double in let v = Double(s.px[i + k]) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
            }
            let fx = CGFloat(s.w) / full.width, fy = CGFloat(s.h) / full.height
            var all: [Double] = []
            for y in max(0, Int(r.minY * fy))..<max(0, min(s.h, Int(r.maxY * fy))) {
                for x in max(0, Int(r.minX * fx))..<max(0, min(s.w, Int(r.maxX * fx))) { all.append(light((y * s.w + x) * 4)) }
            }
            guard all.count > 60 else { return 0 }
            all.sort()
            let mid = all[all.count / 2], lo = all[all.count * 3 / 100], hi = all[all.count * 97 / 100]
            return max((hi + 0.05) / (mid + 0.05), (mid + 0.05) / (lo + 0.05))
        }
        var icon = 99.0, faint = "-", label = 99.0
        for b in buttons {
            guard let i = b.imageView, let t = b.titleLabel else { continue }
            let c = contrast(place(i))
            if c < icon { icon = c; faint = b.accessibilityIdentifier ?? "-" }
            label = min(label, contrast(place(t)))
        }
        return (buttons.count, icon, faint, label)
    }
}
