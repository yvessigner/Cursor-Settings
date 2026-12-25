import CoreGraphics
import Foundation

struct RGBAColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    static let black = RGBAColor(red: 0, green: 0, blue: 0, alpha: 1)
    static let white = RGBAColor(red: 1, green: 1, blue: 1, alpha: 1)

    func cgColor(opacity: Double) -> CGColor {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let components: [CGFloat] = [
            CGFloat(clamp(red)),
            CGFloat(clamp(green)),
            CGFloat(clamp(blue)),
            CGFloat(clamp(alpha) * clamp(opacity))
        ]
        return CGColor(colorSpace: space, components: components) ?? CGColor(gray: 0, alpha: 1)
    }

    var hexString: String {
        func byte(_ value: Double) -> String {
            String(format: "%02x", Int((clamp(value) * 255).rounded()))
        }
        if abs(alpha - 1) < 0.0005 {
            return "#\(byte(red))\(byte(green))\(byte(blue))"
        }
        return "#\(byte(red))\(byte(green))\(byte(blue))\(byte(alpha))"
    }

    static func parse(_ raw: String) -> RGBAColor? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, text.allSatisfy(\.isHexDigit) else { return nil }
        func component(_ start: Int) -> Double {
            let from = text.index(text.startIndex, offsetBy: start)
            let to = text.index(from, offsetBy: 2)
            return Double(Int(text[from..<to], radix: 16) ?? 0) / 255.0
        }
        let alpha = text.count == 8 ? component(6) : 1
        return RGBAColor(red: component(0), green: component(2), blue: component(4), alpha: alpha)
    }

    static func fromPreference(_ value: Any?) -> RGBAColor? {
        guard let dict = value as? [String: Any] else { return nil }
        func number(_ key: String) -> Double? {
            if let n = dict[key] as? NSNumber { return n.doubleValue }
            if let d = dict[key] as? Double { return d }
            if let s = dict[key] as? String { return Double(s) }
            return nil
        }
        guard let red = number("red"), let green = number("green"), let blue = number("blue") else {
            return nil
        }
        return RGBAColor(red: red, green: green, blue: blue, alpha: number("alpha") ?? 1)
    }
}

private func clamp(_ value: Double) -> Double {
    min(1, max(0, value))
}

struct SystemPointerSnapshot {
    var readable: Bool
    var readError: String?
    var fill: RGBAColor
    var outline: RGBAColor
    var size: Double
    var fillPresent: Bool
    var outlinePresent: Bool
    var sizePresent: Bool
}

enum SystemPointerSettings {
    static let domain = "com.apple.universalaccess"
    static let fillKey = "cursorFill"
    static let outlineKey = "cursorOutline"
    static let sizeKey = "mouseDriverCursorSize"
    static let distributedNotification = "UniversalAccessDomainMouseSettingsDidChangeNotification"
    static let pointerControlNotification = "UADomainPointerControlSettingsDidChangeNotification"

    static func read() -> SystemPointerSnapshot {
        let fillValue = copyValue(fillKey)
        let outlineValue = copyValue(outlineKey)
        let sizeValue = copyValue(sizeKey)

        // A missing domain is different from missing keys. Probe the domain itself.
        let domainReadable = domainIsReadable()
        if !domainReadable && fillValue == nil && outlineValue == nil && sizeValue == nil {
            return SystemPointerSnapshot(
                readable: false,
                readError: "Could not read com.apple.universalaccess. On some Macs that domain needs Full Disk Access. Set colors with cursoradmin settings instead. Defaults are black fill and white outline.",
                fill: .black,
                outline: .white,
                size: 1.0,
                fillPresent: false,
                outlinePresent: false,
                sizePresent: false
            )
        }

        let fill = RGBAColor.fromPreference(fillValue) ?? .black
        let outline = RGBAColor.fromPreference(outlineValue) ?? .white
        var size = 1.0
        if let number = sizeValue as? NSNumber {
            size = number.doubleValue
        } else if let value = sizeValue as? Double {
            size = value
        }
        if !(size > 0) { size = 1.0 }

        return SystemPointerSnapshot(
            readable: true,
            readError: nil,
            fill: fill,
            outline: outline,
            size: size,
            fillPresent: fillValue != nil,
            outlinePresent: outlineValue != nil,
            sizePresent: sizeValue != nil
        )
    }

    static func preferencesFileURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.universalaccess.plist")
    }

    private static func copyValue(_ key: String) -> Any? {
        CFPreferencesCopyValue(
            key as CFString,
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    private static func domainIsReadable() -> Bool {
        if let defaults = UserDefaults(suiteName: domain) {
            // Touching the suite is enough to distinguish a protected domain from empty keys.
            _ = defaults.dictionaryRepresentation()
            return true
        }
        _ = CFPreferencesCopyMultiple(
            nil,
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return true
    }
}

struct AppSettings: Equatable {
    var followSystemColors: Bool
    /// Experiment: clear com.apple.universalaccess cursorIsCustomized while
    /// followSystemColors is yes, so System Settings colors can be used.
    var overrideCustomizedFlag: Bool
    /// Redraw the cursor on screen after each successful reapply.
    var forceRefresh: Bool
    var fillColor: RGBAColor?
    var outlineColor: RGBAColor?
    var outlineWidth: Double?
    var opacity: Double
    /// Pointer shape: triangle, dot, or an absolute path to an SVG file. A saved "lapsus" resolves to triangle.
    var shape: String
    /// Pointer size multiplier, 1.0 to 4.0 (default 1.0). The registered cursor
    /// bitmaps get this logical size, on top of the System Settings pointer size.
    var scale: Double
    /// Sidebar icons: "colored" (default) or "monochrome".
    var sidebarIcons: String
    /// Per-cursor-type assignments, keyed by CursorType id. Values: system,
    /// triangle, dot, beam (I-beam artwork) or an absolute SVG path.
    /// A missing key means the type's default. The arrow follows "shape".
    var cursorAssignments: [String: String]
    /// Drop shadow baked into the cursor images.
    var shadow: Bool
    /// Shadow opacity, 0...1.
    var shadowOpacity: Double
    /// Shadow blur, Gaussian sigma in points.
    var shadowBlur: Double
    /// Shadow offset in points: x to the right, y down.
    var shadowOffsetX: Double
    var shadowOffsetY: Double
    /// Shadow color; nil means black.
    var shadowColor: RGBAColor?
    /// Outline opacity, 0...1, multiplied with the pointer opacity.
    var outlineOpacity: Double
    /// Left-handed variant: mirror every rendered cursor horizontally. The shadow still falls right and down.
    var mirror: Bool

    static let `default` = AppSettings(
        followSystemColors: true,
        overrideCustomizedFlag: true,
        forceRefresh: true,
        fillColor: nil,
        outlineColor: nil,
        outlineWidth: nil,
        opacity: 1,
        shape: "triangle",
        scale: 1,
        sidebarIcons: "colored",
        cursorAssignments: [:],
        shadow: true,
        shadowOpacity: 0.42,
        shadowBlur: 0.6,
        shadowOffsetX: 0.2,
        shadowOffsetY: 0.4,
        shadowColor: nil,
        outlineOpacity: 1,
        mirror: false
    )

    static let defaultShadowOpacity = 0.42
    static let defaultShadowBlur = 0.6
    static let defaultShadowOffsetX = 0.2
    static let defaultShadowOffsetY = 0.4

    static let minimumScale = 1.0
    static let maximumScale = 4.0

    static func clampScale(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(maximumScale, max(minimumScale, value))
    }

    static let keys = [
        "followSystemColors",
        "overrideCustomizedFlag",
        "forceRefresh",
        "fillColor",
        "outlineColor",
        "outlineWidth",
        "opacity",
        "shape",
        "scale",
        "sidebarIcons",
        "shadow",
        "shadowOpacity",
        "shadowBlur",
        "shadowOffsetX",
        "shadowOffsetY",
        "shadowColor",
        "outlineOpacity",
        "mirror"
    ] + CursorType.all.map { "cursor." + $0.id }

    var monochromeSidebarIcons: Bool { sidebarIcons == "monochrome" }

    /// The saved or default assignment for a cursor type.
    func assignment(for type: CursorType) -> String {
        if type.id == "arrow" {
            if cursorAssignments["arrow"] == "system" { return "system" }
            let lowered = shape.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if shape.hasPrefix("/") { return shape }
            if lowered == "dot" { return "dot" }
            if lowered == "classic" { return "classic" }
            return "triangle"
        }
        if let saved = cursorAssignments[type.id], !saved.isEmpty { return saved }
        return type.defaultAssignment
    }

    /// Sets a cursor type's assignment. The arrow also updates "shape".
    mutating func setAssignment(_ value: String, for type: CursorType) {
        if type.id == "arrow" {
            if value == "system" {
                cursorAssignments["arrow"] = "system"
                return
            }
            cursorAssignments.removeValue(forKey: "arrow")
            shape = value
            return
        }
        if value == type.defaultAssignment {
            cursorAssignments.removeValue(forKey: type.id)
        } else {
            cursorAssignments[type.id] = value
        }
    }
}

enum SettingsStore {
    static let suiteName = "local.cursoradmin.settings"

    static func load() -> AppSettings {
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        var settings = AppSettings.default
        if defaults.object(forKey: "followSystemColors") != nil {
            settings.followSystemColors = defaults.bool(forKey: "followSystemColors")
        }
        if defaults.object(forKey: "overrideCustomizedFlag") != nil {
            settings.overrideCustomizedFlag = defaults.bool(forKey: "overrideCustomizedFlag")
        }
        if defaults.object(forKey: "forceRefresh") != nil {
            settings.forceRefresh = defaults.bool(forKey: "forceRefresh")
        }
        if let hex = defaults.string(forKey: "fillColor") {
            settings.fillColor = RGBAColor.parse(hex)
        }
        if let hex = defaults.string(forKey: "outlineColor") {
            settings.outlineColor = RGBAColor.parse(hex)
        }
        if defaults.object(forKey: "outlineWidth") != nil {
            settings.outlineWidth = defaults.double(forKey: "outlineWidth")
        }
        if defaults.object(forKey: "opacity") != nil {
            settings.opacity = defaults.double(forKey: "opacity")
        }
        if let shape = defaults.string(forKey: "shape"), !shape.isEmpty {
            settings.shape = shape
        }
        if let icons = defaults.string(forKey: "sidebarIcons"), icons.lowercased() == "monochrome" {
            settings.sidebarIcons = "monochrome"
        }
        if defaults.object(forKey: "scale") != nil {
            settings.scale = AppSettings.clampScale(defaults.double(forKey: "scale"))
        }
        if let saved = defaults.dictionary(forKey: "cursorAssignments") as? [String: String] {
            settings.cursorAssignments = saved
        }
        if defaults.object(forKey: "shadow") != nil {
            settings.shadow = defaults.bool(forKey: "shadow")
        }
        if defaults.object(forKey: "shadowOpacity") != nil {
            settings.shadowOpacity = min(1, max(0, defaults.double(forKey: "shadowOpacity")))
        }
        if defaults.object(forKey: "shadowBlur") != nil {
            settings.shadowBlur = min(3, max(0, defaults.double(forKey: "shadowBlur")))
        }
        if defaults.object(forKey: "shadowOffsetX") != nil {
            settings.shadowOffsetX = min(2, max(-2, defaults.double(forKey: "shadowOffsetX")))
        }
        if defaults.object(forKey: "shadowOffsetY") != nil {
            settings.shadowOffsetY = min(2, max(-2, defaults.double(forKey: "shadowOffsetY")))
        }
        if let hex = defaults.string(forKey: "shadowColor") {
            settings.shadowColor = RGBAColor.parse(hex)
        }
        if defaults.object(forKey: "outlineOpacity") != nil {
            settings.outlineOpacity = min(1, max(0, defaults.double(forKey: "outlineOpacity")))
        }
        if defaults.object(forKey: "mirror") != nil {
            settings.mirror = defaults.bool(forKey: "mirror")
        }
        return settings
    }

    static func save(_ settings: AppSettings) {
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.set(settings.followSystemColors, forKey: "followSystemColors")
        defaults.set(settings.overrideCustomizedFlag, forKey: "overrideCustomizedFlag")
        defaults.set(settings.forceRefresh, forKey: "forceRefresh")
        if let fill = settings.fillColor {
            defaults.set(fill.hexString, forKey: "fillColor")
        } else {
            defaults.removeObject(forKey: "fillColor")
        }
        if let outline = settings.outlineColor {
            defaults.set(outline.hexString, forKey: "outlineColor")
        } else {
            defaults.removeObject(forKey: "outlineColor")
        }
        if let width = settings.outlineWidth {
            defaults.set(width, forKey: "outlineWidth")
        } else {
            defaults.removeObject(forKey: "outlineWidth")
        }
        defaults.set(settings.opacity, forKey: "opacity")
        if settings.shape.isEmpty || settings.shape == "triangle" {
            defaults.removeObject(forKey: "shape")
        } else {
            defaults.set(settings.shape, forKey: "shape")
        }
        if abs(settings.scale - 1) < 0.0005 {
            defaults.removeObject(forKey: "scale")
        } else {
            defaults.set(AppSettings.clampScale(settings.scale), forKey: "scale")
        }
        if settings.sidebarIcons == "monochrome" {
            defaults.set("monochrome", forKey: "sidebarIcons")
        } else {
            defaults.removeObject(forKey: "sidebarIcons")
        }
        if settings.cursorAssignments.isEmpty {
            defaults.removeObject(forKey: "cursorAssignments")
        } else {
            defaults.set(settings.cursorAssignments, forKey: "cursorAssignments")
        }
        defaults.set(settings.shadow, forKey: "shadow")
        defaults.set(settings.shadowOpacity, forKey: "shadowOpacity")
        defaults.set(settings.shadowBlur, forKey: "shadowBlur")
        defaults.set(settings.shadowOffsetX, forKey: "shadowOffsetX")
        defaults.set(settings.shadowOffsetY, forKey: "shadowOffsetY")
        if let color = settings.shadowColor {
            defaults.set(color.hexString, forKey: "shadowColor")
        } else {
            defaults.removeObject(forKey: "shadowColor")
        }
        if abs(settings.outlineOpacity - 1) < 0.0005 {
            defaults.removeObject(forKey: "outlineOpacity")
        } else {
            defaults.set(min(1, max(0, settings.outlineOpacity)), forKey: "outlineOpacity")
        }
        if settings.mirror {
            defaults.set(true, forKey: "mirror")
        } else {
            defaults.removeObject(forKey: "mirror")
        }
        defaults.synchronize()
        NotificationCenter.default.post(name: Notification.Name("local.cursoradmin.settingsDidChange"), object: nil)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("local.cursoradmin.settingsDidChange"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    static func supportDirectory() -> URL {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/cursoradmin", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

struct ResolvedAppearance {
    var fill: RGBAColor
    var outline: RGBAColor
    var fillSource: String
    var outlineSource: String
    var opacity: Double
    var outlineOpacity: Double
    /// Mirror every rendered cursor horizontally (left-handed variant).
    var mirror: Bool
    var outlineWidth: Double?
    /// Pointer size multiplier from settings (1.0 to 4.0).
    var scale: Double
    var system: SystemPointerSnapshot
}

enum AppearanceResolver {
    static func resolve(settings: AppSettings = SettingsStore.load(), system: SystemPointerSnapshot = SystemPointerSettings.read()) -> ResolvedAppearance {
        let fill: RGBAColor
        let fillSource: String
        if let override = settings.fillColor {
            fill = override
            fillSource = "override"
        } else if settings.followSystemColors && system.readable && system.fillPresent {
            fill = system.fill
            fillSource = "system"
        } else if settings.followSystemColors && system.readable {
            fill = .black
            fillSource = "system-default"
        } else if settings.followSystemColors && !system.readable {
            fill = .black
            fillSource = "default"
        } else {
            fill = .black
            fillSource = "default"
        }

        let outline: RGBAColor
        let outlineSource: String
        if let override = settings.outlineColor {
            outline = override
            outlineSource = "override"
        } else if settings.followSystemColors && system.readable && system.outlinePresent {
            outline = system.outline
            outlineSource = "system"
        } else if settings.followSystemColors && system.readable {
            outline = .white
            outlineSource = "system-default"
        } else {
            outline = .white
            outlineSource = "default"
        }

        return ResolvedAppearance(
            fill: fill,
            outline: outline,
            fillSource: fillSource,
            outlineSource: outlineSource,
            opacity: settings.opacity,
            outlineOpacity: settings.outlineOpacity,
            mirror: settings.mirror,
            outlineWidth: settings.outlineWidth,
            scale: AppSettings.clampScale(settings.scale),
            system: system
        )
    }
}
