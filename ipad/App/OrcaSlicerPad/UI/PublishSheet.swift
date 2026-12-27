import SwiftUI

/// T42 File > Publish 3MF... (2.5.1 MainFrame::publish_project: PublishSettingsDialog, PublishDialog.cpp), drawn from
/// the core's `publish.*` state. The core runs 2.5.1's dialog model (sections, categories, rows, filter, indicators);
/// the sheet draws: the message, the outer section tabs (Printer / Material / Process ...), the section's page tabs
/// (Process: `page_tabs`, inner = position in `categories`; others: `categories`) and, with two or more extruders,
/// the switch below them; the mixed-filament tabs; the chosen category's Enable / Full Publish boxes (Material) and
/// its rows by subcategory, each with a check box; the filter field with Select All / Select visible / the
/// "Filter selected" chips. OK -> `publish.ok` (false after the mixed-filament warning is declined), then the file
/// (`file_name`, "<project>.published.3mf") is written into the folder's Projects with `publish.export`, as Export 3MF.
struct PublishSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let strings: [String: Any]
    let fileName: String
    @State private var state: [String: Any]
    @State private var filter: String
    @State private var finished = false

    /// For the scripted flow: what the sheet drew and did.
    static var drawn: [String: Any] = [:]

    init(reply r: [String: Any]) {
        strings = JSON.dict(r, "strings")
        fileName = JSON.string(r, "file_name", "Untitled.published.3mf")
        _state = State(initialValue: r)
        _filter = State(initialValue: JSON.string(r, "filter"))
        Self.drawn["opened"] = JSON.array(r, "sections").map { "\(JSON.string($0, "title")) \(JSON.array($0, "categories").count)" }
    }

    /// The app's settings pages for `publish.open`: [{title, groups: [{title, icon, options: [[opt_id, key, idx]]}]}]
    /// (opt_id "key" or "key#idx", idx -1 for a scalar; per-extruder lines edit element 0; custom-drawn lines left out).
    static func pages(_ pages: [SettingsStore.Page]) -> [[String: Any]] {
        pages.map { p in
            ["title": p.title,
             "groups": p.groups.map { g in
                 ["title": g.title, "icon": g.icon ?? "",
                  "options": g.lines.filter { !$0.separator && $0.custom == nil }.flatMap { l in
                      l.fields.map { f -> [Any] in f.index.map { ["\(f.key)#\($0)", f.key, $0] } ?? [f.key, f.key, -1] }
                  }] as [String: Any]
             }] as [String: Any]
        }
    }

    private func s(_ k: String, _ d: String) -> String { JSON.string(strings, k, d) }
    private var sections: [[String: Any]] { JSON.array(state, "sections") }
    private var selected: Int { JSON.int(state, "selected") }
    private var section: [String: Any] { sections.indices.contains(selected) ? sections[selected] : [:] }
    private var categories: [[String: Any]] { JSON.array(section, "categories") }
    private var mixed: [[String: Any]] { JSON.array(section, "mixed") }
    private var inner: Int { JSON.int(section, "selected_inner", -1) }
    private var category: [String: Any]? { categories.indices.contains(inner) ? categories[inner] : nil }
    private var mixedCategory: [String: Any]? {
        let i = JSON.int(section, "selected_mixed", -1)
        return mixed.indices.contains(i) ? mixed[i] : nil
    }
    /// The page tab strip: Process `page_tabs` (inner positions), else every category.
    private var tabs: [(inner: Int, title: String, dot: Bool)] {
        if let pt = section["page_tabs"] as? [[String: Any]] {
            return pt.map { t in
                let i = JSON.int(t, "inner")
                return (i, categories.indices.contains(i) ? JSON.string(categories[i], "title") : "", JSON.bool(t, "indicator"))
            }
        }
        return categories.enumerated().map { ($0.offset, JSON.string($0.element, "title"), JSON.bool($0.element, "indicator")) }
    }
    private var switchOptions: [String] { (section["switch"] as? [Any] ?? []).map { "\($0)" } }
    private var variantInners: [Int] { (section["variant_inners"] as? [Any] ?? []).compactMap { $0 as? Int } }
    private var rows: [[String: Any]] {
        [category, mixedCategory].compactMap { $0 }.flatMap { JSON.array($0, "subs") }.flatMap { JSON.array($0, "rows") }
    }

    private func act(_ what: String, _ extra: [String: Any] = [:]) {
        Task {
            var a = extra
            a["what"] = what
            guard let r = await app.run(Cmd.publishAction, a) else { return }
            state = r
            if what != "filter" { filter = JSON.string(r, "filter") }
            publish()
        }
    }

    private func ok() async {
        guard let r = await app.run(Cmd.publishOk) else { return }
        Self.drawn["ok"] = JSON.bool(r, "ok")
        guard JSON.bool(r, "ok") else { return }
        finished = true
        dismiss()
        guard let fileName = await app.exportNames([fileName], to: .projects)?.first else { return }
        let local = app.drive.workingExports.appendingPathComponent(fileName)
        try? FileManager.default.createDirectory(at: app.drive.workingExports, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: local)
        var args: [String: Any] = ["path": local.path]
        if let dest = app.drive.folder(.projects)?.appendingPathComponent(fileName) { args["recent"] = dest.path }
        guard let e = await app.run(Cmd.publishExport, args, busy: true), JSON.bool(e, "ok") else {
            Self.drawn["exported"] = ["ok": false]
            return
        }
        do {
            let out = try await app.drive.exportFromWorkingCopy(local, to: .projects)
            Self.drawn["exported"] = ["ok": true, "local": local.path, "file": out.path]
            app.toast("Exported to \(app.drive.displayName(of: out))")
        } catch {
            Self.drawn["exported"] = ["ok": false, "local": local.path]
            app.report(error)
        }
    }

    private func chip(_ title: String, on: Bool, dot: Bool = false, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).lineLimit(1)
                if dot { Circle().fill(Theme.accent).frame(width: 6, height: 6) }
            }
            .font(.subheadline.weight(on ? .semibold : .regular))
            .foregroundStyle(on ? Theme.accent : Color.primary)
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(on ? Theme.accent.opacity(0.16) : Color(.secondarySystemBackground), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.pointer)
        .flowTarget(id, action)
    }

    private func box(_ title: String, on: Bool, enabled: Bool = true, bold: Bool = false, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on && enabled ? Theme.accent : Color.secondary).font(.system(size: 20))
                Text(title).fontWeight(bold ? .semibold : .regular).foregroundStyle(enabled ? Color.primary : Color.secondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 40).contentShape(Rectangle())
        }
        .buttonStyle(.pointer).disabled(!enabled)
        .flowTarget(id) { if enabled { action() } }
    }

    @ViewBuilder private func page(_ c: [String: Any]) -> some View {
        let ci = JSON.int(c, "index")
        if c["enable"] != nil {
            HStack(spacing: 16) {
                if let col = c["color"] as? String, !col.isEmpty {
                    Circle().fill(UIColor(hex: col).map { Color(uiColor: $0) } ?? .gray).frame(width: 16, height: 16)
                }
                box(s("enable", "Enable"), on: JSON.bool(c, "enable"), id: "publish-enable-\(ci)") {
                    act("enable", ["category": ci, "value": !JSON.bool(c, "enable")])
                }
                if c["full"] != nil {
                    box(s("full", "Full Publish"), on: JSON.bool(c, "full"), enabled: JSON.bool(c, "enable"), id: "publish-full-\(ci)") {
                        act("full", ["category": ci, "value": !JSON.bool(c, "full")])
                    }
                }
            }
            .padding(.vertical, 4)
        }
        let info = JSON.string(c, "info")
        if !info.isEmpty { Text(info).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 4) }
        ForEach(Array(JSON.array(c, "subs").enumerated()), id: \.offset) { _, sub in
            let title = JSON.string(sub, "title")
            if !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8)
            }
            ForEach(Array(JSON.array(sub, "rows").enumerated()), id: \.offset) { _, row in
                let r = JSON.int(row, "index"), on = JSON.bool(row, "checked")
                let value = JSON.string(row, "value"), unit = JSON.string(row, "unit")
                HStack(spacing: 8) {
                    box(JSON.string(row, "label"), on: on, enabled: JSON.bool(row, "enabled", true), bold: JSON.bool(row, "bold"),
                        id: "publish-row-\(JSON.string(row, "key"))") { act("check", ["row": r, "value": !on]) }
                    Text(unit.isEmpty ? value : "\(value) \(unit)").font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .trailing)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text(s("message", "Select which settings to be published in the 3MF file"))
                    .font(.subheadline).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(sections.enumerated()), id: \.offset) { i, sec in
                            chip(JSON.string(sec, "title"), on: i == selected, dot: JSON.bool(sec, "indicator"), id: "publish-outer-\(i)") {
                                act("outer", ["index": i])
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(s("hint", "Type to filter..."), text: $filter)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { act("filter", ["text": filter]) }
                        .onChange(of: filter) { _, t in if t != JSON.string(state, "filter") { act("filter", ["text": t]) } }
                        .accessibilityIdentifier("publish-filter")
                    let pseudo = JSON.string(state, "pseudo")
                    chip(s("filter_selected", "Filter selected"), on: pseudo == s("filter_selected", "Filter selected"), id: "publish-pseudo-selected") {
                        act("pseudo", ["selected": true])
                    }
                    chip(s("filter_nonselected", "Filter non-selected"), on: pseudo == s("filter_nonselected", "Filter non-selected"),
                         id: "publish-pseudo-nonselected") { act("pseudo", ["selected": false]) }
                }
                HStack(spacing: 8) {
                    chip(s("select_all", "Select All"), on: false, id: "publish-select-all") { act("select_all", ["value": true]) }
                    chip(s("deselect_all", "Deselect All"), on: false, id: "publish-deselect-all") { act("select_all", ["value": false]) }
                    chip(s("select_visible", "Select visible"), on: false, id: "publish-select-visible") { act("select_visible", ["value": true]) }
                    chip(s("deselect_visible", "Deselect visible"), on: false, id: "publish-deselect-visible") { act("select_visible", ["value": false]) }
                }
                if !tabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(tabs.enumerated()), id: \.offset) { _, t in
                                chip(t.title, on: t.inner == inner, dot: t.dot, id: "publish-inner-\(t.inner)") {
                                    act("inner", ["section": selected, "index": t.inner])
                                }
                            }
                        }
                    }
                }
                if switchOptions.count > 1 {
                    HStack(spacing: 8) {
                        ForEach(Array(switchOptions.enumerated()), id: \.offset) { i, o in
                            let target = variantInners.indices.contains(i) ? variantInners[i] : i
                            chip(o, on: JSON.int(section, "switch_selected", -1) == i, id: "publish-switch-\(i)") {
                                act("inner", ["section": selected, "index": target])
                            }
                        }
                    }
                }
                if !mixed.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(mixed.enumerated()), id: \.offset) { i, m in
                                chip(JSON.string(m, "title"), on: JSON.int(section, "selected_mixed", -1) == i, dot: JSON.bool(m, "indicator"),
                                     id: "publish-mixed-\(i)") { act("mixed", ["section": selected, "index": i]) }
                            }
                        }
                    }
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let c = category { page(c) }
                        if let m = mixedCategory {
                            Divider().padding(.vertical, 8)
                            page(m)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            .navigationTitle(s("title", "Publish 3MF..."))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).flowTarget("publish-cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { Task { await ok() } }.keyboardShortcut(.return, modifiers: .command).bold().flowTarget("publish-ok") { Task { await ok() } }
                }
            }
        }
        .onAppear {
            publish()
            // 2.5.1 shows the first outer page as the dialog opens (show_outer_page): the rows draw from then on.
            act("outer", ["index": selected])
        }
        .onDisappear {
            // Cancel, the swipe-down, or another sheet taking over: 2.5.1's dialog closed without OK.
            if !finished { Task { _ = await app.run(Cmd.publishCancel) } }
            Self.drawn["closed"] = true
        }
    }

    private func publish() {
        var d = Self.drawn
        d["title"] = s("title", "Publish 3MF...")
        d["file_name"] = fileName
        d["sections"] = sections.map { JSON.string($0, "title") }
        d["selected"] = selected
        d["tabs"] = tabs.map(\.title)
        d["inner"] = inner
        d["category"] = category.map { JSON.string($0, "title") } ?? ""
        d["category_index"] = category.map { JSON.int($0, "index") } ?? -1
        d["category_enable"] = category.map { JSON.bool($0, "enable") } ?? false
        d["rows"] = rows.map { ["key": JSON.string($0, "key"), "checked": JSON.bool($0, "checked"), "index": JSON.int($0, "index")] }
        d["filter"] = JSON.string(state, "filter")
        d["pseudo"] = JSON.string(state, "pseudo")
        d["switch"] = switchOptions
        Self.drawn = d
    }
}
