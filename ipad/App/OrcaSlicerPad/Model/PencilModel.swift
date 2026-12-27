import SwiftUI

/// The Apple Pencil beside the fingers: once a Pencil has touched the 3D view, "Draw with Apple Pencil only" makes a
/// finger move the view while the Pencil paints or sketches. Until the user picks, the iPad's own switch
/// (Settings > Apple Pencil > Only Draw with Apple Pencil) decides.
@MainActor final class PencilModel: ObservableObject {
    static let shared = PencilModel()
    private static let seenKey = "pencilSeen", onlyKey = "pencilOnlyDraws"

    @Published private(set) var seen = UserDefaults.standard.bool(forKey: seenKey)
    @Published private var choice = UserDefaults.standard.object(forKey: onlyKey) as? Bool
    /// The hint a finger's tap gives while only the Pencil draws was shown (once per launch).
    var hinted = false

    var only: Bool {
        get { choice ?? UIPencilInteraction.prefersPencilOnlyDrawing }
        set { choice = newValue; UserDefaults.standard.set(newValue, forKey: Self.onlyKey) }
    }
    /// A finger moves the view where the Pencil draws.
    var fingersNavigate: Bool { seen && only }

    func used() {
        guard !seen else { return }
        seen = true
        UserDefaults.standard.set(true, forKey: Self.seenKey)
    }

    /// The scripted flow puts back what it found.
    func forget() {
        seen = false; choice = nil; hinted = false
        for k in [Self.seenKey, Self.onlyKey] { UserDefaults.standard.removeObject(forKey: k) }
    }
}
