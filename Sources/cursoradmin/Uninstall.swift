import Darwin
import AppKit
import Foundation
import ServiceManagement

/// Clean uninstall, shared by "cursoradmin uninstall", "Uninstall…" in the app
/// window, and "make uninstall". Each step reports ok, skipped or failed, and
/// a failed step does not stop the next ones. The app is moved to the Trash,
/// never deleted with rm.
enum Uninstaller {
    enum Outcome: String {
        case ok
        case skipped
        case failed
    }

    struct Step {
        var name: String
        var outcome: Outcome
        var detail: String

        var line: String {
            let label = outcome.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0)
            return "[\(label)] \(name)" + (detail.isEmpty ? "" : ": \(detail)")
        }
    }

    struct Options {
        /// Skip the confirmation prompt.
        var assumeYes = false
        /// Leave cursoradmin.app where it is.
        var keepApp = false
    }

    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    /// Set on the detached copy started by the app window.
    static var launchedFromWindow: Bool {
        ProcessInfo.processInfo.environment["CURSORADMIN_UNINSTALL_GUI"] == "1"
    }

    // MARK: - Command line

    /// "cursoradmin uninstall [--yes] [--keep-app]". Returns the exit code.
    static func runCLI(arguments: [String]) -> Int32 {
        var options = Options()
        for argument in arguments {
            switch argument {
            case "--yes", "-y":
                options.assumeYes = true
            case "--keep-app":
                options.keepApp = true
            default:
                fputs("cursoradmin: unknown option \(argument) for uninstall (use --yes and/or --keep-app)\n", stderr)
                return 1
            }
        }

        if launchedFromWindow {
            return runFromWindowHelper(options: options)
        }

        // Run from the background service itself (unusual): hand over to a
        // detached copy, because launchd ends the daemon at bootout.
        if currentProcessIsDaemon() {
            if launchDetached(options: options, graphical: false, ask: false) {
                print("cursoradmin: uninstall continues in the background")
                return 0
            }
        }

        if !options.assumeYes {
            guard isatty(STDIN_FILENO) == 1 else {
                fputs("cursoradmin: uninstall needs confirmation; run it in a terminal or add --yes\n", stderr)
                return 1
            }
            print(confirmationText(options: options))
            print("Uninstall cursoradmin? [y/N] ", terminator: "")
            let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            guard answer == "y" || answer == "yes" else {
                print("cursoradmin: uninstall cancelled")
                return 0
            }
        }

        let steps = perform(options: options)
        print("cursoradmin uninstall:")
        for step in steps {
            print("  " + step.line)
        }
        let failed = steps.contains { $0.outcome == .failed }
        print(failed ? "cursoradmin: uninstalled, with failures (see above)" : "cursoradmin: uninstalled")
        return failed ? 1 : 0
    }

    private static func runFromWindowHelper(options: Options) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)
        let steps = perform(options: options)
        showSummary(steps, on: nil)
        return steps.contains { $0.outcome == .failed } ? 1 : 0
    }

    // MARK: - Window

    static func confirmationText(options: Options) -> String {
        var lines = [
            "This will:",
            "  • restore the system cursors, and the original cursorIsCustomized value if cursoradmin changed it",
            "  • stop and unregister the cursoradmin background service",
            "  • remove ~/.local/bin/cursoradmin, the cursoradmin settings and ~/Library/Logs/cursoradmin.log"
        ]
        if options.keepApp {
            lines.append("  • leave cursoradmin.app where it is")
        } else if let app = appToRemove() {
            lines.append("  • move \(app.path) to the Trash")
        } else {
            lines.append("  • move cursoradmin.app to the Trash (none found)")
        }
        return lines.joined(separator: "\n")
    }

    /// Confirmation alert, as a sheet on `window` when it is visible.
    /// Calls back with true when the user chose Uninstall.
    static func confirm(options: Options, on window: NSWindow?, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Uninstall cursoradmin?"
        alert.informativeText = confirmationText(options: options)
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                completion(response == .alertFirstButtonReturn)
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            completion(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    static func showSummary(_ steps: [Step], on window: NSWindow?, completion: (() -> Void)? = nil) {
        let failed = steps.contains { $0.outcome == .failed }
        let alert = NSAlert()
        alert.messageText = failed ? "cursoradmin uninstalled, with failures" : "cursoradmin uninstalled"
        alert.informativeText = steps.map(\.line).joined(separator: "\n")
        alert.alertStyle = failed ? .warning : .informational
        alert.addButton(withTitle: "OK")
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { _ in completion?() }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            completion?()
        }
    }

    /// Uninstall confirmed in the app window. When this process is the
    /// background service, launchd ends it as soon as the job is booted out,
    /// so the work goes to a detached copy that survives and shows the summary.
    /// Otherwise the steps run here and the summary is a sheet on `window`.
    /// `finished` is called when this process should quit (not called when a
    /// detached copy took over and shows the summary itself).
    static func runFromWindow(options: Options, window: NSWindow?, finished: @escaping () -> Void) {
        if currentProcessIsDaemon(), launchDetached(options: options, graphical: true, ask: false) {
            finished()
            return
        }
        let steps = perform(options: options)
        showSummary(steps, on: window) {
            finished()
        }
    }

    /// Same as runFromWindow, but the uninstall steps run off the main thread.
    static func performInBackground(options: Options, window: NSWindow?, finished: @escaping () -> Void) {
        if currentProcessIsDaemon(), launchDetached(options: options, graphical: true, ask: false) {
            finished()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let steps = perform(options: options)
            DispatchQueue.main.async {
                showSummary(steps, on: window) {
                    finished()
                }
            }
        }
    }

    /// Starts "cursoradmin uninstall --yes" in a new session, so launchd ending
    /// the daemon (and its process group) does not end it too.
    private static func launchDetached(options: Options, graphical: Bool, ask: Bool) -> Bool {
        let binary = AppBundle.executableURL.path
        var arguments = [binary, "uninstall", "--yes"]
        if options.keepApp { arguments.append("--keep-app") }
        _ = ask

        var environment = ProcessInfo.processInfo.environment
        if graphical {
            environment["CURSORADMIN_UNINSTALL_GUI"] = "1"
        }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return false }
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else { return false }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        var cArguments: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        cArguments.append(nil)
        var cEnvironment: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
        cEnvironment.append(nil)
        defer {
            for pointer in cArguments { free(pointer) }
            for pointer in cEnvironment { free(pointer) }
        }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, binary, &fileActions, &attributes, &cArguments, &cEnvironment)
        return status == 0
    }

    static func currentProcessIsDaemon() -> Bool {
        CommandLine.arguments.dropFirst().contains("launchd")
    }

    // MARK: - Steps

    static func perform(options: Options) -> [Step] {
        var steps: [Step] = []
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let app = appToRemove()
        let daemonPID = LaunchAgent.pid().map { pid_t($0) }

        // 1. Stock cursors and the original cursorIsCustomized value.
        steps.append(attempt("restore system cursors") {
            let hadOriginal = CustomizedFlag.savedOriginal
            CustomizedFlag.restoreOriginal(reason: "cursoradmin uninstall")
            CursorRegistrar.restore()
            if let hadOriginal, CustomizedFlag.savedOriginal != nil {
                let fda = CustomizedFlag.fullDiskAccessDescription()
                let value = hadOriginal ? "1" : "0"
                var detail = "system cursors restored, but cursorIsCustomized could not be put back to \(value)"
                if fda == "no" {
                    detail += " (no Full Disk Access: give cursoradmin.app Full Disk Access before uninstalling, or set it in System Settings > Accessibility > Display > Pointer)"
                }
                return (.failed, detail)
            }
            if hadOriginal != nil {
                return (.ok, "system cursors restored, cursorIsCustomized put back to its original value")
            }
            return (.ok, "system cursors restored (cursorIsCustomized was not changed by cursoradmin)")
        })

        // 2. Unregister the agent, boot out the job, remove a legacy plist.
        steps.append(attempt("unregister background service") {
            var notes: [String] = []
            var failed = false
            if AppBundle.mainBundleIsApp {
                let service = SMAppService.agent(plistName: LaunchAgent.plistName)
                let before = service.status
                if before == .notRegistered || before == .notFound {
                    notes.append("SMAppService was not registered")
                } else {
                    do {
                        try service.unregister()
                        notes.append("SMAppService unregistered")
                    } catch {
                        if service.status == .notRegistered || service.status == .notFound {
                            notes.append("SMAppService unregistered")
                        } else {
                            failed = true
                            notes.append("SMAppService unregister failed: \(error.localizedDescription)")
                        }
                    }
                }
            } else {
                notes.append("not running from an app bundle, SMAppService skipped")
            }

            let bootout = LaunchAgent.runProcess("/bin/launchctl", ["bootout", "gui/\(getuid())/\(LaunchAgent.label)"], timeout: 5)
            let text = bootout.output.lowercased()
            if bootout.status == 0 {
                notes.append("launchd job booted out")
            } else if bootout.status == 3 || bootout.status == 113 || text.contains("no such process") || text.contains("could not find") {
                notes.append("launchd job was not loaded")
            } else {
                failed = true
                notes.append("launchctl bootout failed (\(bootout.status)): \(bootout.output.trimmingCharacters(in: .whitespacesAndNewlines))")
            }

            // Wait for the daemon to exit so it cannot write anything back.
            if let daemonPID, daemonPID != getpid() {
                for _ in 0..<30 where kill(daemonPID, 0) == 0 {
                    usleep(100_000)
                }
            }

            let legacy = home.appendingPathComponent("Library/LaunchAgents/\(LaunchAgent.label).plist")
            if fm.fileExists(atPath: legacy.path) {
                do {
                    try fm.removeItem(at: legacy)
                    notes.append("removed \(legacy.path)")
                } catch {
                    failed = true
                    notes.append("could not remove \(legacy.path): \(error.localizedDescription)")
                }
            }
            return (failed ? .failed : .ok, notes.joined(separator: "; "))
        })

        // 3. ~/.local/bin/cursoradmin, only if it is a symlink into a cursoradmin app.
        steps.append(attempt("remove CLI symlink") {
            var notes: [String] = []
            var failed = false
            var removedAny = false
            for link in cliLinks(home: home) {
                guard let destination = try? fm.destinationOfSymbolicLink(atPath: link.path) else {
                    if fm.fileExists(atPath: link.path) {
                        notes.append("\(link.path) is not a symlink, left in place")
                    }
                    continue
                }
                let resolved = resolve(destination, relativeTo: link.deletingLastPathComponent())
                guard isInsideCursoradminApp(resolved) else {
                    notes.append("\(link.path) points to \(resolved), not into a cursoradmin app, left in place")
                    continue
                }
                do {
                    try fm.removeItem(at: link)
                    removedAny = true
                    notes.append("removed \(link.path)")
                } catch {
                    failed = true
                    notes.append("could not remove \(link.path): \(error.localizedDescription)")
                }
            }
            if notes.isEmpty { return (.skipped, "no ~/.local/bin/cursoradmin symlink") }
            if failed { return (.failed, notes.joined(separator: "; ")) }
            return (removedAny ? .ok : .skipped, notes.joined(separator: "; "))
        })

        // 4. Settings, saved state and log.
        steps.append(attempt("remove settings and log") {
            var notes: [String] = []
            var failed = false
            for domain in [SettingsStore.suiteName, AppBundle.bundleIdentifier] {
                let url = home.appendingPathComponent("Library/Preferences/\(domain).plist")
                let defaults = UserDefaults(suiteName: domain)
                let hadKeys = !(defaults?.persistentDomain(forName: domain) ?? [:]).isEmpty
                let hadFile = fm.fileExists(atPath: url.path)
                guard hadKeys || hadFile else { continue }
                defaults?.removePersistentDomain(forName: domain)
                defaults?.synchronize()
                if fm.fileExists(atPath: url.path) {
                    // cfprefsd may rewrite the file; delete it and ask cfprefsd to drop it.
                    try? fm.removeItem(at: url)
                    _ = LaunchAgent.runProcess("/usr/bin/defaults", ["delete", domain], timeout: 5)
                    try? fm.removeItem(at: url)
                }
                if fm.fileExists(atPath: url.path) {
                    failed = true
                    notes.append("could not delete \(url.path)")
                } else {
                    notes.append("deleted \(domain)")
                }
            }
            let support = home.appendingPathComponent("Library/Application Support/cursoradmin", isDirectory: true)
            if fm.fileExists(atPath: support.path) {
                do {
                    try fm.removeItem(at: support)
                    notes.append("deleted \(support.path)")
                } catch {
                    failed = true
                    notes.append("could not delete \(support.path): \(error.localizedDescription)")
                }
            }
            let log = home.appendingPathComponent("Library/Logs/cursoradmin.log")
            if fm.fileExists(atPath: log.path) {
                do {
                    try fm.removeItem(at: log)
                    notes.append("deleted \(log.path)")
                } catch {
                    failed = true
                    notes.append("could not delete \(log.path): \(error.localizedDescription)")
                }
            }
            if notes.isEmpty { return (.skipped, "nothing to remove") }
            return (failed ? .failed : .ok, notes.joined(separator: "; "))
        })

        // 5. Unregister from LaunchServices and move the app to the Trash.
        steps.append(attempt("move app to Trash") {
            guard !options.keepApp else {
                return (.skipped, "--keep-app: \(app?.path ?? "cursoradmin.app") left in place")
            }
            guard let app else {
                return (.skipped, "no cursoradmin.app found in /Applications or ~/Applications")
            }
            var notes: [String] = []
            if fm.isExecutableFile(atPath: lsregister) {
                let result = LaunchAgent.runProcess(lsregister, ["-u", app.path], timeout: 15)
                notes.append(result.status == 0 ? "unregistered from LaunchServices" : "lsregister -u returned \(result.status)")
            }
            do {
                var trashed: NSURL?
                try fm.trashItem(at: app, resultingItemURL: &trashed)
                notes.append("moved \(app.path) to the Trash" + ((trashed as URL?).map { " (\($0.path))" } ?? ""))
                return (.ok, notes.joined(separator: "; "))
            } catch {
                notes.append("could not move \(app.path) to the Trash: \(error.localizedDescription)")
                return (.failed, notes.joined(separator: "; "))
            }
        })

        return steps
    }

    private static func attempt(_ name: String, _ body: () -> (Outcome, String)) -> Step {
        let (outcome, detail) = body()
        return Step(name: name, outcome: outcome, detail: detail)
    }

    // MARK: - Locations

    /// The app bundle to remove: the one this binary belongs to, else
    /// /Applications/cursoradmin.app, ~/Applications/cursoradmin.app, or the
    /// copy LaunchServices knows.
    static func appToRemove() -> URL? {
        let fm = FileManager.default
        if let app = AppBundle.currentAppBundle, isCursoradminApp(app),
           !app.resolvingSymlinksInPath().path.hasPrefix("/Volumes/") {
            return app
        }
        let home = fm.homeDirectoryForCurrentUser
        var candidates = [
            URL(fileURLWithPath: "/Applications/cursoradmin.app"),
            home.appendingPathComponent("Applications/cursoradmin.app")
        ]
        if let known = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppBundle.bundleIdentifier) {
            candidates.append(known)
        }
        return candidates.first {
            fm.fileExists(atPath: $0.path) && isCursoradminApp($0) && !$0.resolvingSymlinksInPath().path.hasPrefix("/Volumes/")
        }
    }

    private static func isCursoradminApp(_ app: URL) -> Bool {
        guard app.pathExtension == "app" else { return false }
        if let identifier = Bundle(url: app)?.bundleIdentifier {
            return identifier == AppBundle.bundleIdentifier
        }
        return app.lastPathComponent == "cursoradmin.app"
    }

    private static func cliLinks(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".local/bin/cursoradmin"),
            home.appendingPathComponent("bin/cursoradmin"),
            URL(fileURLWithPath: "/usr/local/bin/cursoradmin")
        ]
    }

    private static func resolve(_ destination: String, relativeTo directory: URL) -> String {
        let url = destination.hasPrefix("/")
            ? URL(fileURLWithPath: destination)
            : directory.appendingPathComponent(destination)
        return url.resolvingSymlinksInPath().path
    }

    /// True for paths like .../cursoradmin.app/Contents/MacOS/cursoradmin, or a
    /// path inside an app bundle whose identifier is local.cursoradmin.
    static func isInsideCursoradminApp(_ path: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return false }
        let appPath = "/" + components[0...index].joined(separator: "/")
        if components[index] == "cursoradmin.app" { return true }
        return Bundle(url: URL(fileURLWithPath: appPath))?.bundleIdentifier == AppBundle.bundleIdentifier
    }
}
