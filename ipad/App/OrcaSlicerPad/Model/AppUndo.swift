import UIKit

/// T76: iPadOS's own undo gestures (three fingers swiped left and right, a double tap with three fingers, the bar a
/// three-finger tap shows) ask the first responder's undo manager. This one answers with the app's undo and redo as the
/// Edit menu has them now: the project's in Prepare, the Design tab's there, none in the other tabs or under a dialog.
final class AppUndoManager: UndoManager {
    private weak var vc: MainViewController?
    init(_ vc: MainViewController) { self.vc = vc; super.init() }

    /// A text field that takes the keys keeps its own typing here.
    private var typing: Bool { UIResponder.currentFirst is UITextInput }
    private func can(_ a: MenuAction) -> Bool { vc.map { $0.presentedViewController == nil && $0.isEnabled(a) } ?? false }

    override var canUndo: Bool { typing ? super.canUndo : can(.undo) }
    override var canRedo: Bool { typing ? super.canRedo : can(.redo) }
    override func undo() { if typing { super.undo() } else if can(.undo) { vc?.menuCommand(.undo) } }
    override func redo() { if typing { super.redo() } else if can(.redo) { vc?.menuCommand(.redo) } }
}
