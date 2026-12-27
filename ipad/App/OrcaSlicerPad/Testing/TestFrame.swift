import UIKit

/// Scripted-flow only: hosts the window's MainViewController so the flow can emulate a narrow
/// or short window when the Simulator runs apps full screen (no Stage Manager window to resize).
/// The hosted controller gets a real, smaller view and the size classes such a window would
/// have (horizontal compact below ~678 pt, vertical compact below ~550 pt), so the tiers, the
/// split view's collapse and ViewThatFits behave as in a small window. Only system sheets still
/// use the whole screen. The backdrop says it is simulated.
final class TestFrameController: UIViewController {
    let content: UIViewController
    private var sizeConstraints: [NSLayoutConstraint] = []
    private let note = UILabel()

    init(content: UIViewController) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.12, alpha: 1)
        note.text = "Simulated window\n(the Simulator runs apps full screen)"
        note.numberOfLines = 0
        note.textAlignment = .center
        note.textColor = UIColor(white: 0.6, alpha: 1)
        note.font = .systemFont(ofSize: 13, weight: .medium)
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(note)
        addChild(content)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content.view)
        content.didMove(toParent: self)
        NSLayoutConstraint.activate([
            note.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),
            note.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        setSize(width: nil, height: nil)
    }

    /// The window content turned 90° into a landscape-shaped view (screen height × screen width),
    /// for when iPadOS refuses programmatic rotation ("The current windowing mode does not allow
    /// for programmatic changes to interface orientation"). The host script turns the screenshot
    /// upright. System overlays (status bar, alerts, menus) stay in the device's orientation.
    private(set) var landscapeEmulated = false

    func setLandscapeEmulation(_ on: Bool) {
        landscapeEmulated = on
        NSLayoutConstraint.deactivate(sizeConstraints)
        content.traitOverrides.remove(UITraitHorizontalSizeClass.self)
        content.traitOverrides.remove(UITraitVerticalSizeClass.self)
        if on {
            content.view.transform = CGAffineTransform(rotationAngle: .pi / 2)
            sizeConstraints = [
                content.view.widthAnchor.constraint(equalTo: view.heightAnchor),
                content.view.heightAnchor.constraint(equalTo: view.widthAnchor),
                content.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                content.view.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ]
            NSLayoutConstraint.activate(sizeConstraints)
            note.isHidden = true
            setNeedsStatusBarAppearanceUpdate()
            view.layoutIfNeeded()
        } else {
            setSize(width: nil, height: nil)
        }
    }

    /// nil: the whole window in that dimension.
    func setSize(width w: CGFloat?, height h: CGFloat?) {
        NSLayoutConstraint.deactivate(sizeConstraints)
        landscapeEmulated = false
        content.view.transform = .identity
        sizeConstraints = [
            content.view.topAnchor.constraint(equalTo: view.topAnchor),
            content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            w.map { content.view.widthAnchor.constraint(equalToConstant: $0) } ?? content.view.widthAnchor.constraint(equalTo: view.widthAnchor),
            h.map { content.view.heightAnchor.constraint(equalToConstant: $0) } ?? content.view.heightAnchor.constraint(equalTo: view.heightAnchor),
        ]
        NSLayoutConstraint.activate(sizeConstraints)
        if let w, w < 678 { content.traitOverrides.horizontalSizeClass = .compact } else { content.traitOverrides.remove(UITraitHorizontalSizeClass.self) }
        if let h, h < 550 { content.traitOverrides.verticalSizeClass = .compact } else { content.traitOverrides.remove(UITraitVerticalSizeClass.self) }
        note.isHidden = w == nil && h == nil
        setNeedsStatusBarAppearanceUpdate()
        view.layoutIfNeeded()
    }

    override var childForStatusBarStyle: UIViewController? { content }
    /// The status bar stays in the device's (portrait) orientation; over the turned landscape
    /// content it would run down the left edge and cover the sidebar's first letters.
    override var prefersStatusBarHidden: Bool { landscapeEmulated }
    override var canBecomeFirstResponder: Bool { false }
}
