import Combine
import GameController
import SwiftUI
import UIKit

/// Touch vs Mac density (Docs/UI-ADAPTATION.md "Density", tightened 2026-11-03): controls are
/// drawn smaller than Apple's 44 pt touch target, and the target is kept with an invisible hit
/// area (`hitArea(_:)`):
///
/// |                         | Touch                 | Mac (pointer in use) |
/// |-------------------------|-----------------------|----------------------|
/// | rows, pickers, buttons  | 34–36 pt visible      | 26–28 pt             |
/// | hit area                | ≥ 44 pt               | = visible            |
/// | toolbar glyph           | 21 pt                 | 18 pt                |
/// | sidebar width           | 320 pt                | 300 pt               |
/// | sidebar text            | 15 pt, 13 secondary   | 13 pt, 11 secondary  |
/// | top bar                 | 48 pt                 | 40 pt                |
///
/// Every size goes through UIFontMetrics, so Dynamic Type / accessibility text sizes still scale.
struct Density: Equatable {
    let isMac: Bool
    /// The content size category the sizes were computed for (a new category = a new value).
    var category: UIContentSizeCategory = .large
    static let touch = Density(isMac: false)
    static let mac = Density(isMac: true)

    private func scaled(_ v: CGFloat) -> CGFloat {
        UIFontMetrics.default.scaledValue(for: v, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }

    /// List rows, preset combos, section headers (visible height).
    var row: CGFloat { scaled(isMac ? 27 : 35) }
    /// Toolbar and top-bar buttons, tabs, side buttons (visible size).
    var tool: CGFloat { scaled(isMac ? 28 : 36) }
    /// The touch target: at least 44 pt with touch; with a pointer it is the visible size.
    var hit: CGFloat { isMac ? tool : max(44, tool) }
    /// Orca icon glyph inside a tool button.
    var icon: CGFloat { scaled(isMac ? 18 : 21) }
    /// Small glyphs inside rows (sidebar header icons, settings tab icons).
    var smallIcon: CGFloat { scaled(isMac ? 15 : 18) }
    var topBar: CGFloat { scaled(isMac ? 40 : 48) }
    var sectionHeader: CGFloat { row }
    var font: CGFloat { scaled(isMac ? 13 : 15) }
    var smallFont: CGFloat { scaled(isMac ? 11 : 13) }
    var pad: CGFloat { isMac ? 8 : 10 }
    var sidebarWidth: CGFloat { isMac ? 300 : 320 }
    var controlSize: ControlSize { isMac ? .small : .regular }
}

extension View {
    /// Keeps the visible size and enlarges only the invisible hit area to the density's target
    /// (44 pt with touch): the visible control stays compact, the finger still hits it.
    func hitArea(_ d: Density, visible: CGFloat? = nil) -> some View {
        let grow = max(0, d.hit - (visible ?? d.tool)) / 2
        return contentShape(Rectangle().inset(by: -grow))
    }
}

@MainActor
final class DensityModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case auto = "Auto", touch = "Touch", mac = "Mac"
        var id: String { rawValue }
    }

    static let shared = DensityModel()
    private static let key = "InterfaceDensity"

    @Published var mode: Mode { didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.key); update() } }
    /// A mouse or trackpad is connected (GameController's GCMouse covers both) or was just used.
    @Published private(set) var pointerInUse = false
    @Published private(set) var current: Density = .touch
    private var observers: [NSObjectProtocol] = []

    private init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: Self.key) ?? "") ?? .auto
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setPointer(true) }
        })
        observers.append(nc.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setPointer(!GCMouse.mice().isEmpty) }
        })
        // Dynamic Type: recompute the sizes when the text size changes.
        observers.append(nc.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        })
        pointerInUse = !GCMouse.mice().isEmpty
        update()
    }

    /// Called by the input router when an indirect pointer (mouse/trackpad) event arrives.
    func pointerUsed() { if !pointerInUse { setPointer(true) } }

    private func setPointer(_ on: Bool) { pointerInUse = on; update() }

    private func update() {
        let mac: Bool
        switch mode {
        case .auto: mac = pointerInUse
        case .touch: mac = false
        case .mac: mac = true
        }
        let d = Density(isMac: mac, category: UIApplication.shared.preferredContentSizeCategory)
        if d != current { current = d }
    }
}

/// One of Orca's own icons (resources/images, imported by Scripts/app-import-icons.sh into
/// Assets.xcassets/OrcaIcons with upstream's dark-mode colours). Disabled icons are dimmed, as
/// upstream's toolbar greys out unavailable items.
struct OrcaIcon: View {
    let name: String
    var size: CGFloat
    var enabled = true

    init(_ name: String, size: CGFloat, enabled: Bool = true) {
        self.name = name
        self.size = size
        self.enabled = enabled
    }

    var body: some View {
        Image(name)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .opacity(enabled ? 1 : 0.35)
            .accessibilityHidden(true)
    }
}

extension UIImage {
    /// One of Orca's icons at `side` points for UIKit's bars, which show an image at its own size. The light and the
    /// dark picture are in one asset, so the icon follows the appearance as OrcaIcon does.
    static func orcaIcon(_ name: String, side: CGFloat, alpha: CGFloat = 1) -> UIImage? {
        let asset = UIImageAsset(), rect = CGRect(x: 0, y: 0, width: side, height: side)
        // The scale belongs to the registration: without it the asset hands the picture back at 1x, twice the size.
        let format = UIGraphicsImageRendererFormat.preferred()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.displayScale = format.scale }
            guard let src = UIImage(named: name, in: nil, compatibleWith: traits) else { return nil }
            let img = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in src.draw(in: rect, blendMode: .normal, alpha: alpha) }
            asset.register(img.withRenderingMode(.alwaysOriginal), with: traits)
        }
        return asset.image(with: UITraitCollection.current.modifyingTraits { $0.displayScale = format.scale })
    }
}

/// The glass of the panels, notices and sliders that float over the 3D view. In dark mode it is tinted as dark as the
/// desktop's panels: plain glass over the grey background is too light for white text and blue links.
private struct CanvasGlass<S: Shape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S
    let interactive: Bool

    func body(content: Content) -> some View {
        content.glassEffect(Glass.regular.tint(scheme == .dark ? Color(red: 0.12, green: 0.12, blue: 0.14).opacity(0.7) : nil)
            .interactive(interactive), in: shape)
    }
}

extension View {
    func canvasGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(CanvasGlass(shape: shape, interactive: interactive))
    }
}
