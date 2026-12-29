import UIKit

/// D55: the sidebar's trailing edge, dragged by a finger, the Pencil or a mouse to set the sidebar's width (the desktop's
/// sash between the sidebar and the 3D view). The split view's own divider moved within 300–360 pt only and shows
/// nothing to grab, so it is held at one width and this handle sets that width. Double tap: the standard width.
///
/// The view is 44 pt wide and starts 8 pt inside the sidebar, in the margin its rows keep free. A 20 pt strip takes
/// touches along the whole edge, and the full 44 pt around the grip at mid-height.
@MainActor
final class SidebarResizeHandle: UIView, UIPointerInteractionDelegate {
    weak var main: MainViewController?
    private let grip = UIView()
    private var startWidth: CGFloat = 0
    private static let inside: CGFloat = 8, strip: CGFloat = 20, gripRoom = CGSize(width: 44, height: 96)

    func attach(to split: UIView, in container: UIView, main: MainViewController) {
        self.main = main
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: split.topAnchor),
            bottomAnchor.constraint(equalTo: split.bottomAnchor),
            leftAnchor.constraint(equalTo: split.leftAnchor, constant: -Self.inside),
            widthAnchor.constraint(equalToConstant: Self.gripRoom.width),
        ])
        grip.isUserInteractionEnabled = false
        grip.layer.borderWidth = 0.5
        addSubview(grip)
        light(false)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        let twice = UITapGestureRecognizer(target: self, action: #selector(reset))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
        addInteraction(UIPointerInteraction(delegate: self))
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = "Sidebar width"
        accessibilityIdentifier = "sidebar-resize"
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: SidebarResizeHandle, _: UITraitCollection) in v.light(v.lit) }
    }

    /// Moves to the sidebar's edge (a transform, so it slides with the sidebar's own show and hide animation).
    func place(edge: CGFloat, shown: Bool) {
        transform = CGAffineTransform(translationX: shown ? edge : 0, y: 0)
        alpha = shown ? 1 : 0
        accessibilityElementsHidden = !shown
        accessibilityValue = "\(Int(edge)) points"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: 6, height: 56)
        grip.bounds.size = size
        grip.center = CGPoint(x: Self.inside + 1, y: bounds.midY)
        grip.layer.cornerRadius = size.width / 2
    }

    private var gripRect: CGRect {
        CGRect(x: 0, y: bounds.midY - Self.gripRoom.height / 2, width: Self.gripRoom.width, height: Self.gripRoom.height)
    }
    private var stripRect: CGRect { CGRect(x: 0, y: 0, width: Self.strip, height: bounds.height) }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        stripRect.contains(point) || gripRect.contains(point)
    }

    private var lit = false
    private func light(_ on: Bool) {
        lit = on
        grip.backgroundColor = on ? UIColor(Theme.accent) : .systemGray
        grip.layer.borderColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard let main else { return }
        switch g.state {
        case .began:
            startWidth = main.sidebarWidth
            light(true)
            fallthrough
        case .changed:
            main.resizeSidebar(startWidth + g.translation(in: superview).x, save: false)
        case .ended:
            light(false)
            main.resizeSidebar(main.sidebarWidth, save: true)
        case .cancelled, .failed:
            light(false)
            main.resizeSidebar(startWidth, save: true)
        default: break
        }
    }

    @objc private func reset() { main?.resizeSidebar(nil, save: true) }

    override func accessibilityIncrement() { step(20) }
    override func accessibilityDecrement() { step(-20) }
    private func step(_ by: CGFloat) {
        guard let main else { return }
        main.resizeSidebar(main.sidebarWidth + by, save: true)
    }

    // MARK: The pointer: a resize beam with an arrow on each side, and the grip lit.

    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest,
                            defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        gripRect.contains(request.location) ? UIPointerRegion(rect: gripRect)
            : stripRect.contains(request.location) ? UIPointerRegion(rect: stripRect) : nil
    }
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        let style = UIPointerStyle(shape: .verticalBeam(length: 24))
        style.accessories = [.arrow(.left), .arrow(.right)]
        return style
    }
    func pointerInteraction(_ interaction: UIPointerInteraction, willEnter region: UIPointerRegion,
                            animator: any UIPointerInteractionAnimating) { light(true) }
    func pointerInteraction(_ interaction: UIPointerInteraction, willExit region: UIPointerRegion,
                            animator: any UIPointerInteractionAnimating) { light(false) }
}
