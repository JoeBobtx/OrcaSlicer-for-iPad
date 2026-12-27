import SwiftUI

/// PlateSettingsDialog (the plate's settings icon, Plater::priv::on_plate_settings): the plate's name,
/// bed type, print sequence, spiral vase and filament sequences, each "Same as Global" or the
/// plate's own, and the plate tab's skirt start point (TabPrintPlate; an empty field is the global value). plate.dialog reads it, plate.dialog_apply writes it.
struct PlateSettingsSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let plate: Int
    @State private var d: [String: Any] = [:]
    @State private var name = ""
    @State private var bedIndex = 0
    @State private var printSeq = 0
    @State private var spiral = 0
    @State private var skirt: Double?
    @State private var firstCustom = false
    @State private var first: [Int] = []
    @State private var otherCustom = false
    @State private var ranges: [LayerRange] = []
    @State private var invalid = false
    @State private var loaded = false

    /// One row of OtherLayersSeqPanel: "Layer <begin> to <End | n>" and that range's filament order
    /// (its DragCanvas). nil begin or a nil custom end is an empty field, which OK refuses (>= 2).
    struct LayerRange: Identifiable {
        let id = UUID()
        var begin: Int?
        var endIsCustom = false
        var end: Int?
        var order: [Int]
    }
    /// MIN_LAYER_VALUE (PlateSettingsDialog.cpp): a range starts at layer 2 or later.
    private static let minLayer = 2

    private func s(_ k: String, _ fallback: String) -> String { JSON.string(JSON.dict(d, "strings"), k, fallback) }

    var body: some View {
        NavigationStack {
            Form {
                Section(s("name", "Plate name")) {
                    TextField(s("name", "Plate name"), text: $name).accessibilityIdentifier("plate-name")
                }
                if JSON.bool(d, "bed_enabled", true), let labels = d["bed_labels"] as? [String], !labels.isEmpty {
                    Picker(s("bed", "Bed type"), selection: $bedIndex) {
                        ForEach(Array(labels.enumerated()), id: \.offset) { i, l in Text(l).tag(i) }
                    }
                    .accessibilityIdentifier("plate-bed")
                }
                picker(s("seq", "Print sequence"), d["print_seq_labels"] as? [String] ?? [], $printSeq, id: "plate-seq")
                picker(s("spiral", "Spiral vase"), d["spiral_labels"] as? [String] ?? [], $spiral, id: "plate-spiral")
                if d["skirt_label"] != nil { skirtRow }
                Section(s("first", "First layer filament sequence")) {
                    Picker("", selection: $firstCustom) {
                        Text(s("auto", "Auto")).tag(false)
                        Text(s("custom", "Customize")).tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .accessibilityIdentifier("plate-first-mode")
                    if firstCustom {
                        ForEach(Array(first.enumerated()), id: \.offset) { i, f in
                            HStack {
                                swatch(f)
                                Text("Filament \(f)")
                                Spacer()
                                Button { move(i, -1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0).buttonStyle(.borderless)
                                Button { move(i, 1) } label: { Image(systemName: "arrow.down") }.disabled(i == first.count - 1).buttonStyle(.borderless)
                            }
                        }
                    }
                    if JSON.bool(d, "mixed") {
                        Text(JSON.string(d, "mixed_text")).font(.footnote).foregroundStyle(.orange)
                    }
                }
                otherSection
            }
            .navigationTitle(s("title", "Plate Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { Task { if await apply() { dismiss() } } }.keyboardShortcut(.defaultAction).disabled(!loaded).accessibilityIdentifier("plate-ok")
                }
            }
            .task { await load() }
            // EVT_SET_BED_TYPE_CONFIRM: an empty or too-small layer keeps the dialog open
            .alert("Please input layer value (>= 2).", isPresented: $invalid) { Button("OK", role: .cancel) {} }
        }
        .accessibilityIdentifier("plateSettings")
    }

    /// The plate tab's "Skirt start point": empty shows and keeps the global value; the core clamps to the option's range.
    private var skirtRow: some View {
        HStack {
            Text(JSON.string(d, "skirt_label"))
            Spacer()
            TextField(JSON.double(d, "skirt_global").formatted(), value: $skirt, format: .number)
                .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(width: 90)
                .accessibilityIdentifier("plate-skirt")
            Text(JSON.string(d, "skirt_unit")).foregroundStyle(.secondary)
            if skirt != nil {
                Button { skirt = nil } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).accessibilityLabel("Reset to global value").accessibilityIdentifier("plate-skirt-reset")
            }
        }
        .tip(JSON.string(d, "skirt_tip"))
    }

    /// OtherLayersSeqPanel: Auto, or Customize with layer ranges, each with its own filament order. The
    /// add and delete buttons append a range (empty begin, End) and remove the last one (one stays).
    @ViewBuilder private var otherSection: some View {
        Section {
            Picker("", selection: $otherCustom) {
                Text(s("auto", "Auto")).tag(false)
                Text(s("custom", "Customize")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .accessibilityIdentifier("plate-other-mode")
            if otherCustom {
                ForEach($ranges) { $r in
                    rangeRow($r)
                }
                HStack {
                    Spacer()
                    Button { ranges.append(LayerRange(begin: nil, order: defaultOrder)) } label: { Image(systemName: "plus.circle") }
                        .accessibilityIdentifier("plate-other-add")
                    Button { if ranges.count > 1 { ranges.removeLast() } } label: { Image(systemName: "minus.circle") }
                        .disabled(ranges.count <= 1)
                        .accessibilityIdentifier("plate-other-delete")
                    Spacer()
                }
                .buttonStyle(.borderless)
            }
        } header: {
            Text(s("other", "Other layer filament sequence"))
        }
    }

    private func rangeRow(_ r: Binding<LayerRange>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(s("layer", "Layer"))
                TextField("", value: r.begin, format: .number)
                    .keyboardType(.numberPad).textFieldStyle(.roundedBorder).frame(width: 70)
                    .onSubmit { commitBegin(r) }
                    .numberSteps(value: Binding(get: { r.wrappedValue.begin ?? 1 }, set: { r.wrappedValue.begin = $0 }), min: 1)
                    .onChange(of: r.wrappedValue.begin) { _, _ in commitBegin(r) }
                Text(s("to", "to"))
                Menu(r.wrappedValue.endIsCustom ? s("custom", "Customize") : s("end", "End")) {
                    Button(s("end", "End")) { r.wrappedValue.endIsCustom = false; r.wrappedValue.end = nil }
                    Button(s("custom", "Customize")) { r.wrappedValue.endIsCustom = true; r.wrappedValue.end = r.wrappedValue.end ?? r.wrappedValue.begin }
                }
                if r.wrappedValue.endIsCustom {
                    TextField("", value: r.end, format: .number)
                        .keyboardType(.numberPad).textFieldStyle(.roundedBorder).frame(width: 70)
                        .onSubmit { commitEnd(r) }
                        .numberSteps(value: Binding(get: { r.wrappedValue.end ?? r.wrappedValue.begin ?? 1 }, set: { r.wrappedValue.end = $0 }), min: 1) { commitEnd(r) }
                }
                Spacer()
            }
            // the range's filament order (DragCanvas): earlier first, moved one place at a time
            HStack(spacing: 6) {
                ForEach(Array(r.wrappedValue.order.enumerated()), id: \.offset) { i, f in
                    Menu {
                        Button("Move earlier") { r.wrappedValue.order.swapAt(i, i - 1) }.disabled(i == 0)
                        Button("Move later") { r.wrappedValue.order.swapAt(i, i + 1) }.disabled(i == r.wrappedValue.order.count - 1)
                    } label: {
                        HStack(spacing: 3) { swatch(f); Text("\(f)").font(.footnote.monospacedDigit()) }
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.4)))
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// LayerNumberTextInput's validate_input_value: clamped to >= 2; a begin past a custom end moves the end.
    private func commitBegin(_ r: Binding<LayerRange>) {
        guard let b = r.wrappedValue.begin else { return }
        if b < Self.minLayer { r.wrappedValue.begin = Self.minLayer }
        let begin = r.wrappedValue.begin ?? Self.minLayer
        if r.wrappedValue.endIsCustom, let e = r.wrappedValue.end, e < begin { r.wrappedValue.end = begin }
    }

    /// An end below the begin goes back to the begin (an empty end is set to it, as the desktop does).
    private func commitEnd(_ r: Binding<LayerRange>) {
        let begin = r.wrappedValue.begin ?? Self.minLayer
        guard let e = r.wrappedValue.end else { r.wrappedValue.end = begin; return }
        r.wrappedValue.end = max(e, begin, Self.minLayer)
    }

    private var defaultOrder: [Int] { Array(1...max(1, (d["colors"] as? [String])?.count ?? 1)) }

    private func picker(_ title: String, _ labels: [String], _ sel: Binding<Int>, id: String) -> some View {
        Picker(title, selection: sel) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, l in Text(l).tag(i) }
        }
        .accessibilityIdentifier(id)
    }

    private func swatch(_ f: Int) -> some View {
        let colors = d["colors"] as? [String] ?? []
        let c = f >= 1 && f <= colors.count ? UIColor(hex: colors[f - 1]) : nil
        return RoundedRectangle(cornerRadius: 3).fill(Color(uiColor: c ?? .gray)).frame(width: 14, height: 14)
    }

    private func move(_ i: Int, _ by: Int) {
        let j = i + by
        guard first.indices.contains(i), first.indices.contains(j) else { return }
        first.swapAt(i, j)
    }

    private func load() async {
        guard let r = await app.run("plate.dialog", ["plate": plate]) else { return }
        d = r
        name = JSON.string(r, "name")
        bedIndex = JSON.int(r, "bed_index")
        printSeq = JSON.int(r, "print_seq")
        spiral = JSON.int(r, "spiral")
        skirt = (r["skirt"] as? NSNumber)?.doubleValue
        firstCustom = JSON.bool(r, "first_custom")
        first = (r["first"] as? [NSNumber])?.map(\.intValue) ?? []
        if first.isEmpty { first = defaultOrder }
        otherCustom = JSON.bool(r, "other_custom")
        ranges = JSON.array(r, "other").map { l in
            let end = JSON.int(l, "end", -1)
            let order = (l["order"] as? [NSNumber])?.map(\.intValue) ?? []
            return LayerRange(begin: JSON.int(l, "begin", Self.minLayer), endIsCustom: end >= 0, end: end >= 0 ? end : nil,
                              order: order.isEmpty ? defaultOrder : order)
        }
        // the panel starts with one range, layer 2 to End, in filament order (OtherLayersSeqPanel's constructor)
        if ranges.isEmpty { ranges = [LayerRange(begin: Self.minLayer, order: defaultOrder)] }
        loaded = true
    }

    /// OK: false keeps the dialog open (an invalid layer, EVT_SET_BED_TYPE_CONFIRM's check).
    private func apply() async -> Bool {
        if otherCustom, ranges.contains(where: { ($0.begin ?? 0) < Self.minLayer || ($0.endIsCustom && ($0.end ?? 0) < Self.minLayer) }) {
            invalid = true
            return false
        }
        let bedValues = (d["bed_values"] as? [NSNumber])?.map(\.intValue) ?? []
        let other: [[String: Any]] = ranges.map { ["begin": $0.begin ?? -1, "end": $0.endIsCustom ? ($0.end ?? 0) : -1, "order": $0.order] }
        var a: [String: Any] = ["plate": plate, "name": name, "print_seq": printSeq, "spiral": spiral,
                                "first_custom": firstCustom, "first": first,
                                "other_custom": otherCustom, "other": otherCustom ? other : []]
        if d["skirt_label"] != nil { a["skirt"] = skirt ?? NSNull() }
        if bedValues.indices.contains(bedIndex) { a["bed"] = bedValues[bedIndex] }
        let r = await app.run("plate.dialog_apply", a)
        if JSON.bool(r, "invalid") { invalid = true; return false }
        return true
    }
}
