import SwiftUI

/// T20: the print host upload queue as 2.5.1 PrintHostQueueDialog (Window ▸ Print Host Upload Queue, ⌘J): the core's
/// `upload.dialog` gives the title, the 7 columns, the buttons and the jobs; `upload_queue` events keep the rows live
/// (AppModel.uploads). "Cancel selected" is enabled by the selected row's `can_cancel` (-> `upload.cancel {id}`),
/// "Show error message" by its `can_show_error` (an alert titled `error_title` with `error_heading` and the row's
/// `message`, 2.5.1 ErrorDialog). A row is a full-width touch target (TOUCH_UX_SPEC: 44 pt rows).
struct UploadQueueView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var dialog: [String: Any] = [:]
    @State private var jobs: [[String: Any]] = []
    @State private var selected: Int?
    @State private var cancelReply: Bool?

    /// What the sheet drew last, for the flow test: columns, row ids with their Status, selection, button states.
    static var drawn: [String: Any] = [:]

    private var columns: [String] {
        let c = dialog["columns"] as? [String] ?? []
        return c.isEmpty ? ["ID", "Progress", "Status", "Host", "Size", "Filename", "Message"] : c
    }
    private var buttons: [String: Any] { dialog["buttons"] as? [String: Any] ?? [:] }
    private func rowID(_ job: [String: Any], _ i: Int) -> Int { JSON.int(job, "id", i) }
    private var selectedJob: [String: Any]? {
        guard let s = selected else { return nil }
        return jobs.enumerated().first { rowID($0.element, $0.offset) == s }?.element
    }
    private var canCancel: Bool { selectedJob.map { JSON.bool($0, "can_cancel") } ?? false }
    private var canShowError: Bool { selectedJob.map { JSON.bool($0, "can_show_error") } ?? false }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
                        GridRow {
                            ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                                Text(c).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: 32)
                        Divider()
                        ForEach(Array(jobs.enumerated()), id: \.offset) { i, job in
                            row(job, rowID(job, i))
                            Divider()
                        }
                    }
                    .padding(.horizontal)
                }
                if jobs.isEmpty {
                    Text("No uploads yet.").foregroundStyle(.secondary).padding()
                }
                Divider()
                HStack(spacing: 16) {
                    Button(JSON.string(buttons, "cancel", "Cancel selected")) { cancelSelected() }
                        .disabled(!canCancel)
                        .flowTarget("upload-cancel") { if canCancel { cancelSelected() } }
                    Button(JSON.string(buttons, "show_error", "Show error message")) { showError() }
                        .disabled(!canShowError)
                        .flowTarget("upload-show-error") { if canShowError { showError() } }
                    Spacer()
                    Button(JSON.string(buttons, "close", "Close")) { dismiss() }
                        .flowTarget("upload-close") { dismiss() }
                }
                .frame(minHeight: 44)
                .padding()
            }
            .navigationTitle(JSON.string(dialog, "title", "Print host upload queue"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            if let d = await app.run(Cmd.uploadDialog) {
                dialog = d
                jobs = d["jobs"] as? [[String: Any]] ?? []
            }
            record()
        }
        .onReceive(app.$uploads) { u in
            guard !dialog.isEmpty else { return }
            jobs = u
            record()
        }
        .onChange(of: selected) { _, _ in record() }
    }

    @ViewBuilder private func row(_ job: [String: Any], _ id: Int) -> some View {
        let on = selected == id
        GridRow {
            Text(JSON.string(job, "number", "\(id + 1)"))
            ProgressView(value: min(max(JSON.double(job, "progress") / 100, 0), 1)).frame(width: 90)
            Text(JSON.string(job, "status"))
            Text(JSON.string(job, "host")).lineLimit(1)
            Text(JSON.string(job, "size"))
            Text(JSON.string(job, "file")).lineLimit(1)
            Text(JSON.string(job, "message")).lineLimit(2).foregroundStyle(.secondary)
        }
        .font(.callout)
        .frame(minHeight: 44)
        .background(on ? Color.accentColor.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { selected = id }
        .flowTarget("upload-row-\(id)") { selected = id }
    }

    private func cancelSelected() {
        guard let id = selected else { return }
        Task {
            let r = await app.run(Cmd.uploadCancel, ["id": id])
            cancelReply = r.map { JSON.bool($0, "result") }
            record()
        }
    }

    private func showError() {
        guard let job = selectedJob else { return }
        app.alert = AlertInfo(title: JSON.string(dialog, "error_title"),
                              message: AppModel.errorDialogText(["heading": JSON.string(dialog, "error_heading"),
                                                                 "message": JSON.string(job, "message")]))
    }

    private func record() {
        Self.drawn = [
            "columns": columns, "title": JSON.string(dialog, "title"),
            "rows": jobs.enumerated().map { ["id": rowID($0.element, $0.offset), "status": JSON.string($0.element, "status"),
                                             "message": JSON.string($0.element, "message")] as [String: Any] },
            "selected": selected ?? -1, "can_cancel": canCancel, "can_show_error": canShowError,
            "cancel_reply": cancelReply.map { $0 ? "true" : "false" } ?? "-",
        ]
    }
}
