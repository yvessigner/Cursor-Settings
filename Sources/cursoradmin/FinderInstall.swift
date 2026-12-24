import AppKit
import Foundation

enum FinderInstall {
    static let pathLine = #"export PATH="$HOME/.local/bin:$PATH""#

    static var localBinDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
    }

    static var localBinLink: URL {
        localBinDirectory.appendingPathComponent("cursoradmin")
    }

    /// True when LaunchServices opened the app with no CLI command.
    static func isAppOpen(_ arguments: [String]) -> Bool {
        let extras = arguments.dropFirst().filter { argument in
            !argument.hasPrefix("-psn_") && !argument.hasPrefix("-NS")
        }
        guard extras.isEmpty else { return false }
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        if ProcessInfo.processInfo.environment["__CFBundleIdentifier"] != nil {
            return true
        }
        return getppid() == 1
    }

    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)

        guard let binary = bundledBinaryPath() else {
            present(title: "cursoradmin", message: "This copy is not inside cursoradmin.app.")
            return 1
        }

        if isOnDiskImage(Bundle.main.bundleURL) {
            present(
                title: "cursoradmin",
                message: "Drag cursoradmin.app to Applications, then open it from there."
            )
            return 1
        }

        if isInstalled(binary: binary) {
            return presentInstalledStatus()
        }
        return performInstall(binary: binary)
    }

    /// The LaunchAgent keeps this app running, so a later Finder open is delivered
    /// to the daemon as a reopen instead of a new process.
    static func presentStatusFromRunningDaemon() {
        if showingStatus { return }
        showingStatus = true
        defer { showingStatus = false }

        NSApp.setActivationPolicy(.accessory)
        NSApp.activate(ignoringOtherApps: true)
        _ = presentInstalledStatus()
        if LaunchAgent.isRunning() {
            NSApp.setActivationPolicy(.prohibited)
        }
    }

    private static var showingStatus = false

    private static func performInstall(binary: String) -> Int32 {
        do {
            try FileManager.default.createDirectory(at: localBinDirectory, withIntermediateDirectories: true)
            try replaceSymlink(at: localBinLink, destination: binary)
            let result = try LaunchAgent.start()
            let checks = result.running ? try CursorRegistrar.applyCurrentAppearance() : []
            let verified = result.running && checks.allSatisfy(\.verified)
            var lines = [
                "Created \(localBinDirectory.path)",
                "Linked \(localBinLink.path) to \(binary)",
                result.running ? "Started the background service and applied the cursor." : "Installed, but the background service is not running.",
                "Verification: \(verified ? "PASS" : "FAIL")"
            ]
            if let message = result.message, !result.running {
                lines.append(message)
            }
            if !loginPathContainsLocalBin() {
                lines.append("")
                lines.append("~/.local/bin is not on your PATH. Add this line to ~/.zshrc:")
                lines.append(pathLine)
            }
            present(title: "cursoradmin is installed", message: lines.joined(separator: "\n"))
            return verified ? 0 : 1
        } catch {
            present(title: "cursoradmin could not install", message: String(describing: error))
            return 1
        }
    }

    /// Status window with Close, Start or Stop (depending on whether the
    /// daemon process is alive), and Uninstall. After Start or Stop the status
    /// is shown again, refreshed.
    private static func presentInstalledStatus() -> Int32 {
        let daemonIsThisProcess = CommandLine.arguments.contains("launchd")
        var note: String?

        while true {
            let running = daemonIsThisProcess || LaunchAgent.isRunning()
            let checks = running ? CursorRegistrar.verifyExpected() : []
            let verification: String
            if checks.isEmpty {
                verification = "not applied"
            } else {
                verification = checks.allSatisfy(\.verified) ? "PASS" : "FAIL"
            }

            var lines = [
                "cursoradmin:state = \"\(running ? "RUNNING" : "STOPPED")\"",
                "cursoradmin:verification = \"\(verification)\"",
                "App: \(Bundle.main.bundleURL.path)",
                "CLI: \(localBinLink.path)"
            ]
            if let note {
                lines.append("")
                lines.append(note)
            }
            if !loginPathContainsLocalBin() {
                lines.append("")
                lines.append("~/.local/bin is not on your PATH. Add this line to ~/.zshrc:")
                lines.append(pathLine)
            }

            let alert = NSAlert()
            alert.messageText = "cursoradmin"
            alert.informativeText = lines.joined(separator: "\n")
            alert.alertStyle = .informational
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: running ? "Stop" : "Start")
            alert.addButton(withTitle: "Uninstall")
            let colors = ColorsSection()
            alert.accessoryView = colors.view
            NSApp.activate(ignoringOtherApps: true)

            let response = alert.runModal()
            colors.flushPendingWrites()
            switch response {
            case .alertSecondButtonReturn where running:
            CustomizedFlag.restoreOriginal(reason: "Stop")
                CursorRegistrar.restore()
                if !daemonIsThisProcess {
                    LaunchAgent.stop()
                    _ = LaunchAgent.waitUntilStopped(timeout: 3)
                }
                if daemonIsThisProcess {
                    present(title: "cursoradmin", message: "Stopped. The system cursors are restored.")
                    LaunchAgent.stop()
                    return 0
                }
                note = LaunchAgent.isRunning() ? "The background service is still running." : "Stopped. The system cursors are restored."
                continue
            case .alertSecondButtonReturn:
                do {
                    let result = try LaunchAgent.start()
                    if result.running {
                        let applied = (try? CursorRegistrar.applyCurrentAppearance()) ?? []
                        let ok = !applied.isEmpty && applied.allSatisfy(\.verified)
                        note = "Started. Verification: \(ok ? "PASS" : "FAIL")"
                    } else {
                        note = result.message ?? "The background service did not start."
                    }
                } catch {
                    note = String(describing: error)
                }
                continue
            case .alertThirdButtonReturn:
            CustomizedFlag.restoreOriginal(reason: "Uninstall")
                CursorRegistrar.restore()
                try? FileManager.default.removeItem(at: localBinLink)
                let support = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/cursoradmin")
                try? FileManager.default.removeItem(at: support)
                if !daemonIsThisProcess {
                    LaunchAgent.stop()
                }
                present(
                    title: "cursoradmin",
                    message: "Uninstalled. The LaunchAgent and \(localBinLink.path) are removed, and the system cursors are restored. You can drag cursoradmin.app to the Trash."
                )
                if daemonIsThisProcess {
                    LaunchAgent.stop()
                }
                return 0
            default:
                return 0
            }
        }
    }

    private static func isInstalled(binary: String) -> Bool {
        localBinLink.resolvingSymlinksInPath().path == binary
    }

    private static func bundledBinaryPath() -> String? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let resolved = executable.resolvingSymlinksInPath().path
        guard resolved.contains(".app/Contents/MacOS/") else { return nil }
        return resolved
    }

    private static func isOnDiskImage(_ bundleURL: URL) -> Bool {
        let path = bundleURL.resolvingSymlinksInPath().path
        if path.hasPrefix("/Volumes/") { return true }
        let values = try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly == true
    }

    private static func replaceSymlink(at link: URL, destination: String) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil
            || FileManager.default.fileExists(atPath: link.path) {
            try FileManager.default.removeItem(at: link)
        }
        try FileManager.default.createSymbolicLink(
            atPath: link.path,
            withDestinationPath: destination
        )
    }

    static func loginPathContainsLocalBin() -> Bool {
        let localBin = localBinDirectory.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lic", "print -r -- __CURSORADMIN_PATH__:$PATH"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return false
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard let line = output.split(separator: "\n").last(where: { $0.contains("__CURSORADMIN_PATH__:") }) else {
            return false
        }
        let path = line.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        return path.split(separator: ":").map(String.init).contains(localBin)
    }

    private static func present(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
