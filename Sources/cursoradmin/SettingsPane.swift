import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

/// Kind of a line in the window's live status list.
enum StatusKind {
    case progress
    case ok
    case warning

    var symbol: String {
        switch self {
        case .progress: return "arrow.triangle.2.circlepath"
        case .ok: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        }
    }
}

struct StatusLine: Identifiable, Equatable {
    let id = UUID()
    let kind: StatusKind
    let text: String
}

// MARK: - Model

/// Bridges the window to the same settings and service code the CLI uses.
final class PaneModel: ObservableObject {
    weak var controller: StatusWindowController?

    @Published var settings = SettingsStore.load()
    @Published var presetNames: [String] = PresetStore.names()
    @Published var presetSelection: String = ""
    @Published var presetSaving = false
    @Published var presetNewName = ""
    @Published var presetMessage: String?
    @Published var presetRenaming = false
    @Published var presetRenameText = ""
    @Published var activePreset: String? = PresetStore.activeName()
    @Published var running = false
    @Published var verification = "not applied"
    @Published var preview: NSImage?
    @Published var shapeError: String?
    @Published var showFDAWarning = false
    @Published var needsLoginItems = false
    @Published var busy = false
    @Published var confirmUninstall = false
    @Published var importingSVG = false
    /// Recent status lines, oldest first. At most maxStatusLines are kept.
    @Published var statusLines: [StatusLine] = []
    /// Recent "reapplied" lines from the background service log, oldest first.
    @Published var daemonActivity: [StatusLine] = []
    private var daemonActivityKey = ""

    static let maxStatusLines = 4
    /// True when the last start failed with exit 78; shows a Re-register button.
    @Published var canReregister = false
    /// True when the registration is stale (the app was updated), so it needs re-registering.
    @Published var registrationStale = false
    /// True when launchd reports exit code 78 for the service.
    @Published var serviceExit78 = false
    /// True when Login Items blocks the background service.
    @Published var loginItemsBlocked = false
    private var refreshing = false
    private var autoReregistering = false
    private var autoReregisterAttempts = 0
    @Published var logText = "No log yet"
    @Published var confirmClearLog = false
    private var logTimer: DispatchSourceTimer?
    private var logStamp: (size: UInt64, modified: Date)?

    var appliedDescription: String {
        let shape = settings.shape.isEmpty ? "triangle" : settings.shape
        let name = shape.contains("/") ? (shape as NSString).lastPathComponent : shape
        return "\(name), \(String(format: "%.1f", AppSettings.clampScale(settings.scale)))×"
    }

    // MARK: Log

    static var logFileURL: URL { LaunchAgent.logURL }

    /// Tails the log once a second, off the main thread, while the Status pane is shown.
    func startLogWatch() {
        stopLogWatch()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: 1.0)
        timer.setEventHandler { [weak self] in self?.readLog() }
        timer.resume()
        logTimer = timer
    }

    func stopLogWatch() {
        logTimer?.cancel()
        logTimer = nil
    }

    /// Reads the last ~500 lines. Handles a missing, rotated or truncated file.
    private func readLog() {
        let url = Self.logFileURL
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: url.path) else {
            logStamp = nil
            publishLog("No log yet")
            return
        }
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date) ?? Date.distantPast
        if let stamp = logStamp, stamp.size == size, stamp.modified == modified { return }
        logStamp = (size, modified)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            publishLog("No log yet")
            return
        }
        defer { try? handle.close() }
        // Read at most the last 512 KB.
        let limit: UInt64 = 512 * 1024
        if size > limit {
            try? handle.seek(toOffset: size - limit)
        }
        let data = (try? handle.readToEnd()) ?? Data()
        var lines = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if size > limit, !lines.isEmpty { lines.removeFirst() }
        if lines.last == "" { lines.removeLast() }
        if lines.count > 500 { lines = Array(lines.suffix(500)) }
        publishLog(lines.isEmpty ? "The log is empty" : lines.joined(separator: "\n"))
        let reapplies = lines.filter { $0.contains("reapplied (") || $0.contains("apply failed") }.suffix(Self.maxStatusLines)
        let activity = reapplies.map { line -> StatusLine in
            let warning = line.contains("read-back failed") || line.contains("apply failed")
            return StatusLine(kind: warning ? .warning : .ok, text: line)
        }
        let key = activity.map(\.text).joined(separator: "\n")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.daemonActivityKey != key else { return }
            self.daemonActivityKey = key
            self.daemonActivity = activity
        }
    }

    private func publishLog(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.logText != text else { return }
            self.logText = text
        }
    }

    func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logText, forType: .string)
    }

    func clearLog() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let url = Self.logFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                try? Data().write(to: url)
            }
            self?.logStamp = nil
            self?.readLog()
        }
    }

    func revealLog() {
        let url = Self.logFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    let daemonIsThisProcess: Bool
    private var timer: Timer?
    private var settingsObserver: NSObjectProtocol?

    init(daemonIsThisProcess: Bool) {
        self.daemonIsThisProcess = daemonIsThisProcess
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
        settingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.cursoradmin.settingsDidChange"), object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let current = SettingsStore.load()
            if current != self.settings {
                self.settings = current
                self.updatePreview()
            }
        }
    }

    deinit {
        timer?.invalidate()
        if let settingsObserver {
            DistributedNotificationCenter.default().removeObserver(settingsObserver)
        }
    }

    func refresh() {
        settings = SettingsStore.load()
        refreshStatus()
        updatePreview()
    }

    /// Checks the service off the main thread (launchctl print can take time),
    /// then publishes the result on the main thread.
    func refreshStatus() {
        if refreshing { return }
        refreshing = true
        let daemonIsThisProcess = self.daemonIsThisProcess
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let isRunning = daemonIsThisProcess || LaunchAgent.isRunning()
            let checks = isRunning ? CursorRegistrar.verifyExpected() : []
            let warn = ColorsSectionWarning.shouldShow()
            let stale = LaunchAgent.registrationIsStale()
            let exit78 = !isRunning && LaunchAgent.jobInfo()?.lastExitCode == 78
            let blocked = LaunchAgent.usesServiceManagement
                && SMAppService.agent(plistName: LaunchAgent.plistName).status == .requiresApproval
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshing = false
                self.applyStatus(isRunning: isRunning, checks: checks, warn: warn)
                if stale != self.registrationStale { self.registrationStale = stale }
                if exit78 != self.serviceExit78 { self.serviceExit78 = exit78 }
                if blocked != self.loginItemsBlocked { self.loginItemsBlocked = blocked }
                // Stale registration (rebuilt app, exit 78, launch constraint): re-register automatically.
                if stale && !isRunning && !self.busy && !self.autoReregistering && self.autoReregisterAttempts < 3 {
                    self.autoReregisterAttempts += 1
                    self.autoReregistering = true
                    self.checkForUpdate(automatic: true)
                }
                if isRunning { self.autoReregisterAttempts = 0 }
            }
        }
    }

    private func applyStatus(isRunning: Bool, checks: [RegistrationCheck], warn: Bool) {
        if isRunning != running { running = isRunning }
        let checks = isRunning ? CursorRegistrar.verifyExpected() : []
        let text: String
        if checks.isEmpty {
            text = "not applied"
        } else {
            text = checks.allSatisfy(\.verified) ? "PASS" : "FAIL"
        }
        if text != verification { verification = text }
        let warn = ColorsSectionWarning.shouldShow()
        if warn != showFDAWarning { showFDAWarning = warn }
        if isRunning && needsLoginItems { needsLoginItems = false }
    }

    func updatePreview() {
        let shape = ShapeResolver.resolve(settings: settings)
        shapeError = shape.error
        let appearance = AppearanceResolver.resolve(settings: settings)
        let rendered = CursorRenderer.render(
            shape.artwork,
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth,
            outlineOpacity: appearance.outlineOpacity,
            mirror: appearance.mirror,
            pointerScale: appearance.scale
        )
        if rendered.images.count > 1 {
            preview = NSImage(cgImage: rendered.images[1], size: NSSize(width: 48, height: 48))
        }
    }

    /// Adds a line to the live status list, dropping the oldest ones.
    func log(_ kind: StatusKind, _ text: String) {
        statusLines.append(StatusLine(kind: kind, text: text))
        if statusLines.count > Self.maxStatusLines {
            statusLines.removeFirst(statusLines.count - Self.maxStatusLines)
        }
    }

    /// First launch: install automatically and report each step in the status list.
    func performInstall(binary: String) {
        log(.progress, "Installing cursoradmin…")
        inBackground({ FinderInstall.install(binary: binary) }) { [weak self] outcome in
            guard let self else { return }
            for (kind, text) in outcome.lines {
                self.log(kind, text)
            }
            if outcome.requiresApproval {
                self.needsLoginItems = true
                self.log(.warning, LoginItemsHelp.title)
            }
            self.canReregister = outcome.exit78
            self.refresh()
        }
    }

    /// On app launch: replace a stale registration from a previous build.
    func checkForUpdate(automatic: Bool = false) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard LaunchAgent.registrationIsStale() else {
                DispatchQueue.main.async { if automatic { self?.autoReregistering = false } }
                return
            }
            DispatchQueue.main.async {
                guard let self else { return }
                guard !self.busy else {
                    if automatic { self.autoReregistering = false }
                    return
                }
                self.log(.progress, "Updated app detected — re-registering the background service…")
                self.inBackground({ () -> (LaunchAgent.StartResult?, Bool) in
                    guard let result = try? LaunchAgent.reregister() else { return (nil, false) }
                    return (result, result.running ? PaneModel.appliedOK() : false)
                }) { [weak self] outcome in
                    guard let self else { return }
                    if automatic { self.autoReregistering = false }
                    guard let result = outcome.0 else {
                        self.log(.warning, "Could not re-register the background service.")
                        return
                    }
                    if result.running { self.serviceExit78 = false; self.canReregister = false }
                    if result.requiresApproval {
                        self.needsLoginItems = true
                        self.log(.warning, LoginItemsHelp.title)
                    } else if result.running {
                        self.log(.ok, LaunchAgent.updatedMessage)
                        self.log(outcome.1 ? .ok : .warning, "Verification: \(outcome.1 ? "PASS" : "FAIL")")
                    } else {
                        self.log(.warning, result.message ?? "The background service is not running.")
                        self.canReregister = result.exit78
                    }
                }
            }
        }
    }

    func reloadPresets() {
        presetNames = PresetStore.names()
        activePreset = PresetStore.activeName()
        if !presetNames.contains(presetSelection) { presetSelection = presetNames.first ?? "" }
    }

    func applySelectedPreset() {
        guard !presetSelection.isEmpty else { return }
        if PresetStore.apply(name: presetSelection) {
            settings = SettingsStore.load()
            updatePreview()
            reloadPresets()
            presetMessage = "Applied “\(presetSelection)”"
        }
    }

    func deleteSelectedPreset() {
        guard !presetSelection.isEmpty else { return }
        _ = try? PresetStore.delete(name: presetSelection)
        reloadPresets()
    }

    /// True when an active preset exists and the current settings differ from it.
    var activePresetModified: Bool {
        guard let name = activePreset else { return false }
        _ = settings
        return !PresetStore.matchesCurrent(name)
    }

    func saveActivePreset() {
        guard let name = activePreset else {
            presetNewName = ""
            presetSaving = true
            return
        }
        do {
            try PresetStore.save(name: name)
            reloadPresets()
            presetMessage = "Saved “\(name)”"
        } catch {
            presetMessage = "Could not save the preset"
        }
    }

    func revertActivePreset() {
        guard let name = activePreset else { return }
        if PresetStore.apply(name: name) {
            settings = SettingsStore.load()
            updatePreview()
            reloadPresets()
            presetMessage = "Reverted to “\(name)”"
        }
    }

    func beginRenamePreset() {
        guard !presetSelection.isEmpty else { return }
        presetRenameText = presetSelection
        presetRenaming = true
    }

    func renameSelectedPreset() {
        let old = presetSelection
        let new = presetRenameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !old.isEmpty, !new.isEmpty else { return }
        do {
            if try PresetStore.rename(from: old, to: new) {
                reloadPresets()
                presetSelection = new
                presetMessage = "Renamed to “\(new)”"
            }
        } catch {
            presetMessage = "Could not rename the preset"
        }
    }

    func savePresetFromPrompt() {
        let name = presetNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            try PresetStore.save(name: name)
            reloadPresets()
            presetSelection = name
            activePreset = PresetStore.activeName()
            presetMessage = "Saved “\(name)”"
        } catch {
            presetMessage = "Could not save the preset"
        }
    }

    /// Saves a change through SettingsStore (which notifies the daemon).
    func update(_ change: (inout AppSettings) -> Void) {
        var next = SettingsStore.load()
        change(&next)
        SettingsStore.save(next)
        settings = next
        updatePreview()
    }

    // MARK: Service actions

    func toggleService() {
        if busy { return }
        if running {
            controller?.stopService()
        } else {
            startService()
        }
    }

    /// Runs work off the main thread and calls done on the main thread.
    func inBackground<T>(_ work: @escaping () -> T, done: @escaping (T) -> Void) {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let value = work()
            DispatchQueue.main.async {
                self?.busy = false
                done(value)
                self?.refreshStatus()
            }
        }
    }
    func startService() {
        log(.progress, "Starting the background service…")
        inBackground({ () -> (LaunchAgent.StartResult?, Bool, String?) in
            do {
                let result = try LaunchAgent.start()
                let ok = result.running ? PaneModel.appliedOK() : false
                return (result, ok, nil)
            } catch {
                return (nil, false, String(describing: error))
            }
        }) { [weak self] outcome in
            guard let self else { return }
            self.finishStart(outcome.0, applied: outcome.1, error: outcome.2)
        }
    }

    func reregisterService() {
        log(.progress, "Re-registering the background service…")
        inBackground({ () -> (LaunchAgent.StartResult?, Bool, String?) in
            do {
                let result = try LaunchAgent.reregister()
                let ok = result.running ? PaneModel.appliedOK() : false
                return (result, ok, nil)
            } catch {
                return (nil, false, String(describing: error))
            }
        }) { [weak self] outcome in
            guard let self else { return }
            if outcome.0 != nil {
                self.log(.ok, LaunchAgent.updatedMessage)
            }
            self.finishStart(outcome.0, applied: outcome.1, error: outcome.2, announceReregister: false)
        }
    }

    /// Applies the saved appearance and reports whether read-back passed.
    /// Call off the main thread.
    static func appliedOK() -> Bool {
        let applied = (try? CursorRegistrar.applyCurrentAppearance()) ?? []
        return !applied.isEmpty && applied.allSatisfy(\.verified)
    }

    private func finishStart(_ result: LaunchAgent.StartResult?, applied ok: Bool, error: String?, announceReregister: Bool = true) {
        canReregister = false
        guard let result else {
            log(.warning, error ?? "The background service did not start.")
            return
        }
        if result.reregistered && announceReregister {
            log(.ok, LaunchAgent.updatedMessage)
        }
        if result.running {
                log(ok ? .ok : .warning, "Started. Verification: \(ok ? "PASS" : "FAIL")")
                needsLoginItems = false
            } else if result.requiresApproval {
                log(.warning, "Not started: background permission for cursoradmin is off.")
                needsLoginItems = true
            } else {
                log(.warning, result.message ?? "The background service did not start.")
                canReregister = result.exit78
            }
    }
}

/// Full Disk Access warning condition, shared with the earlier Colors section.
enum ColorsSectionWarning {
    static func shouldShow() -> Bool {
        guard CustomizedFlag.readFlag() == true else { return false }
        guard let report = NSDictionary(contentsOf: CustomizedFlag.diagnosticsURL) as? [String: Any] else {
            return false
        }
        let noAccess = (report["fullDiskAccess"] as? String) == "no"
        let writeFailed = (report["writeSucceeded"] as? String) == "no"
        return noAccess || writeFailed
    }
}



/// Sidebar status summary, like the System Settings notification row.
/// Colors mean state: red needs action, yellow is a warning, green is fine.
enum SidebarHealth {
    case error(String)
    case warning(String)
    case ok(String)

    var text: String {
        switch self {
        case .error(let text), .warning(let text), .ok(let text): return text
        }
    }

    var color: Color {
        switch self {
        case .error: return Color(nsColor: .systemRed)
        case .warning: return Color(nsColor: .systemYellow)
        case .ok: return Color(nsColor: .systemGreen)
        }
    }

    var symbol: String? {
        switch self {
        case .error: return "exclamationmark"
        case .warning, .ok: return nil
        }
    }
}

extension PaneModel {
    var sidebarHealth: SidebarHealth {
        if needsLoginItems || loginItemsBlocked { return .error("Login Items blocked") }
        if canReregister || serviceExit78 { return .error("Service failed (exit 78)") }
        if verification == "FAIL" { return .error("Verification failed") }
        if registrationStale && !running { return .warning("Re-register needed") }
        if !running { return .warning("Service stopped") }
        if registrationStale { return .warning("Re-register needed") }
        if verification != "PASS" { return .warning("Pointer not applied") }
        return .ok("Running")
    }
}

// MARK: - Sidebar items

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case pointer, colors, presets, status, advanced, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pointer: return "Pointer"
        case .colors: return "Colors"
        case .presets: return "Presets"
        case .status: return "Status"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .pointer: return "cursorarrow"
        case .colors: return "paintpalette"
        case .presets: return "bookmark"
        case .status: return "waveform.path.ecg"
        case .advanced: return "slider.horizontal.3"
        case .about: return "info.circle"
        }
    }

    var tileColor: Color {
        switch self {
        case .pointer: return .blue
        case .colors: return .orange
        case .presets: return .indigo
        case .status: return .green
        case .advanced: return .purple
        case .about: return .gray
        }
    }

    /// Words the sidebar search matches, besides the title.
    var keywords: [String] {
        switch self {
        case .pointer: return ["shape", "pointer size", "scale", "triangle", "dot", "svg"]
        case .colors: return ["outline", "fill", "outline width", "opacity", "follow system settings", "reset colors"]
        case .presets: return ["preset", "presets", "save", "apply", "rename", "revert"]
        case .status: return ["service", "running", "stopped", "start", "stop", "re-register", "verification", "log", "login items"]
        case .advanced: return ["redraw", "forcerefresh", "customized", "full disk access"]
        case .about: return ["version", "build", "sdk", "repo", "uninstall"]
        }
    }
}

/// Selection and back/forward history, like System Settings.
final class NavigationModel: ObservableObject {
    @Published private(set) var selection: SidebarItem = .pointer
    @Published var search = ""
    private var history: [SidebarItem] = [.pointer]
    private var index = 0
    private var changingFromHistory = false

    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < history.count - 1 }

    func select(_ item: SidebarItem?) {
        guard let item, item != selection else { return }
        selection = item
        if changingFromHistory {
            changingFromHistory = false
            return
        }
        if index < history.count - 1 {
            history.removeSubrange((index + 1)...)
        }
        history.append(item)
        index = history.count - 1
    }

    func goBack() {
        guard canGoBack else { return }
        index -= 1
        changingFromHistory = true
        selection = history[index]
        changingFromHistory = false
    }

    func goForward() {
        guard canGoForward else { return }
        index += 1
        changingFromHistory = true
        selection = history[index]
        changingFromHistory = false
    }
}

/// Our own triangle pointer, the Magnes geometry from cursoroutline.svg, as a
/// SwiftUI shape. Fill and outline together give the pointer's silhouette.
struct PointerGlyph: Shape {
    /// Centroid of the pointer silhouette (fill plus outline), computed by
    /// drawing both paths into a small bitmap and averaging the covered pixels.
    static func silhouetteCentroid(fill: CGPath, outline: CGPath) -> CGPoint? {
        let box = fill.boundingBoxOfPath.union(outline.boundingBoxOfPath)
        guard box.width > 0, box.height > 0 else { return nil }
        let pixels = 256
        let scale = CGFloat(pixels) / max(box.width, box.height)
        let width = max(1, Int((box.width * scale).rounded(.up)))
        let height = max(1, Int((box.height * scale).rounded(.up)))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(outline)
        context.fillPath()
        context.addPath(fill)
        context.fillPath()
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height)
        var sumX = 0.0, sumY = 0.0, count = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let v = Double(bytes[y * width + x])
                if v > 0 {
                    sumX += v * (Double(x) + 0.5)
                    sumY += v * (Double(y) + 0.5)
                    count += v
                }
            }
        }
        guard count > 0 else { return nil }
        // Bitmap rows follow the path's own y axis, so no flip is needed.
        let px = CGFloat(sumX / count) / scale + box.minX
        let py = CGFloat(sumY / count) / scale + box.minY
        return CGPoint(x: px, y: py)
    }


    func path(in rect: CGRect) -> Path {
        guard let artwork = try? ArtworkLoader.loadPointer() else {
            return Path()
        }
        let combined = CGMutablePath()
        combined.addPath(artwork.fill)
        combined.addPath(artwork.outline)
        let bounds = combined.boundingBoxOfPath
        guard bounds.width > 0, bounds.height > 0 else { return Path() }
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        // Optical centering: a pointer's visual center is its centroid, which
        // lies left of the bounding-box center. Move the glyph halfway from the
        // bounding-box center toward the centroid, as a fraction of the bounds,
        // so the correction scales with the tile (sidebar 16/20/24 pt, hero 3x).
        let optical: CGFloat = 0.5
        let centroid = Self.silhouetteCentroid(fill: artwork.fill, outline: artwork.outline)
            ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let anchorX = bounds.midX + optical * (centroid.x - bounds.midX)
        let anchorY = bounds.midY + optical * (centroid.y - bounds.midY)
        // SVG and SwiftUI are both y-down, so no flip is needed.
        var transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -anchorX, y: -anchorY)
        guard let scaled = combined.copy(using: &transform) else { return Path() }
        return Path(scaled)
    }
}

/// Real macOS System Settings icons, loaded at runtime and cached.
enum SystemSettingsIcons {
    private static var cache: [SidebarItem: NSImage?] = [:]
    private static var extensions: [(name: String, path: String)]?

    private static func installedExtensions() -> [(name: String, path: String)] {
        if let extensions { return extensions }
        let directory = "/System/Library/ExtensionKit/Extensions"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        let found = names.filter { $0.hasSuffix(".appex") }.map { name in
            (name: name.lowercased(), path: directory + "/" + name)
        }
        extensions = found
        return found
    }

    /// Keywords matched case-insensitively against extension bundle names.
    private static func keywords(for item: SidebarItem) -> [[String]] {
        switch item {
        case .colors: return [["appearance"]]
        case .advanced: return [["general"]]
        case .about: return [["about"]]
        default: return []
        }
    }

    /// The system icon for an item, or nil when none is found.
    static func icon(for item: SidebarItem) -> NSImage? {
        if let cached = cache[item] { return cached }
        var image: NSImage?
        switch item {
        case .pointer:
            image = nil
        case .status:
            let path = "/System/Applications/Utilities/Activity Monitor.app"
            if FileManager.default.fileExists(atPath: path) {
                image = NSWorkspace.shared.icon(forFile: path)
            }
        case .about:
            image = match(keywords(for: .about)) ?? NSApp.applicationIconImage
        default:
            image = match(keywords(for: item))
        }
        cache[item] = image
        return image
    }

    /// First extension whose name contains one of the keyword groups' words,
    /// preferring names that start with the keyword.
    private static func match(_ groups: [[String]]) -> NSImage? {
        let all = installedExtensions()
        for group in groups {
            for keyword in group {
                let candidates = all.filter { $0.name.contains(keyword) }
                let best = candidates.first { $0.name.hasPrefix(keyword) } ?? candidates.first
                if let best { return NSWorkspace.shared.icon(forFile: best.path) }
            }
        }
        return nil
    }
}

/// Sidebar icon size from System Settings > Appearance > Sidebar icon size.
enum SidebarIconSize {
    /// NSTableViewDefaultSizeMode: 1 small, 2 medium, 3 large.
    static func defaultsMode() -> Int {
        let value = UserDefaults.standard.integer(forKey: "NSTableViewDefaultSizeMode")
        return value == 0 ? 2 : value
    }

    static func tileSide(mode: Int) -> CGFloat {
        switch mode {
        case 1: return 16
        case 3: return 24
        default: return 20
        }
    }
}

/// Fallback for macOS 13: follows the defaults value and its change notification.
final class SidebarSizeDefaults: ObservableObject {
    @Published var mode = SidebarIconSize.defaultsMode()
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let mode = SidebarIconSize.defaultsMode()
            if mode != self.mode { self.mode = mode }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

/// Small colored rounded-square icon with a white SF Symbol, like System Settings.
/// The tile follows the system sidebar icon size and updates live.
/// How an icon tile is drawn.
enum SidebarTileStyle {
    /// Colored tile with a white glyph.
    case colored
    /// Sidebar row in monochrome mode: a plain glyph in the secondary color, no tile.
    case monochromeGlyph
    /// Hero card in monochrome mode: a neutral gray tile with a white glyph.
    case grayTile
}

struct SidebarTile: View {
    let item: SidebarItem
    /// Multiplier for larger uses, such as the hero card.
    var scale: CGFloat = 1
    var style: SidebarTileStyle = .colored

    var body: some View {
        if #available(macOS 14.0, *) {
            EnvironmentSizedSidebarTile(item: item, scale: scale, style: style)
        } else {
            DefaultsSizedSidebarTile(item: item, scale: scale, style: style)
        }
    }
}

@available(macOS 14.0, *)
private struct EnvironmentSizedSidebarTile: View {
    let item: SidebarItem
    var scale: CGFloat = 1
    var style: SidebarTileStyle = .colored
    @Environment(\.sidebarRowSize) private var rowSize

    var body: some View {
        let mode: Int
        switch rowSize {
        case .small: mode = 1
        case .large: mode = 3
        default: mode = 2
        }
        return SidebarTileShape(item: item, side: SidebarIconSize.tileSide(mode: mode) * scale, style: style)
    }
}

private struct DefaultsSizedSidebarTile: View {
    let item: SidebarItem
    var scale: CGFloat = 1
    var style: SidebarTileStyle = .colored
    @StateObject private var size = SidebarSizeDefaults()

    var body: some View {
        SidebarTileShape(item: item, side: SidebarIconSize.tileSide(mode: size.mode) * scale, style: style)
    }
}

private struct SidebarTileShape: View {
    let item: SidebarItem
    let side: CGFloat
    var style: SidebarTileStyle = .colored

    private var tileFill: AnyShapeStyle {
        switch style {
        case .grayTile:
            return AnyShapeStyle(LinearGradient(
                colors: [Color(nsColor: .systemGray).opacity(0.85), Color(nsColor: .systemGray)],
                startPoint: .top, endPoint: .bottom))
        default:
            return AnyShapeStyle(item.tileColor)
        }
    }

    @ViewBuilder private var glyph: some View {
        if item == .pointer {
            PointerGlyph()
                .fill(style == .monochromeGlyph ? Color.secondary : Color.white)
        } else {
            Image(systemName: item.symbol)
                .resizable()
                .scaledToFit()
                .font(.body.weight(.semibold))
                .foregroundColor(style == .monochromeGlyph ? .secondary : .white)
        }
    }

    var body: some View {
        if style == .monochromeGlyph {
            glyph
                .padding(side * 0.08)
                .frame(width: side, height: side)
        } else if style == .colored, item != .pointer, let image = SystemSettingsIcons.icon(for: item) {
            // Colored mode uses the real System Settings icon.
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: side, height: side)
        } else if style == .colored, item != .pointer {
            // Nothing found: fall back to the monochrome glyph.
            glyph
                .padding(side * 0.08)
                .frame(width: side, height: side)
        } else {
            // Pointer keeps its blue tile; the monochrome hero uses the gray tile.
            RoundedRectangle(cornerRadius: side * 0.25, style: .continuous)
                .fill(tileFill)
                .frame(width: side, height: side)
                .overlay(
                    glyph
                        .padding(side * 0.22)
                )
        }
    }
}


/// Glass buttons on macOS 26 and later. Earlier versions keep the standard button.
struct GlassButtonStyleModifier: ViewModifier {
    var prominent = false

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            content
        }
    }
}

/// Status indicator on the Status sidebar row: an SF Symbol sized by the
/// caption2 text style, so it follows the sidebar size, in the state's color.
/// Errors use exclamationmark.circle.fill.
struct SidebarStatusBadge: View {
    let health: SidebarHealth

    var body: some View {
        Image(systemName: health.symbol == nil ? "circle.fill" : "exclamationmark.circle.fill")
            .font(.caption2)
            .foregroundStyle(health.color)
            .accessibilityLabel(health.text)
    }
}

/// Pins the glass search at the top of the sidebar on macOS 26 and later.
struct PinnedSidebarSearch: ViewModifier {
    @Binding var text: String
    let pinned: Bool

    func body(content: Content) -> some View {
        if pinned {
            content.safeAreaInset(edge: .top, spacing: 0) {
                SidebarSearch(text: $text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        } else {
            content
        }
    }
}

/// Sidebar search: a native NSSearchField with the system body font, sized
/// large through the SwiftUI control size, like the System Settings sidebar
/// search. SwiftUI applies its environment control size (regular by default)
/// to hosted AppKit controls, so the size is set here, not on the NSSearchField.
struct SidebarSearch: View {
    @Binding var text: String

    var body: some View {
        SidebarSearchField(text: $text)
            .controlSize(.large)
    }
}

/// Native search field. Its size comes from the SwiftUI environment.
struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search"
        field.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        Self.applySearchColors(field)
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        return field
    }

    /// Placeholder in placeholderTextColor, magnifier in secondaryLabelColor.
    /// Semantic colors, so dark mode and accessibility settings carry over.
    static func applySearchColors(_ field: NSSearchField) {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderAttributedString = NSAttributedString(
            string: "Search",
            attributes: [.foregroundColor: NSColor.placeholderTextColor, .font: font]
        )
        if let cell = field.cell as? NSSearchFieldCell, let button = cell.searchButtonCell {
            let config = NSImage.SymbolConfiguration(pointSize: NSFont.systemFontSize, weight: .regular)
                .applying(NSImage.SymbolConfiguration(hierarchicalColor: .secondaryLabelColor))
            if let image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?
                .withSymbolConfiguration(config) {
                button.image = image
            }
        }
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.owner = self
        Self.applySearchColors(field)
        if field.stringValue != text, field.currentEditor() == nil {
            field.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: SidebarSearchField
        init(owner: SidebarSearchField) { self.owner = owner }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            owner.text = field.stringValue
        }
    }
}

// MARK: - Pane

struct SettingsPane: View {
    @ObservedObject var model: PaneModel
    @ObservedObject var navigation: NavigationModel

    private var visibleItems: [SidebarItem] {
        let query = navigation.search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return SidebarItem.allCases }
        return SidebarItem.allCases.filter { item in
            item.title.lowercased().contains(query) || item.keywords.contains { $0.contains(query) }
        }
    }

    private var selectionBinding: Binding<SidebarItem?> {
        Binding(
            get: { navigation.selection },
            set: { navigation.select($0) }
        )
    }


    var body: some View {
        sidebar
    }
    private var sidebar: some View {
        // The list is the whole sidebar, so the header and search use the list's
        // own insets and the safe area below the titlebar.
        List(selection: selectionBinding) {
                Section {
                    if !pinsSearch {
                        SidebarSearch(text: $navigation.search)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    accountRow
                }
                ForEach(Array(sidebarGroups.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group) { item in
                            HStack {
                            Group {
                                if model.settings.monochromeSidebarIcons && item != .pointer {
                                    // Native Label with a template SF Symbol follows the selection tint.
                                    Label(item.title, systemImage: item.symbol)
                                } else {
                                    Label {
                                        Text(item.title)
                                    } icon: {
                                        SidebarTile(item: item, style: model.settings.monochromeSidebarIcons ? .monochromeGlyph : .colored)
                                    }
                                }
                            }
                            if item == .status {
                                Spacer(minLength: 4)
                                SidebarStatusBadge(health: model.sidebarHealth)
                            }
                            }
                            .tag(item)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .modifier(PinnedSidebarSearch(text: $navigation.search, pinned: pinsSearch))
    }

    /// On macOS 26 and later the glass search floats over the list, which
    /// scrolls beneath it, like System Settings.
    private var pinsSearch: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// Sidebar groups, like System Settings: Pointer and Colors, then Status,
    /// then Advanced and About. The search filters the items.
    private var sidebarGroups: [[SidebarItem]] {
        let visible = visibleItems
        return [[SidebarItem.pointer, .colors, .presets], [.status], [.advanced, .about]]
            .map { group in group.filter { visible.contains($0) } }
            .filter { !$0.isEmpty }
    }

    /// Like the Apple Account row at the top of the System Settings sidebar.
    private var accountRow: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("cursoradmin")
                    .font(.headline)
                HStack(spacing: 4) {
                    Image(systemName: "circle.fill")
                        .font(.caption2)
                        .foregroundColor(model.sidebarHealth.color)
                    Text(model.sidebarHealth.text)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
        }
    }


    /// The detail column. The back/forward buttons and the pane title are
    /// AppKit toolbar items, so they sit right after the sidebar.
    var detail: some View {
        Group {
            switch navigation.selection {
            case .pointer: pointerPane
            case .colors: colorsPane
            case .presets: presetsPane
            case .status: StatusPane(model: model)
            case .advanced: advancedPane
            case .about: aboutPane
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            "Uninstall cursoradmin?",
            isPresented: $model.confirmUninstall,
            titleVisibility: .visible
        ) {
            Button("Uninstall", role: .destructive) {
                model.controller?.performUninstall()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Uninstaller.confirmationText(options: Uninstaller.Options()))
        }
        .confirmationDialog(
            "Clear the log?",
            isPresented: $model.confirmClearLog,
            titleVisibility: .visible
        ) {
            Button("Clear", role: .destructive) {
                model.clearLog()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This empties ~/Library/Logs/cursoradmin.log.")
        }
        .fileImporter(
            isPresented: $model.importingSVG,
            allowedContentTypes: [UTType(filenameExtension: "svg") ?? .xml],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.update { $0.shape = url.path }
            }
        }
    }

    private var pointerPane: some View {
        Form {
            PaneHero(item: navigation.selection, monochrome: model.settings.monochromeSidebarIcons)
            Section {
                ActivePresetRow(model: model)
            }
            Section {
                LabeledContent("Shape") {
                    ShapePopup(model: model)
                        .frame(width: 150)
                }
                Toggle(isOn: Binding(
                    get: { model.settings.mirror },
                    set: { value in model.update { $0.mirror = value } }
                )) {
                    Text("Mirror")
                    Text("Left-handed variant: flip every cursor horizontally. The shadow still falls to the right and down.")
                }
                if let preview = model.preview {
                    let side = 36 * CGFloat(0.5 + 0.5 * AppSettings.clampScale(model.settings.scale))
                    LabeledContent("Preview") {
                        Image(nsImage: preview)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: side, height: side)
                            .frame(width: 72, height: 72)
                    }
                }
                if let error = model.shapeError {
                    Text(error)
                        .font(.callout)
                        .foregroundColor(.orange)
                }
                LabeledContent("Pointer size") {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(spacing: 2) {
                            TickSlider(
                                value: AppSettings.clampScale(model.settings.scale),
                                range: 1...4,
                                ticks: 8
                            ) { value in
                                let scale = (AppSettings.clampScale(value) * 10).rounded() / 10
                                model.update { $0.scale = scale }
                            }
                            .frame(width: 220)
                            HStack {
                                Text("Normal")
                                Spacer()
                                Text("Large")
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(width: 220)
                        }
                        NumericEntry(
                            value: AppSettings.clampScale(model.settings.scale),
                            suffix: "×",
                            decimals: 1,
                            placeholder: nil,
                            onCommit: { typed in
                                guard let typed else { return }
                                let scale = (AppSettings.clampScale(typed) * 10).rounded() / 10
                                model.update { $0.scale = scale }
                            },
                            onNudge: { direction, big in
                                let step = big ? 0.5 : 0.1
                                let scale = (AppSettings.clampScale(model.settings.scale + Double(direction) * step) * 10).rounded() / 10
                                model.update { $0.scale = scale }
                            }
                        )
                        .frame(width: 62, height: 22)
                        Stepper("", value: Binding(
                            get: { AppSettings.clampScale(model.settings.scale) },
                            set: { value in model.update { $0.scale = (value * 10).rounded() / 10 } }
                        ), in: 1...4, step: 0.1)
                        .labelsHidden()
                    }
                }
            }
            Section("Shadow") {
                Toggle(isOn: Binding(
                    get: { model.settings.shadow },
                    set: { value in model.update { $0.shadow = value } }
                )) {
                    Text("Shadow")
                }
                ShadowSliderRow(model: model, title: "Blur", keyPath: \.shadowBlur, range: 0...3, step: 0.1, scale: 1, suffix: " pt", decimals: 1)
                ShadowSliderRow(model: model, title: "Offset X", keyPath: \.shadowOffsetX, range: -2...2, step: 0.1, scale: 1, suffix: " pt", decimals: 1)
                ShadowSliderRow(model: model, title: "Offset Y (down)", keyPath: \.shadowOffsetY, range: -2...2, step: 0.1, scale: 1, suffix: " pt", decimals: 1)
                LabeledContent("Shadow color") {
                    ColorPicker("", selection: Binding(
                        get: {
                            let c = model.settings.shadowColor ?? .black
                            return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: model.settings.shadowOpacity)
                        },
                        set: { newColor in
                            let ns = NSColor(newColor).usingColorSpace(.sRGB) ?? .black
                            let c = RGBAColor(red: Double(ns.redComponent), green: Double(ns.greenComponent), blue: Double(ns.blueComponent), alpha: 1)
                            let alpha = (Double(ns.alphaComponent) * 100).rounded() / 100
                            model.update {
                                $0.shadowColor = c
                                $0.shadowOpacity = min(1, max(0, alpha))
                            }
                        }
                    ), supportsOpacity: true)
                    .labelsHidden()
                }
                .disabled(!model.settings.shadow)
                HStack {
                    Spacer()
                    Button("Reset shadow") {
                        model.update {
                            $0.shadow = true
                            $0.shadowOpacity = AppSettings.defaultShadowOpacity
                            $0.shadowBlur = AppSettings.defaultShadowBlur
                            $0.shadowOffsetX = AppSettings.defaultShadowOffsetX
                            $0.shadowOffsetY = AppSettings.defaultShadowOffsetY
                            $0.shadowColor = nil
                        }
                    }
                }
            }
            Section("Cursors") {
                ForEach(CursorType.all, id: \.id) { type in
                    LabeledContent(type.title) {
                        HStack(spacing: 8) {
                            CursorAssignmentPreview(model: model, type: type)
                            CursorAssignmentPopup(model: model, type: type)
                                .frame(width: 150)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .modifier(PresetSaveAlert(model: model))
    }

    private var presetsPane: some View {
        Form {
            PaneHero(item: navigation.selection, monochrome: model.settings.monochromeSidebarIcons)
            Section("Saved presets") {
                PresetsSection(model: model)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.reloadPresets() }
    }

    private var colorsPane: some View {
        Form {
            PaneHero(item: navigation.selection, monochrome: model.settings.monochromeSidebarIcons)
            Section {
                LabeledContent("Pointer outline color") {
                    ColorPicker("", selection: outlinePickerBinding, supportsOpacity: true)
                        .labelsHidden()
                        .disabled(model.settings.followSystemColors)
                }
                LabeledContent("Pointer fill color") {
                    ColorPicker("", selection: fillPickerBinding, supportsOpacity: true)
                        .labelsHidden()
                        .disabled(model.settings.followSystemColors)
                }
                LabeledContent("Outline width") {
                    HStack(spacing: 8) {
                        Slider(value: Binding(
                            get: { model.settings.outlineWidth ?? 0 },
                            set: { value in
                                let width = (value * 10).rounded() / 10
                                model.update { $0.outlineWidth = width }
                            }
                        ), in: 0...8)
                        .frame(width: 200)
                        NumericEntry(
                            value: model.settings.outlineWidth,
                            suffix: " pt",
                            decimals: 1,
                            placeholder: "artwork",
                            onCommit: { typed in
                                if let typed {
                                    let width = min(8, max(0, (typed * 10).rounded() / 10))
                                    model.update { $0.outlineWidth = width }
                                } else {
                                    model.update { $0.outlineWidth = nil }
                                }
                            },
                            onNudge: { direction, big in
                                let step = big ? 1.0 : 0.1
                                let width = min(8, max(0, ((model.settings.outlineWidth ?? 0) + Double(direction) * step) * 10).rounded() / 10)
                                model.update { $0.outlineWidth = width }
                            }
                        )
                        .frame(width: 66, height: 22)
                        Stepper("", value: Binding(
                            get: { model.settings.outlineWidth ?? 0 },
                            set: { value in model.update { $0.outlineWidth = (value * 10).rounded() / 10 } }
                        ), in: 0...8, step: 0.1)
                        .labelsHidden()
                    }
                }
                Toggle(isOn: Binding(
                    get: { model.settings.followSystemColors },
                    set: { value in model.update { $0.followSystemColors = value } }
                )) {
                    Text("Follow System Settings colors")
                    Text("Use the pointer fill and outline colors from System Settings > Accessibility > Display > Pointer. Colors set here do not need Full Disk Access.")
                }
                .toggleStyle(.switch)
                HStack {
                    Spacer()
                    Button("Reset Colors") {
                        model.update {
                            $0.fillColor = nil
                            $0.outlineColor = nil
                            $0.outlineWidth = nil
                            $0.outlineOpacity = 1
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var advancedPane: some View {
        Form {
            PaneHero(item: navigation.selection, monochrome: model.settings.monochromeSidebarIcons)
            Section {
                Picker("Icons", selection: Binding(
                    get: { model.settings.monochromeSidebarIcons ? "monochrome" : "colored" },
                    set: { value in model.update { $0.sidebarIcons = value == "monochrome" ? "monochrome" : "colored" } }
                )) {
                    Text("Colored").tag("colored")
                    Text("Monochrome").tag("monochrome")
                }
                .pickerStyle(.segmented)
                Toggle(isOn: Binding(
                    get: { model.settings.forceRefresh },
                    set: { value in model.update { $0.forceRefresh = value } }
                )) {
                    Text("Redraw the pointer after changes")
                    Text("Makes new colors and shapes show right away, without moving the pointer to another window.")
                }
                .toggleStyle(.switch)
                Toggle(isOn: Binding(
                    get: { model.settings.overrideCustomizedFlag },
                    set: { value in model.update { $0.overrideCustomizedFlag = value } }
                )) {
                    Text("Use System Settings colors even when macOS marks the pointer as customized")
                    Text("Clears cursorIsCustomized while cursoradmin runs, and puts the original value back on Stop. Needs Full Disk Access.")
                }
                .toggleStyle(.switch)
                if model.showFDAWarning {
                    LabeledContent {
                        Button("Open Full Disk Access") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } label: {
                        Text("Custom pointer colors are set in System Settings, so macOS hides the triangle. Reset them in System Settings, or give cursoradmin Full Disk Access.")
                            .foregroundColor(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var aboutPane: some View {
        Form {
            PaneHero(item: navigation.selection, monochrome: model.settings.monochromeSidebarIcons)
            Section {
                LabeledContent("Version", value: AppInfo.version)
                LabeledContent("Build SDK", value: AppInfo.sdkStamp)
                LabeledContent("Repository") {
                    Link("florencevision/CygnetCursor", destination: URL(string: "https://github.com/florencevision/CygnetCursor")!)
                }
            }
            Section {
                HStack {
                    Spacer()
                    Button("Uninstall cursoradmin…", role: .destructive) {
                        model.confirmUninstall = true
                    }
                    .disabled(model.busy)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var fillPickerBinding: Binding<Color> {
        Binding(
            get: {
                let c = AppearanceResolver.resolve(settings: model.settings).fill
                return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: model.settings.opacity)
            },
            set: { newColor in
                guard !model.settings.followSystemColors else { return }
                let ns = NSColor(newColor).usingColorSpace(.sRGB) ?? .black
                let c = RGBAColor(red: Double(ns.redComponent), green: Double(ns.greenComponent), blue: Double(ns.blueComponent), alpha: 1)
                let alpha = (Double(ns.alphaComponent) * 100).rounded() / 100
                model.update {
                    $0.fillColor = c
                    $0.opacity = min(1, max(0, alpha))
                }
            }
        )
    }

    private var outlinePickerBinding: Binding<Color> {
        Binding(
            get: {
                let c = AppearanceResolver.resolve(settings: model.settings).outline
                return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: model.settings.outlineOpacity)
            },
            set: { newColor in
                guard !model.settings.followSystemColors else { return }
                let ns = NSColor(newColor).usingColorSpace(.sRGB) ?? .white
                let c = RGBAColor(red: Double(ns.redComponent), green: Double(ns.greenComponent), blue: Double(ns.blueComponent), alpha: 1)
                let alpha = (Double(ns.alphaComponent) * 100).rounded() / 100
                model.update {
                    $0.outlineColor = c
                    $0.outlineOpacity = min(1, max(0, alpha))
                }
            }
        )
    }
}

/// Hero card at the top of each pane, like the General card in System Settings:
/// a large centered tile, the pane name in large bold text, and a one-line
/// secondary description.
struct PaneHero: View {
    let item: SidebarItem
    /// Follows the Icons setting: monochrome draws a neutral gray tile.
    var monochrome = false

    private var description: String {
        switch item {
        case .pointer: return "Pointer shape and size."
        case .colors: return "Pointer outline and fill colors, outline width and opacity."
        case .presets: return "Saved sets of settings: save, apply, rename or delete them."
        case .status: return "Background service status, recent activity and the log."
        case .advanced: return "Redraw and System Settings color options."
        case .about: return "Version, build and uninstall."
        }
    }

    var body: some View {
        Section {
            VStack(spacing: 8) {
                SidebarTile(item: item, scale: 3, style: monochrome ? .grayTile : .colored)
                Text(item.title)
                    .font(.largeTitle.bold())
                Text(description)
                    .font(.body)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical)
        }
    }
}

/// The Status pane: service controls, recent status lines and the live log.
struct StatusPane: View {
    @ObservedObject var model: PaneModel

    var body: some View {
        Form {
            PaneHero(item: .status, monochrome: model.settings.monochromeSidebarIcons)

            Section {
                LabeledContent {
                    HStack {
                        if model.busy {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button(model.running ? "Stop" : "Start") {
                            model.toggleService()
                        }
                        .disabled(model.busy)
                        .modifier(GlassButtonStyleModifier(prominent: true))
                        Button("Re-register") {
                            model.reregisterService()
                        }
                        .disabled(model.busy)
                        .modifier(GlassButtonStyleModifier())
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill")
                            .font(.caption2)
                            .foregroundColor(model.running ? Color.green : Color.secondary)
                        Text(model.running ? "Running" : "Stopped")
                    }
                }
                LabeledContent("Verification", value: model.verification)
                LabeledContent("Applied", value: model.appliedDescription)
            }

            Section("Recent activity") {
                if model.statusLines.isEmpty && model.daemonActivity.isEmpty && !model.needsLoginItems {
                    Text("No recent activity")
                        .foregroundColor(.secondary)
                }
                ForEach(model.daemonActivity) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: line.kind.symbol)
                            .foregroundColor(line.kind == .warning ? .orange : .secondary)
                        Text(line.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .font(.callout)
                }
                ForEach(model.statusLines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: line.kind.symbol)
                            .foregroundColor(line.kind == .warning ? .orange : .secondary)
                        Text(line.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .font(.callout)
                    .foregroundColor(.secondary)
                }
                if model.needsLoginItems {
                    LabeledContent {
                        Button("Open Login Items") {
                            LoginItemsHelp.openLoginItems()
                        }
                        .controlSize(.small)
                    } label: {
                        Text(LoginItemsHelp.title)
                        Text("Open System Settings › General › Login Items & Extensions, allow cursoradmin under \"Allow in the Background\", then click Start.")
                    }
                }
                if model.canReregister {
                    HStack {
                        Spacer()
                        Button("Re-register") {
                            model.reregisterService()
                        }
                        .disabled(model.busy)
                        .modifier(GlassButtonStyleModifier())
                    }
                }
            }

            Section("Log") {
                LogView(text: model.logText)
                    .frame(height: 240)
                    .frame(maxWidth: .infinity)
                HStack {
                    Spacer()
                    Button("Copy") { model.copyLog() }
                    Button("Clear…") { model.confirmClearLog = true }
                    Button("Reveal in Finder") { model.revealLog() }
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.startLogWatch() }
        .onDisappear { model.stopLogWatch() }
    }
}

/// Read-only, selectable, monospaced log text that follows the bottom unless
/// the user scrolled up.
struct LogView: NSViewRepresentable {
    var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        // Inset well: the standard text background, which adapts to light and dark mode.
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 6
        scroll.layer?.masksToBounds = true
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = true
            textView.backgroundColor = .textBackgroundColor
            textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
            textView.textColor = .secondaryLabelColor
            textView.textContainerInset = NSSize(width: 4, height: 4)
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.boundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        context.coordinator.scrollView = scroll
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text {
            let follow = context.coordinator.followsBottom
            textView.string = text
            if follow {
                textView.scrollToEndOfDocument(nil)
            }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        weak var scrollView: NSScrollView?
        var followsBottom = true

        @objc func boundsChanged(_ notification: Notification) {
            guard let scroll = scrollView, let document = scroll.documentView else { return }
            let visible = scroll.contentView.bounds
            // Within 8 pt of the bottom counts as following.
            followsBottom = visible.maxY >= document.frame.maxY - 8
        }
    }
}

enum AppInfo {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// The SDK the running binary is stamped with, and its minimum macOS,
    /// read from the LC_BUILD_VERSION load command: "macOS 27.3 (min 13.0)".
    static var sdkStamp: String {
        guard let versions = MachOBuildVersion.read(Bundle.main.executableURL) else {
            return "unknown"
        }
        return "macOS \(versions.sdk) (min \(versions.minos))"
    }
}

enum PaneColors {
    static func nsColor(_ color: RGBAColor) -> NSColor {
        NSColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: CGFloat(color.alpha))
    }

    /// "#RRGGBBAA" in sRGB.
    static func hexString(for color: NSColor) -> String? {
        let rgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB)
        guard let rgb else { return nil }
        func byte(_ value: CGFloat) -> String {
            String(format: "%02x", Int((min(1, max(0, value)) * 255).rounded()))
        }
        return "#\(byte(rgb.redComponent))\(byte(rgb.greenComponent))\(byte(rgb.blueComponent))\(byte(rgb.alphaComponent))"
    }
}

/// NSSlider with tick marks (Normal … Large).
/// Shape popup: Triangle, Dot, Custom SVG… (opens the file importer).

/// Small preview of the image assigned to a cursor type.
struct CursorAssignmentPreview: View {
    @ObservedObject var model: PaneModel
    let type: CursorType

    var body: some View {
        let assignment = model.settings.assignment(for: type)
        let appearance = AppearanceResolver.resolve(settings: model.settings)
        if let rendered = CursorRegistrar.render(assignment: assignment, type: type, appearance: appearance),
           let image = rendered.images.first {
            Image(nsImage: NSImage(cgImage: image, size: NSSize(width: rendered.size.width, height: rendered.size.height)))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
        } else {
            Text("System")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

/// Popup for one cursor type: System default, Triangle, (Dot / I-beam), Custom SVG.
struct CursorAssignmentPopup: NSViewRepresentable {
    @ObservedObject var model: PaneModel
    let type: CursorType

    func makeNSView(context: Context) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItem(withTitle: "System default")
        popup.addItem(withTitle: "Triangle")
        if type.id == "arrow" { popup.addItem(withTitle: "Dot") }
        popup.addItem(withTitle: "Classic arrow")
        if type.id == "ibeam" { popup.addItem(withTitle: "I-beam") }
        popup.menu?.addItem(.separator())
        popup.addItem(withTitle: "Custom SVG…")
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.changed(_:))
        return popup
    }

    func updateNSView(_ popup: NSPopUpButton, context: Context) {
        context.coordinator.model = model
        context.coordinator.type = type
        let assignment = model.settings.assignment(for: type)
        popup.toolTip = nil
        switch assignment {
        case "system": popup.selectItem(withTitle: "System default")
        case "triangle": popup.selectItem(withTitle: "Triangle")
        case "dot": popup.selectItem(withTitle: "Dot")
        case "classic": popup.selectItem(withTitle: "Classic arrow")
        case "beam": popup.selectItem(withTitle: "I-beam")
        default:
            popup.selectItem(withTitle: "Custom SVG…")
            popup.toolTip = assignment
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model, type: type) }

    final class Coordinator: NSObject {
        var model: PaneModel
        var type: CursorType
        init(model: PaneModel, type: CursorType) {
            self.model = model
            self.type = type
        }

        @objc func changed(_ sender: NSPopUpButton) {
            let title = sender.titleOfSelectedItem ?? "System default"
            let type = self.type
            if title == "Custom SVG…" {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "svg") ?? .xml]
                panel.allowsMultipleSelection = false
                panel.canChooseDirectories = false
                if panel.runModal() == .OK, let url = panel.url {
                    model.update { $0.setAssignment(url.path, for: type) }
                } else {
                    model.settings = SettingsStore.load()
                }
                return
            }
            let value: String
            switch title {
            case "Triangle": value = "triangle"
            case "Dot": value = "dot"
            case "Classic arrow": value = "classic"
            case "I-beam": value = "beam"
            default: value = "system"
            }
            model.update { $0.setAssignment(value, for: type) }
        }
    }
}

struct ShapePopup: NSViewRepresentable {
    @ObservedObject var model: PaneModel

    func makeNSView(context: Context) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: ["Triangle", "Dot", "Classic arrow"])
        popup.menu?.addItem(.separator())
        popup.addItem(withTitle: "Custom SVG…")
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.changed(_:))
        return popup
    }

    func updateNSView(_ popup: NSPopUpButton, context: Context) {
        context.coordinator.model = model
        switch model.settings.shape.lowercased() {
        case "", "triangle", "lapsus", "default", "artwork":
            popup.selectItem(withTitle: "Triangle")
        case "dot":
            popup.selectItem(withTitle: "Dot")
        case "classic":
            popup.selectItem(withTitle: "Classic arrow")
        default:
            popup.selectItem(withTitle: "Custom SVG…")
            popup.toolTip = model.settings.shape
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject {
        var model: PaneModel
        init(model: PaneModel) { self.model = model }

        @objc func changed(_ sender: NSPopUpButton) {
            let title = sender.titleOfSelectedItem ?? "Triangle"
            if title == "Custom SVG…" {
                model.importingSVG = true
                return
            }
            let value = title == "Classic arrow" ? "classic" : title.lowercased()
            model.update { $0.shape = value }
        }
    }
}

struct TickSlider: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Double>
    var ticks: Int
    var onChange: (Double) -> Void

    /// Maps the value into 0...1 so the thumb position always matches the
    /// field: the lower bound is at the far left, the upper bound at the far right.
    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: fraction, minValue: 0, maxValue: 1,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.numberOfTickMarks = ticks
        slider.allowsTickMarkValuesOnly = false
        slider.tickMarkPosition = .below
        slider.isContinuous = true
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.range = range
        slider.minValue = 0
        slider.maxValue = 1
        if abs(slider.doubleValue - fraction) > 0.0005 {
            slider.doubleValue = fraction
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange, range: range) }

    final class Coordinator: NSObject {
        var onChange: (Double) -> Void
        var range: ClosedRange<Double>
        init(onChange: @escaping (Double) -> Void, range: ClosedRange<Double>) {
            self.onChange = onChange
            self.range = range
        }
        @objc func changed(_ sender: NSSlider) {
            let f = min(1, max(0, sender.doubleValue))
            onChange(range.lowerBound + f * (range.upperBound - range.lowerBound))
        }
    }
}

/// Capsule color well with alpha, opening the standard color panel.
struct ColorWell: NSViewRepresentable {
    @Binding var color: NSColor
    var enabled: Bool

    func makeNSView(context: Context) -> NSColorWell {
        let well = ActivatingColorWell(style: .minimal)
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        well.wantsLayer = true
        well.layer?.cornerRadius = 12
        well.layer?.masksToBounds = true
        if #available(macOS 14.0, *) {
            well.supportsAlpha = true
        }
        NSColorPanel.shared.showsAlpha = true
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.owner = self
        well.isEnabled = enabled
        if !well.color.isEqual(color) {
            well.color = color
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    final class Coordinator: NSObject {
        var owner: ColorWell
        init(owner: ColorWell) { self.owner = owner }
        @objc func changed(_ sender: NSColorWell) {
            NSColorPanel.shared.showsAlpha = true
            owner.color = sender.color
        }
    }
}

/// Right-aligned numeric field with monospaced digits. Return or tabbing out
/// commits; invalid input goes back to the previous value; up/down arrows
/// nudge (Shift: bigger steps). A nil value shows the placeholder.
struct NumericEntry: NSViewRepresentable {
    var value: Double?
    var suffix: String
    var decimals: Int
    var placeholder: String?
    var onCommit: (Double?) -> Void
    /// direction (+1/-1), big step (Shift)
    var onNudge: (Int, Bool) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: "")
        field.alignment = .right
        field.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.isEditable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.owner = self
        if let editor = field.currentEditor(), field.window?.firstResponder === editor { return }
        context.coordinator.show(value, in: field)
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: NumericEntry
        init(owner: NumericEntry) { self.owner = owner }

        func show(_ value: Double?, in field: NSTextField) {
            if let value {
                field.stringValue = String(format: "%.\(owner.decimals)f", value) + owner.suffix
            } else {
                field.stringValue = ""
            }
        }

        private func parse(_ text: String) -> Double?? {
            var value = text.trimmingCharacters(in: .whitespaces).lowercased()
            if value.isEmpty { return .some(nil) }
            for suffix in ["×", "x", "pt", "%"] where value.hasSuffix(suffix) {
                value = String(value.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            value = value.replacingOccurrences(of: ",", with: ".")
            guard let number = Double(value), number.isFinite else { return nil }
            return .some(number)
        }

        private func commit(_ field: NSTextField) {
            if let parsed = parse(field.stringValue) {
                if parsed == nil && owner.placeholder == nil {
                    show(owner.value, in: field)
                    return
                }
                owner.onCommit(parsed)
            }
            // Show the stored value again (also reverts invalid input).
            DispatchQueue.main.async {
                self.show(self.owner.value, in: field)
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            commit(field)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let field = control as? NSTextField else { return false }
            let big = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            if commandSelector == #selector(NSResponder.moveUp(_:)) || commandSelector == #selector(NSResponder.moveDown(_:)) {
                let direction = commandSelector == #selector(NSResponder.moveUp(_:)) ? 1 : -1
                if let parsed = parse(field.stringValue), let typed = parsed {
                    owner.onCommit(typed)
                }
                owner.onNudge(direction, big)
                DispatchQueue.main.async {
                    self.show(self.owner.value, in: field)
                    field.window?.makeFirstResponder(field)
                }
                return true
            }
            return false
        }
    }
}

/// Color well that makes cursoradmin the active app and brings the color panel
/// to the front when it is clicked, so the panel's title and controls are live.
final class ActivatingColorWell: NSColorWell {
    override func mouseDown(with event: NSEvent) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        super.mouseDown(with: event)
        let panel = NSColorPanel.shared
        panel.worksWhenModal = true
        panel.becomesKeyOnlyIfNeeded = false
        if panel.isVisible {
            panel.orderFrontRegardless()
            panel.makeKey()
        }
    }

    override func activate(_ exclusive: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        super.activate(exclusive)
        let panel = NSColorPanel.shared
        panel.orderFrontRegardless()
        panel.makeKey()
    }
}

/// One shadow slider row: slider, numeric field and stepper, styled like Pointer size.
struct ShadowSliderRow: View {
    @ObservedObject var model: PaneModel
    let title: String
    let keyPath: WritableKeyPath<AppSettings, Double>
    let range: ClosedRange<Double>
    let step: Double
    /// Display multiplier (100 for a percentage).
    let scale: Double
    let suffix: String
    let decimals: Int

    private func rounded(_ value: Double) -> Double {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        return (clamped * 100).rounded() / 100
    }

    var body: some View {
        let current = model.settings[keyPath: keyPath]
        LabeledContent(title) {
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { current },
                        set: { value in
                            let v = rounded(value)
                            model.update { $0[keyPath: keyPath] = v }
                        }
                    ),
                    in: range
                )
                .frame(width: 220)
                NumericEntry(
                    value: current * scale,
                    suffix: suffix,
                    decimals: decimals,
                    placeholder: nil,
                    onCommit: { typed in
                        guard let typed else { return }
                        let v = rounded(typed / scale)
                        model.update { $0[keyPath: keyPath] = v }
                    },
                    onNudge: { direction, big in
                        let v = rounded(current + Double(direction) * step * (big ? 5 : 1))
                        model.update { $0[keyPath: keyPath] = v }
                    }
                )
                .frame(width: 62, height: 22)
                Stepper("", value: Binding(
                    get: { current },
                    set: { value in
                        let v = rounded(value)
                        model.update { $0[keyPath: keyPath] = v }
                    }
                ), in: range, step: step)
                .labelsHidden()
            }
        }
        .disabled(!model.settings.shadow)
    }
}

/// Presets pane: list of saved presets, then Save…, Apply, Rename and Delete.
/// State lives on PaneModel (@Published); no SwiftUI macros (Command Line Tools).
struct PresetsSection: View {
    @ObservedObject var model: PaneModel

    var body: some View {
        if model.presetNames.isEmpty {
            Text("No presets")
                .foregroundColor(.secondary)
        }
        ForEach(model.presetNames, id: \.self) { name in
            Button {
                model.presetSelection = name
            } label: {
                HStack {
                    Text(name)
                    if model.activePreset == name {
                        Text("Active")
                            .font(.callout)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if model.presetSelection == name {
                        Image(systemName: "checkmark")
                            .foregroundColor(.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        HStack {
            if let message = model.presetMessage {
                Text(message)
                    .font(.callout)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                model.presetNewName = ""
                model.presetSaving = true
            } label: {
                Label("Save…", systemImage: "plus")
            }
            Button {
                model.applySelectedPreset()
            } label: {
                Label("Apply", systemImage: "checkmark")
            }
            .disabled(model.presetSelection.isEmpty)
            Button("Rename…") {
                model.beginRenamePreset()
            }
            .disabled(model.presetSelection.isEmpty)
            Button {
                model.deleteSelectedPreset()
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(model.presetSelection.isEmpty)
        }
        .onAppear { model.reloadPresets() }
        .modifier(PresetSaveAlert(model: model))
        .alert("Rename preset", isPresented: $model.presetRenaming) {
            TextField("Name", text: $model.presetRenameText)
            Button("Rename") {
                model.renameSelectedPreset()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Save As… name prompt, shared by the Presets pane and the Pointer pane.
struct PresetSaveAlert: ViewModifier {
    @ObservedObject var model: PaneModel

    func body(content: Content) -> some View {
        content.alert("Save preset", isPresented: $model.presetSaving) {
            TextField("Name", text: $model.presetNewName)
            Button("Save") {
                model.savePresetFromPrompt()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Pointer pane: the active preset, a status dot, and Save / Revert.
struct ActivePresetRow: View {
    @ObservedObject var model: PaneModel

    var body: some View {
        LabeledContent("Active preset") {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.activePresetModified ? Color(nsColor: .systemOrange) : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(model.activePreset ?? "None")
                if model.activePresetModified {
                    Text("Modified")
                        .foregroundColor(Color(nsColor: .systemOrange))
                }
                Button("Save") {
                    model.saveActivePreset()
                }
                .disabled(model.activePreset != nil && !model.activePresetModified)
                Button("Revert") {
                    model.revertActivePreset()
                }
                .disabled(!model.activePresetModified)
            }
        }
        .onAppear { model.reloadPresets() }
    }
}
