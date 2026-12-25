import Foundation

/// User presets: named snapshots of all settings, stored as JSON in Application Support.
enum PresetStore {
    static var fileURL: URL {
        SettingsStore.supportDirectory().appendingPathComponent("presets.json")
    }

    static func loadAll() -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
        else { return [:] }
        return object
    }

    static func names() -> [String] {
        loadAll().keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func writeAll(_ all: [String: [String: Any]]) throws {
        try FileManager.default.createDirectory(at: SettingsStore.supportDirectory(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: fileURL, options: .atomic)
    }

    static func snapshot(_ s: AppSettings) -> [String: Any] {
        var d: [String: Any] = [
            "followSystemColors": s.followSystemColors,
            "overrideCustomizedFlag": s.overrideCustomizedFlag,
            "forceRefresh": s.forceRefresh,
            "opacity": s.opacity,
            "shape": s.shape,
            "scale": s.scale,
            "sidebarIcons": s.sidebarIcons,
            "cursorAssignments": s.cursorAssignments,
            "shadow": s.shadow,
            "shadowOpacity": s.shadowOpacity,
            "shadowBlur": s.shadowBlur,
            "shadowOffsetX": s.shadowOffsetX,
            "shadowOffsetY": s.shadowOffsetY
        ]
        if let c = s.fillColor { d["fillColor"] = c.hexString }
        if let c = s.outlineColor { d["outlineColor"] = c.hexString }
        if let w = s.outlineWidth { d["outlineWidth"] = w }
        if let c = s.shadowColor { d["shadowColor"] = c.hexString }
        return d
    }

    static func settings(from d: [String: Any]) -> AppSettings {
        var s = AppSettings.default
        if let v = d["followSystemColors"] as? Bool { s.followSystemColors = v }
        if let v = d["overrideCustomizedFlag"] as? Bool { s.overrideCustomizedFlag = v }
        if let v = d["forceRefresh"] as? Bool { s.forceRefresh = v }
        if let v = d["fillColor"] as? String { s.fillColor = RGBAColor.parse(v) }
        if let v = d["outlineColor"] as? String { s.outlineColor = RGBAColor.parse(v) }
        if let v = (d["outlineWidth"] as? NSNumber)?.doubleValue { s.outlineWidth = v }
        if let v = (d["opacity"] as? NSNumber)?.doubleValue { s.opacity = min(1, max(0, v)) }
        if let v = d["shape"] as? String, !v.isEmpty { s.shape = v }
        if let v = (d["scale"] as? NSNumber)?.doubleValue { s.scale = AppSettings.clampScale(v) }
        if let v = d["sidebarIcons"] as? String { s.sidebarIcons = v == "monochrome" ? "monochrome" : "colored" }
        if let v = d["cursorAssignments"] as? [String: String] { s.cursorAssignments = v }
        if let v = d["shadow"] as? Bool { s.shadow = v }
        if let v = (d["shadowOpacity"] as? NSNumber)?.doubleValue { s.shadowOpacity = min(1, max(0, v)) }
        if let v = (d["shadowBlur"] as? NSNumber)?.doubleValue { s.shadowBlur = min(3, max(0, v)) }
        if let v = (d["shadowOffsetX"] as? NSNumber)?.doubleValue { s.shadowOffsetX = min(2, max(-2, v)) }
        if let v = (d["shadowOffsetY"] as? NSNumber)?.doubleValue { s.shadowOffsetY = min(2, max(-2, v)) }
        if let v = d["shadowColor"] as? String { s.shadowColor = RGBAColor.parse(v) }
        return s
    }

    static func save(name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CLIError.message("preset name is empty") }
        var all = loadAll()
        all[trimmed] = snapshot(SettingsStore.load())
        try writeAll(all)
    }

    /// Applies a preset to the saved settings. Returns false if there is no such preset.
    static func apply(name: String) -> Bool {
        guard let d = loadAll()[name] else { return false }
        SettingsStore.save(settings(from: d))
        return true
    }

    static func delete(name: String) throws -> Bool {
        var all = loadAll()
        guard all.removeValue(forKey: name) != nil else { return false }
        try writeAll(all)
        return true
    }
}
