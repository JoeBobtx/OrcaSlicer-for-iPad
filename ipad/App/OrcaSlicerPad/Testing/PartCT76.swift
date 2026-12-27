import SwiftUI
import UIKit

/// T76: touch: a finger's target of 44 pt around the small buttons, and iPadOS's three-finger undo and redo. FLOW_ONLY=t76.
extension ScriptedFlow {
    static let t76Steps = ["t76-room", "t76-hit", "t76-look", "t76-undo", "t76-fingers", "t76-cards", "t76-screens", "t76-sheets"]

    static func partCT76(_ vc: MainViewController) async {
        let app = vc.app, canvas = vc.canvas, density = DensityModel.shared, was = density.mode
        guard t76Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t76Steps where want(s) { check(s, true, "mock engine: no project to undo") }
            return
        }
        func settle(_ ms: Int = 700) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        _ = await wait(6) { vc.presentedViewController == nil }
        density.mode = .touch
        defer { density.mode = was }

        // The rule: 44 pt where there is room, half the gap beside a neighbour, none between rows that touch.
        let one = HitRoom.room(for: CGRect(x: 100, y: 100, width: 20, height: 20), among: [])
        let pair = HitRoom.room(for: CGRect(x: 100, y: 100, width: 20, height: 20), among: [CGRect(x: 130, y: 100, width: 20, height: 20)])
        let row = HitRoom.room(for: CGRect(x: 0, y: 35, width: 300, height: 35),
                               among: [CGRect(x: 0, y: 0, width: 300, height: 35), CGRect(x: 0, y: 70, width: 300, height: 35)])
        let inside = HitRoom.room(for: CGRect(x: 10, y: 45, width: 18, height: 18), among: [CGRect(x: 0, y: 35, width: 300, height: 35)])
        check("t76-room", one == EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12) && pair.trailing == 5 && pair.leading == 19
              && row == EdgeInsets() && inside.leading == 13, "alone \(one); beside one \(pair); between rows \(row); in a row \(inside)")

        // A 20 pt button in the window: hit 20 pt from its middle with touch, not with a pointer.
        func host<V: View>(_ v: V, _ size: CGSize) -> UIHostingController<some View> {
            let h = UIHostingController(rootView: v.frame(width: size.width, height: size.height))
            h.view.backgroundColor = .clear
            h.view.frame = CGRect(origin: CGPoint(x: vc.view.bounds.midX, y: vc.view.bounds.midY), size: size)
            vc.addChild(h); vc.view.addSubview(h.view); h.didMove(toParent: vc)
            return h
        }
        // The view under the button takes what the button does not.
        let h = host(ZStack { T76Under(); Button { } label: { Color.red.frame(width: 20, height: 20) }.buttonStyle(.pointer) }, CGSize(width: 120, height: 120))
        func hits(_ d: CGFloat) -> Bool {
            guard let v = h.view.hitTest(CGPoint(x: 60 + d, y: 60), with: nil) else { return false }
            return !(v is T76Under.Pad)
        }
        await settle()
        let touch = [0, 8, 20, 24].map { hits($0) }
        density.mode = .mac; await settle()
        let mouse = [0, 8, 20, 24].map { hits($0) }
        density.mode = .touch; await settle()
        h.view.removeFromSuperview(); h.removeFromParent()
        check("t76-hit", touch == [true, true, true, false] && mouse == [true, true, false, false],
              "hit at 0, 8, 20, 24 pt from the middle: touch \(touch), pointer \(mouse)")

        // A disabled button looks as `.plain` draws it.
        func level<S: PrimitiveButtonStyle>(_ s: S, disabled: Bool) async -> Double {
            let size = CGSize(width: 40, height: 40)
            let h = host(ZStack { Color.white; Button { } label: { Image(uiImage: t76Black()) }.buttonStyle(s).disabled(disabled) }, size)
            await settle(300)
            var px = [UInt8](repeating: 0, count: 4)
            let img = UIGraphicsImageRenderer(size: size).image { _ in h.view.drawHierarchy(in: h.view.bounds, afterScreenUpdates: true) }
            let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            if let g = img.cgImage?.cropping(to: CGRect(x: g(img, 20), y: g(img, 20), width: 1, height: 1)) { c?.draw(g, in: CGRect(x: 0, y: 0, width: 1, height: 1)) }
            h.view.removeFromSuperview(); h.removeFromParent()
            return 1 - Double(px[0]) / 255
        }
        func g(_ i: UIImage, _ v: CGFloat) -> CGFloat { v * i.scale }
        let plain = [await level(.plain, disabled: false), await level(.plain, disabled: true)]
        let ours = [await level(.pointer, disabled: false), await level(.pointer, disabled: true)]
        check("t76-look", zip(plain, ours).allSatisfy { abs($0 - $1) < 0.06 }, "a black label, enabled and disabled: plain \(plain), pointer \(ours)")

        // The first responder's undo manager is the app's.
        let cube = NSTemporaryDirectory() + "t76cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        func load() async {
            _ = await app.run("project.new", ["skip_confirm": true])
            _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": false])
            vc.win.tab = .prepare; vc.win.gizmo = nil
            _ = await wait(5) { app.objects.count == 1 && app.canUndo }
            await settle()
        }
        await load()
        let mine = canvas.undoManager === vc.appUndo && vc.undoManager === vc.appUndo
        let m = vc.appUndo, could = [m.canUndo, m.canRedo]
        m.undo(); let gone = await wait(5) { app.objects.isEmpty && app.canRedo }
        let after = m.canRedo
        m.redo(); let back = await wait(5) { app.objects.count == 1 }
        vc.win.tab = .device; await settle()
        let device = m.canUndo
        vc.win.tab = .prepare; await settle()
        check("t76-undo", mine && could == [true, false] && gone && after && back && !device,
              "the 3D view's undo manager is the app's \(mine), can undo and redo \(could); undone \(gone), redone \(back); in Device \(device)")

        // Three fingers move nothing in the 3D view; the swipe is the system's.
        await load()
        canvas.zoom(to: "plate"); await settle(900)
        let c = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        /// Where the cube is drawn: 225 points around the middle, picked.
        func look() -> [Int] {
            (0..<225).filter { i in
                let x = c.x + CGFloat(i % 15 - 7) * 24, y = c.y + CGFloat(i / 15 - 7) * 24
                return JSON.string(canvas.viewport!.pickAt(x: x, y: y), "kind") == "object"
            }
        }
        let from = look()
        let t = SyntheticTouch(canvas)
        for s in 0..<3 { t.down(s, at: CGPoint(x: c.x + 80, y: c.y + CGFloat(s) * 70 - 70)); await SyntheticTouch.pause(8) }
        for i in 1...12 {
            t.move(Dictionary(uniqueKeysWithValues: (0..<3).map { ($0, CGPoint(x: c.x + 80 - CGFloat(i) * 16, y: c.y + CGFloat($0) * 70 - 70)) }))
            await SyntheticTouch.pause(12)
        }
        for s in 0..<3 { t.up(s) }
        await settle(900)
        let to = look()
        log("t76: after the swipe \(app.objects.count) objects (0: the system's gesture took the made-up touches)")
        check("t76-fingers", from == to && !from.isEmpty && from.count < 225 && canvas.router!.fingers == 0, "the cube under \(from.count) of 225 points before, \(to.count) after, the same ones \(from == to); \(t.problem)")

        // Beside a narrow notice under a wide one the 3D view gets the touch; the cards keep theirs.
        let old = (app.sharedProfiles, app.outsideWarning)
        app.sharedProfiles = .init(text: "Shared profiles are available for this printer, made by others.", hypertext: "Browse shared profiles",
                                   dontShow: "Don't show again", url: "", printer: "")
        app.outsideWarning = "Test"
        func hit(_ p: CGPoint) -> UIView? { canvas.window?.hitTest(canvas.convert(p, to: nil), with: nil) }
        func card(_ id: String) -> CGRect? { FlowTargets.shared.frame(id, in: canvas) }
        _ = await wait(5) { card("shared-profiles") != nil && card("outside-warning") != nil }
        await settle()
        if let wide = card("shared-profiles"), let slim = card("outside-warning") {
            let beside = hit(CGPoint(x: slim.minX - 20, y: slim.midY))
            let on = [CGPoint(x: wide.midX, y: wide.midY), CGPoint(x: slim.minX + 6, y: slim.midY), CGPoint(x: slim.maxX - 6, y: slim.midY)]
                .filter { hit($0) !== canvas }.count
            check("t76-cards", wide.width > slim.width + 60 && beside === canvas && on == 3,
                  "wide \(wide.integral), narrow \(slim.integral); beside it: \(beside.map { "\(type(of: $0))" } ?? "nothing"); \(on) of 3 points on the cards")
        } else { check("t76-cards", false, "the test notices are not shown") }
        await screen("t76-cards")
        (app.sharedProfiles, app.outsideWarning) = old

        // The buttons of the main screens, as a finger meets them.
        await load()
        app.select(object: app.objects.first!.id); await settle()
        var small: [String] = [], total = 0, rows = 0
        func audit(_ name: String) async {
            await settle(1200)
            let front: UIView = vc.topPresenter.view   // under a sheet only the sheet's own buttons count
            for b in HitRoom.shared.buttons() where b.view.isDescendant(of: front) {
                let r = front.convert(b.view.bounds, from: b.view)
                guard front.bounds.intersects(r) else { continue }
                total += 1
                let g = b.view.grow, w = b.frame.width + g.leading + g.trailing, h = b.frame.height + g.top + g.bottom
                let low = name == "preview" && b.frame.width > 200 ? 27.5 : 34.5   // the legend's line types: 28 pt, the full width
                if h < 43.5, h >= low { rows += 1 }   // rows of a list that touch: the full width, 35 pt high
                if w < 43.5 || h < low { small.append("\(name) \(Int(r.minX)),\(Int(r.minY)) \(Int(b.frame.width))x\(Int(b.frame.height)) -> \(Int(w))x\(Int(h))") }
            }
            await screen("t76-\(name)")
        }
        vc.win.sidebarShown = true
        await audit("prepare")
        vc.openGizmo("Support painting"); await audit("paint")
        for g in CanvasTool.all.filter({ $0.built }).compactMap(\.gizmo) {
            vc.win.gizmo = nil; await settle(200); app.select(object: app.objects.first!.id); vc.openGizmo(g)
            await audit(g.replacingOccurrences(of: " ", with: "-"))
        }
        vc.win.gizmo = nil
        vc.win.tab = .design; await audit("design")
        vc.win.tab = .device; await audit("device")
        vc.win.tab = .project; await audit("project")
        vc.win.tab = .prepare; await settle()
        for s in small { log("t76 small: \(s)") }
        check("t76-screens", total > 60 && small.isEmpty, "\(total) buttons, \(small.count) with a target under 44 pt; \(rows) rows of 35 to 43 pt that touch the next one")
        // Home, Preview and the sheets: the same measure
        small = []; total = 0; rows = 0
        vc.win.tab = .home; await audit("home")
        app.slicePlate(); _ = await wait(3) { app.slice.isRunning }; _ = await wait(240) { !app.slice.isRunning }
        vc.win.tab = .preview; await audit("preview")
        vc.win.tab = .prepare; await settle()
        app.select(object: app.objects.first!.id); await settle(300)
        let sheets: [(String, () -> Void)] = [
            ("print", { vc.showSettings(.print) }), ("filament", { vc.showSettings(.filament) }), ("printer", { vc.showSettings(.printer) }),
            ("preferences", { vc.showPreferences() }), ("shortcuts", { vc.perform(.keyboardShortcuts) }), ("about", { vc.perform(.about) }),
            ("physical", { vc.showSheet(PhysicalPrinterView(), id: "physicalPrinter") }), ("send", { vc.showSheet(SendDialogView(), id: "sendDialog") }),
            ("printers", { vc.showSheet(PrinterSelectionView(), id: "printerSelection", style: .pageSheet) }),
            ("plate", { vc.showSheet(PlateSettingsSheet(plate: app.currentPlate), id: "plateSettings") }),
            ("queue", { vc.perform(.printHostQueue) }), ("troubleshoot", { vc.perform(.troubleshoot) }), ("network", { vc.perform(.networkTest) }),
            ("folder", { vc.perform(.showConfigFolder) }), ("cal-temp", { vc.perform(.calTemperature) }), ("cal-pa", { vc.perform(.calPressureAdvance) }),
            ("bundles", { vc.showSheet(PresetBundleView(), id: "presetBundle") }), ("new-printer", { vc.actions.openCreatePrinter() }),
            ("new-filament", { vc.actions.openCreateFilament() }), ("table", { vc.actions.openObjectTable() }),
        ]
        var unopened: [String] = []
        for (name, open) in sheets {
            open()
            if await wait(8, { vc.presentedViewController != nil }) { await audit("sheet-\(name)") } else { unopened.append(name) }
            vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil }
        }
        for s in small { log("t76 small: \(s)") }
        check("t76-sheets", total > 60 && small.isEmpty && unopened.isEmpty,
              "\(total) buttons, \(small.count) with a target under 44 pt; \(rows) rows of 28 to 43 pt; not opened: \(unopened.joined(separator: ", "))")
    }

    private static func t76Black() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { UIColor.black.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 20, height: 20)) }
    }
}

private struct T76Under: UIViewRepresentable {
    final class Pad: UIView {}
    func makeUIView(context: Context) -> Pad { Pad() }
    func updateUIView(_ v: Pad, context: Context) {}
}
