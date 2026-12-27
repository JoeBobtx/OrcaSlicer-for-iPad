import SwiftUI

/// T29 (c): 2.5.1 ProjectDropDialog for the core's `project_drop` question (events.md): the file's name, two radio rows
/// ("Open as project", "Import geometry only", the question's `action` preselected), OK / Cancel. Orca hides the
/// "Remember my choice" box, so there is none. OK answers `{action}`, Cancel `{}`.
@MainActor final class ProjectDropModel: ObservableObject {
    struct Option: Identifiable { let action: Int; let label: String; var id: Int { action } }
    let title, message, filename, ok, cancel: String
    let options: [Option]
    @Published var choice: Int
    /// The sheet on screen (the scripted flow picks a row, then OK).
    static weak var current: ProjectDropModel?

    init(question q: [String: Any]) {
        title = JSON.string(q, "title", "Drop project file")
        message = JSON.string(q, "message", "Please select an action")
        filename = JSON.string(q, "filename")
        ok = JSON.string(q, "ok", "OK")
        cancel = JSON.string(q, "cancel", "Cancel")
        let opts = JSON.array(q, "options").map { Option(action: JSON.int($0, "action"), label: JSON.string($0, "label")) }
        options = opts.isEmpty ? [Option(action: 1, label: "Open as project"), Option(action: 2, label: "Import geometry only")] : opts
        let pre = JSON.int(q, "action", 2)
        choice = options.contains { $0.action == pre } ? pre : (options.last?.action ?? 2)
    }

    var answer: [String: Any] { ["action": choice] }
}

struct ProjectDropView: View {
    @EnvironmentObject var density: DensityModel
    @ObservedObject var model: ProjectDropModel
    let onAnswer: ([String: Any]) -> Void

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title).font(.system(size: d.font + 2, weight: .semibold))
            if !model.filename.isEmpty {
                Text(model.filename).font(.system(size: d.font, weight: .medium)).lineLimit(2).truncationMode(.middle)
                    .accessibilityIdentifier("projectdrop-filename")
            }
            Text(model.message).font(.system(size: d.font)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.options) { o in
                    Button { model.choice = o.action } label: {
                        HStack(spacing: 8) {
                            Image(systemName: model.choice == o.action ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(model.choice == o.action ? Color.accentColor : Color.secondary)
                            Text(o.label).font(.system(size: d.font)).foregroundStyle(.primary)
                            Spacer()
                        }
                        .frame(minHeight: max(32, d.row)).contentShape(Rectangle())
                    }
                    .buttonStyle(.pointer)
                    .flowTarget("projectdrop-option-\(o.action)") { model.choice = o.action }
                }
            }
            HStack {
                Spacer()
                Button(model.cancel) { onAnswer([:]) }
                    .buttonStyle(.bordered).flowTarget("projectdrop-cancel") { onAnswer([:]) }
                Button(model.ok) { onAnswer(model.answer) }
                    .buttonStyle(.borderedProminent).flowTarget("projectdrop-ok") { onAnswer(model.answer) }
            }
        }
        .padding(d.pad)
        .frame(minWidth: 340)
        .onAppear { ProjectDropModel.current = model }
    }
}
