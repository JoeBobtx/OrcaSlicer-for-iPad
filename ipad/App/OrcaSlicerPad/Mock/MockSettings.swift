import Foundation

/// The mock engine's settings backend: the core's `config.*` / `presets.save…` commands with the
/// same shapes (Settings.cpp / Presets.cpp of the Android core). Data is generated from upstream:
/// MockData/schema.json (PrintConfig.cpp, Scripts/app-gen-mock-schema.py) and
/// MockData/settings_layout.json (the core's generated page layout). Values start at upstream's
/// defaults. One toggle rule with a reason imitates 2.5.0's "why is this disabled" so the editor
/// can be tested; the real rules come from the core's ConfigManipulation.
final class MockSettings {
    private(set) lazy var schema: [String: [String: Any]] = Self.loadJSON("schema") as? [String: [String: Any]] ?? [:]
    private lazy var layout: [String: Any] = Self.loadJSON("settings_layout") as? [String: Any] ?? [:]
    private var values: [String: [String: Any]] = [:]      // type -> key -> value (string or [string])
    private var saved: [String: [String: Any]] = [:]       // the selected preset's values
    var presetName: [String: String] = [:]
    var userPresets: [String: [String]] = ["print": [], "filament": [], "printer": []]

    static func loadJSON(_ name: String) -> Any? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "MockData"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    /// `settings.layout`: the bundled layout's pages for that type (the core expands runtime lists).
    func layoutPages(_ type: String) -> [[String: Any]] { layout[type] as? [[String: Any]] ?? [] }

    /// Every option key the layout shows on that type's pages.
    private func keys(_ type: String) -> [String] {
        var out: [String] = []
        for page in layout[type] as? [[String: Any]] ?? [] {
            for g in page["groups"] as? [[String: Any]] ?? [] {
                for line in g["lines"] as? [[String: Any]] ?? [] {
                    if let k = line["option"] as? String { out.append(k) }
                    for o in line["options"] as? [[String: Any]] ?? [] { if let k = o["key"] as? String { out.append(k) } }
                }
            }
        }
        return out
    }

    private func ensure(_ type: String) {
        guard values[type] == nil else { return }
        var v: [String: Any] = [:]
        for k in keys(type) { v[k] = schema[k]?["default"] ?? "" }
        values[type] = v
        saved[type] = v
    }

    /// Selecting another preset: its values are the defaults again (the mock has one set).
    func presetSelected(_ type: String, _ name: String) {
        values[type] = nil
        ensure(type)
        presetName[type] = name
    }

    func isDirty(_ type: String) -> Bool { !dirtyKeys(type).isEmpty }

    private func dirtyKeys(_ type: String) -> [String] {
        ensure(type)
        // As the core (dirty_options with deep compare): a vector element as "key#i".
        return values[type, default: [:]].keys.flatMap { k -> [String] in
            if let a = values[type]?[k] as? [String], let b = saved[type]?[k] as? [String] {
                return a.indices.filter { $0 >= b.count || a[$0] != b[$0] }.map { "\(k)#\($0)" }
            }
            return "\(values[type]?[k] ?? "")" != "\(saved[type]?[k] ?? "")" ? [k] : []
        }.sorted()
    }

    func state(_ type: String) -> [String: Any] {
        ensure(type)
        var enabled: [String: Bool] = [:], reasons: [String: String] = [:]
        // A 2.5.0-style toggle with its reason: without supports, the Support page's options are off.
        if type == "print", "\(values[type]?["enable_support"] ?? "0")" == "0" {
            let label = (schema["enable_support"]?["label"] as? String) ?? "enable_support"
            for k in pageKeys(type, page: "Support") where k != "enable_support" {
                enabled[k] = false
                reasons[k] = "“\(label)” is off."
            }
        }
        let dirty = dirtyKeys(type)
        return ["type": type, "preset": presetName[type] ?? "", "label": presetName[type] ?? "",
                "is_system": !(userPresets[type]?.contains(presetName[type] ?? "") ?? false),
                "is_user": userPresets[type]?.contains(presetName[type] ?? "") ?? false,
                "dirty": dirty, "sys_diff": dirty, "enabled": enabled, "visible": [String: Bool](),
                "reasons": reasons, "values": values[type] ?? [:], "mode": "simple", "extruders": 1]
    }

    private func pageKeys(_ type: String, page title: String) -> [String] {
        guard let page = (layout[type] as? [[String: Any]])?.first(where: { $0["title"] as? String == title }) else { return [] }
        var out: [String] = []
        for g in page["groups"] as? [[String: Any]] ?? [] {
            for line in g["lines"] as? [[String: Any]] ?? [] {
                if let k = line["option"] as? String { out.append(k) }
                for o in line["options"] as? [[String: Any]] ?? [] { if let k = o["key"] as? String { out.append(k) } }
            }
        }
        return out
    }

    func set(_ type: String, _ key: String, _ value: Any, index: Int?) -> [String: Any] {
        ensure(type)
        if let i = index, var arr = values[type]?[key] as? [String] {
            while arr.count <= i { arr.append(arr.last ?? "") }
            arr[i] = "\(value)"
            values[type]?[key] = arr
        } else {
            values[type]?[key] = (value as? Bool).map { $0 ? "1" : "0" } ?? "\(value)"
        }
        return state(type)
    }

    func reset(_ type: String, _ key: String) -> [String: Any] {
        ensure(type)
        let parts = key.split(separator: "#")
        if parts.count == 2, let i = Int(parts[1]), var a = values[type]?[String(parts[0])] as? [String],
           let b = saved[type]?[String(parts[0])] as? [String], i < a.count {
            a[i] = i < b.count ? b[i] : a[i]   // one element back (config.reset "key#i")
            values[type]?[String(parts[0])] = a
        } else {
            values[type]?[key] = saved[type]?[key]
        }
        return state(type)
    }

    func discard(_ type: String) {
        ensure(type)
        values[type] = saved[type]
    }

    func save(_ type: String, as name: String) {
        ensure(type)
        saved[type] = values[type]
        if !(userPresets[type]?.contains(name) ?? false) { userPresets[type, default: []].append(name) }
        presetName[type] = name
    }

    /// The saved values of the selected preset of `type` (the mock's user preset file content).
    func savedValues(_ type: String) -> [String: Any] { saved[type] ?? [:] }

    func suggestName(_ type: String) -> String {
        let base = presetName[type] ?? "Preset"
        return base.hasSuffix(" - Copy") ? base : "\(base) - Copy"
    }
}
