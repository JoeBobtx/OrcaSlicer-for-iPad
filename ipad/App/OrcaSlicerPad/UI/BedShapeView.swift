import SwiftUI
import UniformTypeIdentifiers

/// Printer ▸ Basic information ▸ Printable space: the row that opens the bed shape dialog.
struct BedShapeRow: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @State private var shown = false
    @State private var summary = ""

    var body: some View {
        let d = density.current
        HStack {
            Text("Printable space").font(.system(size: d.font))
            Spacer()
            Text(summary).font(.system(size: d.smallFont).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            Button("Set…") { shown = true }.font(.system(size: d.font)).accessibilityIdentifier("bedShapeSet")
        }
        .frame(minHeight: d.row)
        .sheet(isPresented: $shown, onDismiss: { Task { await refresh() } }) {
            BedShapeSheet().environmentObject(app).environmentObject(density)
        }
        .task { await refresh() }
    }

    private func refresh() async {
        guard let s = await app.bedShape() else { return }
        summary = BedShapeSheet.describe(s)
    }
}

/// BedShapeDialog (BedShapePanel): Rectangular (size and origin), Circular (diameter), or Custom
/// (the outline's points, loaded from an STL as BedShapePanel::load_stl does: core bedshape.load_stl).
/// The bed texture and model are listed; loading them is a desktop file dialog for now.
/// printer.bed_shape reads it, printer.bed_shape_set writes printable_area.
struct BedShapeSheet: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @State private var type = "rectangle"
    @State private var sizeX = ""
    @State private var sizeY = ""
    @State private var originX = ""
    @State private var originY = ""
    @State private var diameter = ""
    @State private var points: [[Double]] = []
    @State private var texture = ""
    @State private var model = ""
    @State private var loaded = false
    @State private var importing = false
    @State private var stlError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Shape", selection: $type) {
                        Text("Rectangular").tag("rectangle")
                        Text("Circular").tag("circle")
                        Text("Custom").tag("custom")
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("bedShapeType")
                }
                switch type {
                case "circle":
                    Section("Settings") { number("Diameter", $diameter, id: "bedDiameter") }
                case "custom":
                    Section("Custom") {
                        Text(points.isEmpty ? "No outline" : "\(points.count) points: " + points.prefix(6).map { p in p.map { String(format: "%g", $0) }.joined(separator: "×") }.joined(separator: ", ") + (points.count > 6 ? " …" : ""))
                            .font(.system(size: density.current.smallFont).monospacedDigit())
                        Button("Load shape from STL...") { importing = true }.accessibilityIdentifier("bedShapeLoadSTL")
                        if let err = stlError { Text(err).font(.system(size: density.current.smallFont)).foregroundStyle(.red) }
                    }
                default:
                    Section("Settings") {
                        number("Size X", $sizeX, id: "bedSizeX")
                        number("Size Y", $sizeY, id: "bedSizeY")
                        number("Origin X", $originX, id: "bedOriginX")
                        number("Origin Y", $originY, id: "bedOriginY")
                    }
                }
                Section("Texture") { Text(texture.isEmpty ? "None" : (texture as NSString).lastPathComponent).foregroundStyle(.secondary) }
                Section("Model") { Text(model.isEmpty ? "None" : (model as NSString).lastPathComponent).foregroundStyle(.secondary) }
            }
            .navigationTitle("Bed Shape")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { Task { if await apply() { dismiss() } } }.keyboardShortcut(.defaultAction).disabled(!loaded || !valid).accessibilityIdentifier("bedShapeOK")
                }
            }
            .task { await load() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "stl") ?? .data]) { result in
                guard case .success(let url) = result else { return }
                Task {
                    do { points = try await Self.outline(fromSTL: url, engine: app.engine); stlError = nil }
                    catch { stlError = error.localizedDescription }
                }
            }
        }
        .accessibilityIdentifier("bedShape")
    }

    private func number(_ label: String, _ text: Binding<String>, id: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("", text: text)
                // the full keyboard docks at the bottom of the iPad (the decimal pad's popover covered OK) and has
                // the minus sign an origin may need (BedShape's origin goes down to -107350)
                .keyboardType(.numbersAndPunctuation).submitLabel(.done).multilineTextAlignment(.trailing).monospacedDigit()
                .numberSteps(text)
                .frame(width: 100).accessibilityIdentifier(id)
            Text("mm").foregroundStyle(.secondary)
        }
    }

    private func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }

    private var valid: Bool {
        switch type {
        case "circle": return (num(diameter) ?? 0) > 0
        case "custom": return points.count >= 3
        default: return (num(sizeX) ?? 0) > 0 && (num(sizeY) ?? 0) > 0 && num(originX) != nil && num(originY) != nil
        }
    }

    private func load() async {
        guard let s = await app.bedShape() else { return }
        type = JSON.string(s, "type", "rectangle")
        let size = JSON.doubles(s, "size"), origin = JSON.doubles(s, "origin")
        let f = { (v: Double) in String(format: "%g", v == 0 ? 0 : v) }   // no "-0"
        if size.count >= 2 { sizeX = f(size[0]); sizeY = f(size[1]) }
        if origin.count >= 2 { originX = f(origin[0]); originY = f(origin[1]) }
        diameter = f(JSON.double(s, "diameter", 0))
        points = (s["points"] as? [[NSNumber]])?.map { $0.map(\.doubleValue) } ?? []
        texture = JSON.string(s, "texture"); model = JSON.string(s, "model")
        loaded = true
    }

    private func apply() async -> Bool {
        var a: [String: Any] = ["type": type]
        switch type {
        case "circle": a["diameter"] = num(diameter) ?? 0
        case "custom": a["points"] = points
        default:
            a["size"] = [num(sizeX) ?? 0, num(sizeY) ?? 0]
            a["origin"] = [num(originX) ?? 0, num(originY) ?? 0]
        }
        return await app.setBedShape(a) != nil
    }

    /// BedShapePanel::load_stl: the STL's outline on the XY plane, as points (core bedshape.load_stl reads a local copy).
    static func outline(fromSTL url: URL, engine: Engine) async throws -> [[Double]] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("bedshape-\(UUID().uuidString).stl")
        try FileManager.default.copyItem(at: url, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let r = try await engine.call(Cmd.bedshapeLoadSTL, ["path": copy.path, "name": url.lastPathComponent])
        return (r["result"] as? [[NSNumber]])?.map { $0.map(\.doubleValue) } ?? []
    }

    /// "350 × 350 mm", "⌀ 200 mm" or "custom, 8 points" (the row's summary).
    static func describe(_ s: [String: Any]) -> String {
        switch JSON.string(s, "type") {
        case "circle": return String(format: "⌀ %g mm", JSON.double(s, "diameter", 0))
        case "custom": return "custom, \(JSON.array(s, "points").count) points"
        default:
            let z = JSON.doubles(s, "size")
            return z.count >= 2 ? String(format: "%g × %g mm", z[0], z[1]) : ""
        }
    }
}
