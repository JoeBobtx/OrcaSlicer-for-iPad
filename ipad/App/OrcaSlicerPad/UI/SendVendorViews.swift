import SwiftUI

/// T45 part 3 (2.5.1 ElegooPrintHostSendDialog, CrealityPrintHostSendDialog, FlashforgePrintHostSendDialog): the vendor
/// part of the `printhost_send` event (`extras.elegoo` / `extras.creality` / `extras.flashforge`, events.md) and the
/// answers that go back as printhost.send's `extras`. The core asks the vendor checks itself (Flashforge's
/// validate_before_close as a `message` question with `keep_open`), so the app has no checks of its own.
struct SendVendor {
    var kind = ""                  // "elegoo" | "creality" | "flashforge" | "" (none)
    var data: [String: Any] = [:]
    var uploadPrint = false, timeLapse = false, leveling = false, sideB = false   // Elegoo (time-lapse/leveling: also Flashforge)
    var selfTest = false           // Creality
    var ifs = false                // Flashforge
    var flowCalibration = false    // Flashforge Creator 5 (2.5.4)
    var selected: [Int] = []       // per project filament: Creality the slot's index, Flashforge the slot's id (0 = none)
    var enabled: [Bool] = []       // Creality's Ext lock

    init() {}
    init(_ extras: [String: Any]?) {
        guard let x = extras else { return }
        for k in ["elegoo", "creality", "flashforge"] { if let d = x[k] as? [String: Any] { kind = k; data = d; break } }
        let filaments = JSON.array(data, "filaments")
        timeLapse = JSON.bool(data, "time_lapse"); leveling = JSON.bool(data, "leveling")
        uploadPrint = JSON.bool(data, "upload_print"); sideB = JSON.bool(data, "side_b")
        selfTest = JSON.bool(data, "self_test"); ifs = JSON.bool(data, "ifs")
        flowCalibration = JSON.bool(data, "flow_calibration")
        selected = filaments.map { JSON.int($0, "selected") }
        enabled = filaments.map { $0["enabled"] as? Bool ?? true }
    }

    func text(_ k: String, _ def: String = "") -> String { JSON.string(data, k, def) }
    var slots: [[String: Any]] { JSON.array(data, "slots") }
    var filaments: [[String: Any]] { JSON.array(data, "filaments") }

    /// Elegoo: Upload and Print on and the chosen side is not the app's bed type (2.5.1 warning_text).
    var elegooWarning: Bool { kind == "elegoo" && uploadPrint && JSON.bool(data, sideB ? "warn_b" : "warn_a") }

    /// A row's slot. Creality's Ext lock (`ext_lock`): an Ext slot disables every other row, a CFS slot enables them all;
    /// disabled rows keep their selection and are still sent.
    mutating func pick(row: Int, slot: Int) {
        guard selected.indices.contains(row) else { return }
        selected[row] = slot
        guard kind == "creality", JSON.bool(data, "ext_lock") else { return }
        let ext = slots.indices.contains(slot) && JSON.bool(slots[slot], "ext")
        enabled = selected.indices.map { ext ? $0 == row : true }
    }

    /// printhost.send's `extras` (Core SendDialogs.cpp send_extras_apply).
    var answer: [String: Any] {
        switch kind {
        case "elegoo": return ["upload_print": uploadPrint, "time_lapse": timeLapse, "leveling": leveling, "side_b": sideB]
        case "creality": return text("status").isEmpty ? ["self_test": selfTest, "selected": selected] : [:]
        case "flashforge":
            return ["leveling": leveling, "time_lapse": timeLapse, "flow_calibration": flowCalibration, "ifs": ifs, "selected": selected]
        default: return [:]
        }
    }
}

/// The vendor sections of SendDialogView.
struct SendVendorSections: View {
    @Binding var v: SendVendor

    var body: some View {
        switch v.kind {
        case "elegoo": elegoo
        case "creality": creality
        case "flashforge": flashforge
        default: EmptyView()
        }
    }

    /// 2.5.1 Elegoo: the Upload and Print check box with its options (time-lapse, bed levelling, build plate side).
    private var elegoo: some View {
        Section {
            Toggle(v.text("upload_print_label", "Upload and Print"), isOn: $v.uploadPrint).tint(Theme.accent)
                .accessibilityIdentifier("send-elegoo-print")
            if v.uploadPrint {
                Toggle(v.text("time_lapse_label", "Time-lapse"), isOn: $v.timeLapse).tint(Theme.accent)
                Toggle(v.text("leveling_label", "Heated Bed Leveling"), isOn: $v.leveling).tint(Theme.accent)
                Picker("Build plate", selection: $v.sideB) {
                    Text(v.text("side_a_label", "Textured Build Plate (Side A)")).tag(false)
                    Text(v.text("side_b_label", "Smooth Build Plate (Side B)")).tag(true)
                }
                if v.elegooWarning {
                    Label(v.text("warning"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.footnote)
                        .sendMark("elegoo_warning")
                }
            }
        }
    }

    /// 2.5.1 CrealityPrint: the printer box (self test, filament mapping), or the unreachable status alone, or the
    /// external-spool notice in place of the rows.
    @ViewBuilder private var creality: some View {
        if !v.text("status").isEmpty {
            Section { Text(v.text("status")).foregroundStyle(.secondary).sendMark("creality_status") }
        } else {
            Section {
                Toggle(v.text("self_test_label", "Calibrate before printing"), isOn: $v.selfTest).tint(Theme.accent)
                if !v.text("notice").isEmpty {
                    Text(v.text("notice")).foregroundStyle(.secondary).font(.footnote).sendMark("creality_notice")
                } else {
                    Text(v.text("mapping_label", "Filament Mapping:")).font(.footnote).foregroundStyle(.secondary)
                    ForEach(v.filaments.indices, id: \.self) { i in
                        row(i, label: JSON.string(v.filaments[i], "label"), color: JSON.string(v.filaments[i], "color")) {
                            ForEach(v.slots.indices, id: \.self) { s in
                                Text(JSON.string(v.slots[s], "label")).tag(s)
                            }
                        }
                        .disabled(!(v.enabled.indices.contains(i) ? v.enabled[i] : true))
                    }
                }
            } header: { Text(v.text("title")) }
        }
    }

    /// 2.5.1 Flashforge: levelling, time-lapse, IFS with its slot status and the material mapping (or the
    /// "slice first" text in place of the rows).
    private var flashforge: some View {
        Section {
            Toggle(v.text("leveling_label", "Leveling before print"), isOn: $v.leveling).tint(Theme.accent)
            Toggle(v.text("time_lapse_label", "Time-lapse"), isOn: $v.timeLapse).tint(Theme.accent)
            if v.data["flow_calibration"] != nil {
                Toggle(v.text("flow_calibration_label", "Flow calibration"), isOn: $v.flowCalibration).tint(Theme.accent)
                    .sendMark("flashforge_flow_calibration")
            }
            Toggle(v.text("ifs_label", "Enable IFS"), isOn: $v.ifs).tint(Theme.accent)
                .disabled(!JSON.bool(v.data, "ifs_enabled"))
            Text(v.text("status")).font(.footnote).foregroundStyle(.secondary)
            if !v.text("no_filaments").isEmpty {
                Text(v.text("no_filaments")).font(.footnote).foregroundStyle(.secondary).sendMark("flashforge_no_filaments")
            } else if v.ifs {
                ForEach(v.filaments.indices, id: \.self) { i in
                    row(i, label: JSON.string(v.filaments[i], "type"), color: JSON.string(v.filaments[i], "color")) {
                        Text("—").tag(0)
                        ForEach(v.slots.indices, id: \.self) { s in
                            let slot = v.slots[s]
                            Text("\(JSON.int(slot, "id")): \(JSON.bool(slot, "has") ? JSON.string(slot, "material") : "Empty")")
                                .tag(JSON.int(slot, "id"))
                        }
                    }
                }
            }
        }
    }

    /// One mapping row: the project filament's colour and label, and its slot picker.
    private func row<C: View>(_ i: Int, label: String, color: String, @ViewBuilder options: () -> C) -> some View {
        HStack {
            RoundedRectangle(cornerRadius: 3).fill(Theme.color(hex: color)).frame(width: 18, height: 18)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.5)))
            Picker(label, selection: Binding(get: { v.selected.indices.contains(i) ? v.selected[i] : 0 },
                                             set: { v.pick(row: i, slot: $0) }), content: options)
        }
        .sendMark("row_\(i)")
    }
}

extension View {
    /// The scripted flow's mark that a send-dialog part is on screen (SendDialogView.drawn[key]).
    func sendMark(_ key: String) -> some View {
        onAppear { SendDialogView.drawn[key] = true }.onDisappear { SendDialogView.drawn[key] = false }
    }
}
