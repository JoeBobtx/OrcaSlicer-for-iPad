import SwiftUI
import UIKit

/// T64: a dialog whose question the core asks again after every change (color_decompose, texture_import): the core runs
/// the desktop's dialog code between two questions. The sheet stays up: each change answers the question on screen, and the
/// next question of the same kind brings the new state (`KeptSheet`, CoreQuestions.swift).
@MainActor class LoopingQuestion: ObservableObject {
    @Published private(set) var q: [String: Any]
    /// A change is with the core: the controls wait (not for the preview's camera, which only redraws the picture).
    @Published private(set) var busy = false
    /// An answer is out and its question has not come back yet.
    private(set) var waiting = false
    /// Answered for good (OK, Skip Matching or Cancel): nothing more is sent.
    private(set) var ended = false
    private var queued: (reply: [String: Any], last: Bool)?
    /// Sends an answer to the core; `last`: it ends the dialog.
    var send: (_ reply: [String: Any], _ last: Bool) -> Void = { _, _ in }

    init(question: [String: Any]) { q = question }

    func string(_ key: String, _ fallback: String = "") -> String {
        let s = JSON.string(JSON.dict(q, "strings"), key)
        return s.isEmpty ? fallback : s
    }

    /// Answers the question on screen. While an answer is still with the core the reply waits for the next question
    /// (the last one counts).
    func post(_ reply: [String: Any], last: Bool = false, quiet: Bool = false) {
        guard !ended else { return }
        if !quiet { busy = true }
        if waiting { queued = (reply, last); return }
        waiting = true
        ended = last
        send(reply, last)
    }

    /// The core asked again.
    func update(_ question: [String: Any]) {
        q = question
        waiting = false
        busy = false
        arrived()
        if let n = queued {
            queued = nil
            post(n.reply, last: n.last)
        } else {
            settled()
        }
    }

    /// The new state is in `q`.
    func arrived() {}
    /// Nothing is waiting to be sent.
    func settled() {}
}

/// The colour squares of the filament dialogs: the colour, its filament number, a thin border.
struct NumberedSwatch: View {
    let hex: String
    var number: Int?
    var size: CGFloat = 22

    /// Dark text on light colours, as the desktop's swatches.
    static func isLight(_ hex: String) -> Bool {
        guard let c = UIColor(hex: hex) else { return true }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: nil)
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.51
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 4).fill(Theme.color(hex: hex))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.25)))
            .overlay {
                if let number {
                    Text("\(number)").font(.system(size: size * 0.55, weight: .semibold)).minimumScaleFactor(0.6)
                        .foregroundStyle(Self.isLight(hex) ? Color.black : Color.white)
                }
            }
            .frame(width: size, height: size)
    }
}
