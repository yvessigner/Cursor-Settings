import AppKit
import Foundation
import NotifyShim

final class CursorDaemon: NSObject, NSApplicationDelegate {
    private var systemDefaults: UserDefaults?
    private var pollTimer: Timer?
    private var reapplyWork: DispatchWorkItem?
    private var prefsSource: DispatchSourceFileSystemObject?
    private var notifyTokens: [Int32] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var lastSystemSize: Double?
    private var signalSources: [DispatchSourceSignal] = []
    private var refreshWork: DispatchWorkItem?
    /// The System Settings pointer values (fill, outline, size, customized flag)
    /// as last seen. The scale nudge used to redraw the cursor may itself make
    /// the system announce a pointer settings change; a notification that comes
    /// with no change in these values is ignored so it cannot start a loop.
    private var lastSystemValues: SystemValues?
    private let observedKeys = [
        SystemPointerSettings.fillKey,
        SystemPointerSettings.outlineKey,
        SystemPointerSettings.sizeKey,
        CustomizedFlag.key
    ]


    private struct SystemValues: Equatable {
        var fill: RGBAColor
        var outline: RGBAColor
        var size: Double
        var customized: Bool?
    }

    private static func readSystemValues() -> SystemValues {
        let system = SystemPointerSettings.read()
        return SystemValues(
            fill: system.fill,
            outline: system.outline,
            size: system.size,
            customized: CustomizedFlag.readFlag()
        )
    }

    /// True when a system pointer notification arrived but none of the pointer
    /// values changed since they were last seen.
    private func systemValuesUnchanged() -> Bool {
        let now = CursorDaemon.readSystemValues()
        defer { lastSystemValues = now }
        guard let last = lastSystemValues else { return false }
        return last == now
    }

    func run() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.delegate = self
        installSignalHandlers()
        let executable = AppBundle.executableURL.path
        if AppBundle.isInsideAppBundle {
            log("daemon started from \(executable)")
        } else {
            log("daemon started from \(executable), which is not inside cursoradmin.app; run cursoradmin start from the installed app")
        }
        // A previous daemon may have died without restoring the flag. If the
        // experiment no longer applies, put the original value back now.
        CustomizedFlag.restoreIfLeftBehind(reason: "daemon start")
        startObservers()
        reapply(reason: "launch")
        NSApplication.shared.run()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        FinderInstall.presentStatusFromRunningDaemon()
        return false
    }

    private func startObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(handleWake), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(handleSession), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(handleSession), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(handleScreens), name: NSApplication.didChangeScreenParametersNotification, object: nil)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreens),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        let distributed = DistributedNotificationCenter.default()
        for name in [
            SystemPointerSettings.distributedNotification,
            SystemPointerSettings.pointerControlNotification,
            "local.cursoradmin.settingsDidChange"
        ] {
            let token = distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                if name == "local.cursoradmin.settingsDidChange" {
                    self?.settingsDidChange()
                } else {
                    self?.systemPointerDidChange(reason: "distributed:\(name)")
                }
            }
            distributedTokens.append(token)
        }

        for name in [
            SystemPointerSettings.distributedNotification,
            SystemPointerSettings.pointerControlNotification
        ] {
            var token: Int32 = 0
            let status = name.withCString { pointer in
                cursoradmin_notify_register(pointer, &token, DispatchQueue.main) { [weak self] _ in
                    self?.systemPointerDidChange(reason: "darwin:\(name)")
                }
            }
            if status == 0 {
                notifyTokens.append(token)
            }
        }

        if let defaults = UserDefaults(suiteName: SystemPointerSettings.domain) {
            systemDefaults = defaults
            for key in observedKeys {
                defaults.addObserver(self, forKeyPath: key, options: [.new], context: nil)
            }
        }

        watchPreferencesFile()

        lastSystemSize = SystemPointerSettings.read().size
        lastSystemValues = CursorDaemon.readSystemValues()
        updatePollTimer()
    }

    // The periodic drift check only matters while system colors are followed;
    // custom system colors are what make macOS drop the triangle.
    private func updatePollTimer() {
        if SettingsStore.load().followSystemColors {
            guard pollTimer == nil else { return }
            pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                self?.reapplyIfDrifted()
            }
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    private func settingsDidChange() {
        lastSystemSize = SystemPointerSettings.read().size
        lastSystemValues = CursorDaemon.readSystemValues()
        updatePollTimer()
        scheduleReapply(reason: "distributed:local.cursoradmin.settingsDidChange", delay: 0.35)
    }

    // System pointer notifications do not say which key changed. While system
    // colors are not followed, only react when the pointer size changed.
    private func systemPointerDidChange(reason: String) {
        if systemValuesUnchanged() { return }
        if !SettingsStore.load().followSystemColors {
            let size = SystemPointerSettings.read().size
            if size == lastSystemSize { return }
            lastSystemSize = size
        } else {
            lastSystemSize = SystemPointerSettings.read().size
        }
        scheduleReapply(reason: reason, delay: 0.35)
    }

    override func observeValue(
        forKeyPath keyPath: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        if systemValuesUnchanged() { return }
        if keyPath == SystemPointerSettings.sizeKey {
            lastSystemSize = SystemPointerSettings.read().size
        } else if !SettingsStore.load().followSystemColors {
            return
        }
        scheduleReapply(reason: "kvo:\(keyPath ?? "?")", delay: 0.35)
    }

    @objc private func handleWake() {
        scheduleReapply(reason: "wake", delay: 0.5)
    }

    @objc private func handleSession() {
        scheduleReapply(reason: "session", delay: 0.5)
    }

    @objc private func handleScreens() {
        scheduleReapply(reason: "screens", delay: 0.35)
    }

    private func scheduleReapply(reason: String, delay: TimeInterval) {
        reapplyWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reapply(reason: reason)
        }
        reapplyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func reapply(reason: String) {
        CustomizedFlag.prepareForApply(reason: reason)
        let flagSummary = CustomizedFlag.logSummary()
        do {
            let checks = try CursorRegistrar.applyCurrentAppearance()
            let failed = checks.filter { !$0.verified }
            if failed.isEmpty {
                log("reapplied (\(reason)); read-back ok; \(flagSummary)")
                refreshOnScreen(reason: reason)
            } else {
                log("reapplied (\(reason)); read-back failed for \(failed.map(\.name).joined(separator: ", ")); \(flagSummary)")
                // Accessibility may rebuild its own cursors just after a color change.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.retryApply(reason: reason)
                }
            }
        } catch {
            log("apply failed (\(reason)): \(error); \(flagSummary)")
        }
    }

    private func retryApply(reason: String) {
        CustomizedFlag.prepareForApply(reason: "retry " + reason)
        do {
            let checks = try CursorRegistrar.applyCurrentAppearance()
            let failed = checks.filter { !$0.verified }
            if failed.isEmpty {
                log("retry ok (\(reason))")
                refreshOnScreen(reason: "retry " + reason)
            } else {
                log("retry still failing (\(reason)): \(failed.map(\.name).joined(separator: ", "))")
            }
        } catch {
            log("retry failed (\(reason)): \(error)")
        }
    }

    /// Redraws the cursor on screen shortly after a successful reapply, once
    /// the window server has taken the new images.
    private func refreshOnScreen(reason: String) {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let summary = CursorRefresh.refreshAfterApply(reason: reason)
            self.log("\(summary) (\(reason))")
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func reapplyIfDrifted() {
        // System Settings may have set cursorIsCustomized back to 1 without a
        // notification reaching us; the registered images still read back fine then.
        if CustomizedFlag.isEnabled() && CustomizedFlag.readFlag() == true {
            reapply(reason: "poll: cursorIsCustomized")
            return
        }
        let checks = CursorRegistrar.verifyExpected()
        let failed = checks.filter { !$0.verified }
        if !failed.isEmpty {
            let why = failed.map { check in
                let reason = check.detail.split(separator: ";").first.map(String.init) ?? "mismatch"
                return "\(check.name) \(reason.replacingOccurrences(of: "mismatch: ", with: ""))"
            }.joined(separator: ", ")
            reapply(reason: "poll: \(why)")
        }
    }

    private func watchPreferencesFile() {
        let path = SystemPointerSettings.preferencesFileURL().path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.systemPointerDidChange(reason: "prefs-file")
            // cfprefsd often replaces the file; reopen the watcher.
            self?.reopenPreferencesWatcher()
        }
        source.setCancelHandler {
            close(fd)
        }
        prefsSource = source
        source.resume()
    }

    private func reopenPreferencesWatcher() {
        prefsSource?.cancel()
        prefsSource = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.watchPreferencesFile()
        }
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.shutdown()
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func shutdown() {
        log("stopping; restoring system cursors")
        if CustomizedFlag.restoreOriginal(reason: "daemon exit") {
            log(CustomizedFlag.logSummary())
        }
        CursorRegistrar.restore()
        NSApplication.shared.terminate(nil)
        exit(0)
    }

    private func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
        // The bundle's LaunchAgent has no StandardErrorPath, so also append to the
        // log file, unless launchd already redirected stderr into that file.
        var info = stat()
        if fstat(STDERR_FILENO, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG {
            return
        }
        let url = LaunchAgent.logURL
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
