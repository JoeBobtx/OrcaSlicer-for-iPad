import SwiftUI
import UIKit

/// T36: object-list pieces whose menu comes from the core (menu.get {row: …}). In UIKit so the menu can load after
/// the press, as the canvas menu does: the row's selection first, then menu.get.
/// - `CoreMenuRow`: a row with a long-press menu (an instance row: ObjectList::show_context_menu → instance_menu).
/// - `CoreMenuButton`: a button whose tap opens the menu (a height range row's Add Settings: 2.5.1 has no right-click
///   menu on those rows, only the button: create_add_settings_popupmenu).
struct CoreMenuRow: UIViewRepresentable {
    let title: String
    let selected: Bool
    let indent: CGFloat
    let font: CGFloat
    let id: String
    let onTap: () -> Void
    /// The row's selection, then the core's items.
    let load: @MainActor () async -> [[String: Any]]
    let elements: @MainActor ([[String: Any]]) -> [UIMenuElement]
    /// T37: an instance row's printable check (nil: none) with its identifier and action; `hasMenu` false for a row
    /// without a long-press menu (the Instances row).
    var checked: Bool? = nil
    var checkId = ""
    var onCheck: (() -> Void)? = nil
    var hasMenu = true

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RowView {
        let v = RowView()
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped)))
        v.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        v.check.addTarget(context.coordinator, action: #selector(Coordinator.checkTapped), for: .touchUpInside)
        return v
    }

    func updateUIView(_ v: RowView, context: Context) {
        context.coordinator.row = self
        v.label.text = title
        v.label.font = .systemFont(ofSize: font)
        v.label.textColor = selected ? .white : .label
        v.backgroundColor = selected ? UIColor(Theme.accent) : .clear
        v.leading.constant = indent
        v.accessibilityIdentifier = id
        v.isAccessibilityElement = checked == nil
        v.accessibilityLabel = title
        v.check.isHidden = checked == nil
        v.labelAfterCheck.isActive = checked != nil
        v.labelAtLeading.isActive = checked == nil
        if let on = checked {
            let cfg = UIImage.SymbolConfiguration(pointSize: font)
            v.check.setImage(UIImage(systemName: on ? "checkmark.square.fill" : "square", withConfiguration: cfg), for: .normal)
            v.check.tintColor = selected ? .white : on ? UIColor(Theme.accent) : .secondaryLabel
            v.check.accessibilityIdentifier = checkId
            v.check.accessibilityLabel = on ? "Printable" : "Not printable"
        }
    }

    final class RowView: UIView {
        let label = UILabel()
        let check = UIButton(type: .system)
        var leading: NSLayoutConstraint!
        var labelAtLeading: NSLayoutConstraint!
        var labelAfterCheck: NSLayoutConstraint!
        override init(frame: CGRect) {
            super.init(frame: frame)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            check.translatesAutoresizingMaskIntoConstraints = false
            check.isHidden = true
            addSubview(check)
            addSubview(label)
            leading = check.leadingAnchor.constraint(equalTo: leadingAnchor)
            labelAtLeading = label.leadingAnchor.constraint(equalTo: check.leadingAnchor)
            labelAfterCheck = label.leadingAnchor.constraint(equalTo: check.trailingAnchor, constant: 6)
            NSLayoutConstraint.activate([leading, labelAtLeading, check.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         check.widthAnchor.constraint(equalToConstant: 28), check.heightAnchor.constraint(equalTo: heightAnchor),
                                         label.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)])
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    @MainActor final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var row: CoreMenuRow?
        @objc func tapped() { row?.onTap() }
        @objc func checkTapped() { row?.onCheck?() }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let row, row.hasMenu else { return nil }
            // Started at the press (the selection change and menu.get run during the lift animation).
            let task = Task { @MainActor in await row.load() }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                UIMenu(children: [UIDeferredMenuElement.uncached { completion in
                    Task { @MainActor in completion(row.elements(await task.value)) }
                }])
            }
        }
    }
}

/// T16: a SwiftUI row (with its own buttons and menus) inside a UIKit view that carries the core's long-press menu:
/// the object list's object and part rows (ObjectList::show_context_menu → menu.get {row: "list"}). Taps reach the
/// SwiftUI content; the press runs `load` (the row's selection, then menu.get) during the lift, as the canvas menu.
/// `active` is read at the press: 2.5.1 shows no list menu in Preview.
/// T37: with `drag`, the row also drags (ListRowDrag, the same `active`).
struct CoreMenuHost<Content: View>: UIViewRepresentable {
    let id: String
    let active: @MainActor () -> Bool
    let drag: ListRow?
    let load: @MainActor () async -> [[String: Any]]
    let elements: @MainActor ([[String: Any]]) -> [UIMenuElement]
    let content: Content

    init(id: String, active: @escaping @MainActor () -> Bool, drag: ListRow? = nil,
         load: @escaping @MainActor () async -> [[String: Any]],
         elements: @escaping @MainActor ([[String: Any]]) -> [UIMenuElement], @ViewBuilder content: () -> Content) {
        self.id = id; self.active = active; self.drag = drag; self.load = load; self.elements = elements
        self.content = content()
    }

    func makeCoordinator() -> Coordinator { Coordinator(UIHostingController(rootView: content)) }

    func makeUIView(context: Context) -> RowHostView {
        let v = RowHostView()
        let h = context.coordinator.host.view!
        h.backgroundColor = .clear
        h.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(h)
        NSLayoutConstraint.activate([h.leadingAnchor.constraint(equalTo: v.leadingAnchor), h.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                                     h.topAnchor.constraint(equalTo: v.topAnchor), h.bottomAnchor.constraint(equalTo: v.bottomAnchor)])
        v.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        if drag != nil { ListRowDrag.shared.attach(to: v) }
        return v
    }

    func updateUIView(_ v: RowHostView, context: Context) {
        context.coordinator.row = self
        context.coordinator.host.rootView = content
        v.accessibilityIdentifier = id
        v.dragRow = drag
        v.dragEnabled = active
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RowHostView, context: Context) -> CGSize? {
        let w = proposal.width ?? 320
        let s = context.coordinator.host.sizeThatFits(in: CGSize(width: w, height: .greatestFiniteMagnitude))
        return CGSize(width: w, height: s.height)
    }

    @MainActor final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        let host: UIHostingController<Content>
        var row: CoreMenuHost?
        init(_ host: UIHostingController<Content>) { self.host = host }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let row, row.active(), !ListRowDrag.shared.dragging else { return nil }
            let task = Task { @MainActor in await row.load() }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                UIMenu(children: [UIDeferredMenuElement.uncached { completion in
                    Task { @MainActor in completion(row.elements(await task.value)) }
                }])
            }
        }
    }
}

struct CoreMenuButton: UIViewRepresentable {
    let title: String
    let image: String
    let font: CGFloat
    let id: String
    let load: @MainActor () async -> [[String: Any]]
    let elements: @MainActor ([[String: Any]]) -> [UIMenuElement]
    /// The icon alone, `title` as its accessibility label and pointer tooltip (a height range's Add Settings in the
    /// ObjectLayers row, where a titled button would squeeze the Min Z / Max Z fields).
    var iconOnly = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6)
        c.imagePadding = 4
        let b = UIButton(configuration: c)
        b.showsMenuAsPrimaryAction = true
        let coordinator = context.coordinator
        b.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak coordinator] completion in
            guard let button = coordinator?.button else { return completion([]) }
            Task { @MainActor in completion(button.elements(await button.load())) }
        }])
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    func updateUIView(_ b: UIButton, context: Context) {
        context.coordinator.button = self
        var c = b.configuration ?? .plain()
        if iconOnly {
            c.attributedTitle = nil
            c.image = UIImage(named: image)?.resized(to: font + 6)
            b.accessibilityLabel = title
            b.pointerTip(title)
        } else {
            var t = AttributedString(title)
            t.font = .systemFont(ofSize: font)
            c.attributedTitle = t
            c.image = UIImage(named: image)?.resized(to: font + 2)
        }
        c.baseForegroundColor = UIColor(Theme.accent)
        b.configuration = c
        b.accessibilityIdentifier = id
    }

    @MainActor final class Coordinator: NSObject { var button: CoreMenuButton? }
}

private extension UIImage {
    func resized(to side: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in draw(in: CGRect(x: 0, y: 0, width: side, height: side)) }
    }
}
