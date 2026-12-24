import Foundation

/// Experiment: while System Settings pointer colors are followed, clear the
/// "pointer is customized" flag (com.apple.universalaccess cursorIsCustomized)
/// so macOS uses the cursors cursoradmin registers. Writing that domain needs
/// Full Disk Access, which is credited to the app launchd started the daemon
/// from (cursoradmin.app). The original flag value is remembered in
/// cursoradmin's own preferences so it can be restored after a crash.
enum CustomizedFlag {
    static let domain = "com.apple.universalaccess"
    static let key = "cursorIsCustomized"
    static let savedOriginalKey = "customizedFlagOriginal"
    static let notificationName = "AXInterfaceCursorStatusDidChangeNotification"

    private static let domainName = domain as CFString
    private static var lastReport: [String: Any] = [:]

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: SettingsStore.suiteName) ?? .standard
    }

    static var diagnosticsURL: URL {
        SettingsStore.supportDirectory().appendingPathComponent("flag-diagnostics.plist")
    }

    /// True when the experiment applies: followSystemColors and overrideCustomizedFlag.
    static func isEnabled(settings: AppSettings = SettingsStore.load()) -> Bool {
        settings.followSystemColors && settings.overrideCustomizedFlag
    }

    // MARK: - Preference access

    /// Reads the live flag from the preferences daemon (cfprefsd), after asking
    /// it to refresh. cfprefsd holds the authoritative value and writes the
    /// plist file lazily, so the file can lag behind in either direction.
    /// nil means the key is not set.
    static func readFlag() -> Bool? {
        _ = CFPreferencesAppSynchronize(domainName)
        guard let value = CFPreferencesCopyValue(
            key as CFString,
            domainName,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else { return nil }
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        return nil
    }

    /// Outcome of reading the flag straight from the preferences file.
    enum DiskFlag {
        case value(Bool)
        case unset
        case unreadable(String)

        var description: String {
            switch self {
            case .value(let flag): return flag ? "1" : "0"
            case .unset: return "unset"
            case .unreadable(let reason): return "unreadable (\(reason))"
            }
        }

        /// The flag as saved; a missing key means not customized.
        var isCustomized: Bool? {
            switch self {
            case .value(let flag): return flag
            case .unset: return false
            case .unreadable: return nil
            }
        }
    }

    /// Reads cursorIsCustomized from ~/Library/Preferences/com.apple.universalaccess.plist
    /// directly. Reported as extra information only: cfprefsd writes the file
    /// lazily, so it may lag behind the live value.
    static func readFlagFromDisk() -> DiskFlag {
        let url = SystemPointerSettings.preferencesFileURL()
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if !FileManager.default.fileExists(atPath: url.path) {
                return .unset
            }
            return .unreadable(error.localizedDescription)
        }
        do {
            guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                return .unreadable("not a dictionary")
            }
            guard let value = plist[key] else { return .unset }
            if let number = value as? NSNumber { return .value(number.boolValue) }
            if let flag = value as? Bool { return .value(flag) }
            return .unreadable("unexpected value type")
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    /// Reads the file until it shows the expected value, for up to about 1.5 seconds.
    private static func readDiskWaiting(for expected: Bool) -> DiskFlag {
        var disk = readFlagFromDisk()
        for _ in 0..<15 where disk.isCustomized != expected {
            usleep(100_000)
            disk = readFlagFromDisk()
        }
        return disk
    }

    private static func writeFlag(_ value: Bool) -> Bool {
        CFPreferencesSetValue(
            key as CFString,
            (value ? kCFBooleanTrue : kCFBooleanFalse),
            domainName,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return CFPreferencesAppSynchronize(domainName)
    }

    private static func describe(_ value: Bool?) -> String {
        guard let value else { return "unset" }
        return value ? "1" : "0"
    }

    // MARK: - Saved original

    static var savedOriginal: Bool? {
        guard defaults.object(forKey: savedOriginalKey) != nil else { return nil }
        return defaults.bool(forKey: savedOriginalKey)
    }

    private static func rememberOriginalIfNeeded(current: Bool?) {
        guard defaults.object(forKey: savedOriginalKey) == nil else { return }
        // A missing key means the pointer was never customized.
        defaults.set(current ?? false, forKey: savedOriginalKey)
        defaults.synchronize()
    }

    private static func forgetOriginal() {
        defaults.removeObject(forKey: savedOriginalKey)
        defaults.synchronize()
    }

    // MARK: - HIServices SPI

    private typealias SetOverridden = @convention(c) (UInt8) -> Void

    private static let hiServices: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
        RTLD_LAZY | RTLD_LOCAL
    )

    private static let setCursorIsOverridden: SetOverridden? = {
        guard let handle = hiServices, let symbol = dlsym(handle, "_AXInterfaceSetCursorIsOverridden") else {
            return nil
        }
        return unsafeBitCast(symbol, to: SetOverridden.self)
    }()

    static var axSymbolAvailable: Bool { setCursorIsOverridden != nil }

    /// Tells the running accessibility system about the flag, then posts the
    /// notification System Settings posts after changing pointer colors.
    private static func notifySystem(overridden: Bool) {
        setCursorIsOverridden?(overridden ? 1 : 0)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDistributedCenter(),
            CFNotificationName(notificationName as CFString),
            nil,
            nil,
            true
        )
    }

    // MARK: - Apply and restore

    /// Called by the daemon before each registration. Clears the flag when the
    /// experiment applies, and puts the original back when it no longer does.
    static func prepareForApply(reason: String) {
        guard isEnabled() else {
            if savedOriginal != nil {
                restoreOriginal(reason: "disabled (" + reason + ")")
            }
            return
        }

        // Decide from the live cfprefsd value. The file on disk can be stale in
        // either direction, so it only adds a reason to write: if either says
        // customized, write false.
        let beforeLive = readFlag()
        let beforeDisk = readFlagFromDisk()
        let liveCustomized = beforeLive == true
        let diskCustomized = beforeDisk.isCustomized == true
        rememberOriginalIfNeeded(current: beforeLive ?? beforeDisk.isCustomized)

        var report: [String: Any] = [
            "updated": ISO8601DateFormatter().string(from: Date()),
            "reason": reason,
            "enabled": true,
            "fullDiskAccess": fullDiskAccessDescription(),
            "axSymbol": axSymbolAvailable ? "found" : "missing",
            "flagBefore": describe(beforeLive),
            "flagBeforeLive": describe(beforeLive),
            "flagBeforeCached": describe(beforeLive),
            "flagBeforeOnDisk": beforeDisk.description,
            "savedOriginal": describe(savedOriginal)
        ]

        if liveCustomized || diskCustomized {
            let synced = writeFlag(false)
            // Tell the accessibility system whenever the live flag was 1, or
            // when the file suggested it was.
            notifySystem(overridden: false)
            // Fresh read of the live value after a new synchronize.
            let afterLive = readFlag()
            let disk = readDiskWaiting(for: false)
            // A write counts when the synchronize succeeded and the live value
            // reads back 0. The file on disk is reported but may lag.
            let succeeded = synced && (afterLive ?? false) == false
            report["wrote"] = "false"
            report["synchronize"] = synced ? "yes" : "no"
            report["flagAfterLive"] = describe(afterLive)
            report["flagAfterCached"] = describe(afterLive)
            report["flagAfter"] = disk.description
            report["flagAfterOnDisk"] = disk.description
            report["readBackZero"] = (afterLive ?? false) == false ? "yes" : "no"
            report["writeSucceeded"] = succeeded ? "yes" : "no"
            if !succeeded {
                var why = synced ? "" : "CFPreferencesAppSynchronize failed"
                if (afterLive ?? false) != false {
                    why += (why.isEmpty ? "" : "; ") + "live value still \(describe(afterLive))"
                }
                if fullDiskAccessDescription() == "no" {
                    why += "; the daemon has no Full Disk Access"
                }
                report["failure"] = why
            }
        } else {
            let afterLive = readFlag()
            let disk = readFlagFromDisk()
            report["wrote"] = "no (already \(describe(beforeLive)))"
            report["flagAfterLive"] = describe(afterLive)
            report["flagAfter"] = disk.description
            report["flagAfterOnDisk"] = disk.description
            report["readBackZero"] = (afterLive ?? false) == false ? "yes" : "no"
        }
        saveReport(report)
    }

    /// Restores the remembered original flag. Safe to call when nothing was saved.
    @discardableResult
    static func restoreOriginal(reason: String) -> Bool {
        guard let original = savedOriginal else { return false }
        let beforeLive = readFlag()
        let beforeDisk = readFlagFromDisk()
        var synced = true
        var wrote = false
        // Write on restore unless the live value already equals the original.
        // An unset key counts as not customized (false).
        if (beforeLive ?? false) != original {
            synced = writeFlag(original)
            notifySystem(overridden: original)
            wrote = true
        }
        let afterLive = readFlag()
        let disk = readDiskWaiting(for: original)
        // Success: synchronize succeeded and the live value matches. The file
        // on disk is reported but may lag.
        let restored = synced && (afterLive ?? false) == original
        // Keep the saved original when the restore did not stick, so a
        // later stop can try again.
        if restored {
            forgetOriginal()
        }
        var report: [String: Any] = [
            "updated": ISO8601DateFormatter().string(from: Date()),
            "reason": "restore: " + reason,
            "enabled": false,
            "fullDiskAccess": fullDiskAccessDescription(),
            "axSymbol": axSymbolAvailable ? "found" : "missing",
            "savedOriginal": describe(original),
            "flagBefore": describe(beforeLive),
            "flagBeforeLive": describe(beforeLive),
            "flagBeforeOnDisk": beforeDisk.description,
            "wrote": wrote ? describe(original) : "no (already \(describe(original)))",
            "synchronize": synced ? "yes" : "no",
            "flagAfterLive": describe(afterLive),
            "flagAfterCached": describe(afterLive),
            "flagAfter": disk.description,
            "flagAfterOnDisk": disk.description,
            "writeSucceeded": restored ? "yes" : "no"
        ]
        if !restored {
            var why = synced ? "" : "CFPreferencesAppSynchronize failed"
            if (afterLive ?? false) != original {
                why += (why.isEmpty ? "" : "; ") + "live value is \(describe(afterLive)), expected \(describe(original))"
            }
            report["failure"] = why
        }
        saveReport(report)
        return true
    }

    /// If the daemon died without restoring, the saved original is still in
    /// cursoradmin's preferences. Called by `cursoradmin stop` and at daemon start.
    /// Also restores when the daemon starts after stop already unloaded it
    /// but the flag was cleared again in between.
    static func restoreIfLeftBehind(reason: String) {
        if savedOriginal != nil && (!isEnabled() || !LaunchAgent.isLoaded()) {
            restoreOriginal(reason: reason)
        }
    }

    // MARK: - Full Disk Access

    /// Tries to read files that only Full Disk Access can open.
    /// Returns "yes", "no", or "unknown" when neither probe file exists.
    static func fullDiskAccessDescription() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probes = [
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Safari/Bookmarks.plist"
        ]
        var denied = false
        for path in probes {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return "yes"
            }
            if errno == EPERM || errno == EACCES {
                denied = true
            }
        }
        return denied ? "no" : "unknown"
    }

    // MARK: - Diagnostics

    private static func saveReport(_ report: [String: Any]) {
        lastReport = report
        (report as NSDictionary).write(to: diagnosticsURL, atomically: true)
    }

    static func logSummary() -> String {
        let r = lastReport
        guard !r.isEmpty else { return "customized flag: no report" }
        let keys = ["reason", "fullDiskAccess", "flagBeforeLive", "flagBeforeOnDisk", "wrote", "synchronize", "flagAfterLive", "flagAfterOnDisk", "readBackZero", "writeSucceeded", "failure", "savedOriginal"]
        let parts = keys.compactMap { key -> String? in
            guard let value = r[key] else { return nil }
            return "\(key)=\(value)"
        }
        return "customized flag: " + parts.joined(separator: " ")
    }

    /// Lines for `cursoradmin fullstatus`. The daemon's saved report is shown
    /// because a terminal run of fullstatus is credited to the terminal, not the app.
    static func fullStatusLines() -> [String] {
        var lines: [String] = []
        let settings = SettingsStore.load()
        lines.append("cursoradmin:overrideCustomizedFlag = \(settings.overrideCustomizedFlag ? "yes" : "no")")
        lines.append("cursoradmin:overrideActive = \(isEnabled(settings: settings) ? "yes" : "no")")
        lines.append("cursoradmin:cursorIsCustomized = \"\(describe(readFlag()))\"")
        lines.append("cursoradmin:cursorIsCustomized:onDisk = \"\(readFlagFromDisk().description)\"")
        lines.append("cursoradmin:savedOriginalCursorIsCustomized = \"\(describe(savedOriginal))\"")
        lines.append("cursoradmin:fullDiskAccess:thisProcess = \"\(fullDiskAccessDescription())\"")
        lines.append("cursoradmin:axSetCursorIsOverridden = \"\(axSymbolAvailable ? "found" : "missing")\"")
        if let report = NSDictionary(contentsOf: diagnosticsURL) as? [String: Any] {
            for key in ["updated", "reason", "fullDiskAccess", "axSymbol", "savedOriginal", "flagBefore", "flagBeforeLive", "flagBeforeCached", "flagBeforeOnDisk", "wrote", "synchronize", "flagAfterLive", "flagAfterCached", "flagAfter", "flagAfterOnDisk", "readBackZero", "writeSucceeded", "failure"] {
                if let value = report[key] {
                    lines.append("cursoradmin:flagExperiment:\(key) = \"\(value)\"")
                }
            }
        } else {
            lines.append("cursoradmin:flagExperiment = \"no daemon report yet\"")
        }
        return lines
    }
}
