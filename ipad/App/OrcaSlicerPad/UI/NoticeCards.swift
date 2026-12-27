import SwiftUI
import UIKit

/// The notices over the 3D view are one hosting view, as wide as its widest card. Only the cards take touches: beside a
/// narrower one, and between two, the finger or pointer reaches the 3D view under them.
final class NoticeCardsView: UIView {
    fileprivate(set) var cards: [CGRect] = []

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        cards.contains { $0.contains(point) }
    }

    func embed(_ content: UIView) {
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
}

private struct NoticeCardFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

extension View {
    /// A notice's glass card, which takes the touches on it.
    func noticeCard(_ radius: CGFloat = 12) -> some View {
        canvasGlass(RoundedRectangle(cornerRadius: radius))
            .background(GeometryReader { g in
                Color.clear.preference(key: NoticeCardFrames.self, value: [g.frame(in: .named("notices"))])
            })
    }

    /// Around all the notices: tells `view` where the cards are.
    func noticeCards(in view: NoticeCardsView) -> some View {
        coordinateSpace(.named("notices"))
            .onPreferenceChange(NoticeCardFrames.self) { [weak view] f in MainActor.assumeIsolated { view?.cards = f } }
    }
}
