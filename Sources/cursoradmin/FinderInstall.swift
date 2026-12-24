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
        // Opened from Finder: a regular app, so its windows and the color panel
        // can become active. The process exits when the window closes.
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)

        guard let binary = bundledBinaryPath() else {
            return presentInstalledStatus(launchIssue: "This copy is not inside cursoradmin.app. Nothing was installed.")
        }

        if isOnDiskImage(Bundle.main.bundleURL) {
            return presentInstalledStatus(
                launchIssue: "cursoradmin is running from the disk image. Drag cursoradmin.app to Applications, then open it from there. Nothing was installed."
            )
        }

        if isInstalled(binary: binary) {
            return presentInstalledStatus()
        }
        // First launch: open the controls window straight away and install from
        // there. The install steps appear in the window's status list.
        return presentInstalledStatus(installBinary: binary)
    }

    /// The LaunchAgent keeps this app running, so a later Finder open is delivered
    /// to the daemon as a reopen instead of a new process.
    static func presentStatusFromRunningDaemon() {
        if showingStatus {
            statusController?.show()
            return
        }
        showingStatus = true

        // StatusWindowController.show() makes the app regular and activates it.
        _ = presentInstalledStatus()
    }

    /// Called when the status window shown by the daemon closes.
    static func statusWindowClosed() {
        showingStatus = false
        statusController = nil
        if CommandLine.arguments.contains("launchd"), LaunchAgent.isRunning() {
            // Back to a background app, so no Dock icon stays behind.
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private static var showingStatus = false

    /// Installs cursoradmin without any dialog: the ~/.local/bin symlink, the
    /// background service and the cursor appearance. Returns the status lines
    /// to show in the controls window.
    static func install(binary: String) -> (lines: [(StatusKind, String)], requiresApproval: Bool, exit78: Bool) {
        var lines: [(StatusKind, String)] = []
        do {
            try FileManager.default.createDirectory(at: localBinDirectory, withIntermediateDirectories: true)
            try replaceSymlink(at: localBinLink, destination: binary)
            lines.append((.ok, "Linked \(localBinLink.path) to cursoradmin.app."))
            let result = try LaunchAgent.start()
            if result.reregistered {
                lines.append((.ok, LaunchAgent.updatedMessage))
            }
            if result.requiresApproval {
                lines.append((.warning, "Installed. The background service needs permission in Login Items."))
                return (lines, true, false)
            }
            let checks = result.running ? ((try? CursorRegistrar.applyCurrentAppearance()) ?? []) : []
            let verified = result.running && !checks.isEmpty && checks.allSatisfy(\.verified)
            if result.running {
                lines.append((.ok, "Started the background service and applied the cursor."))
            } else {
                lines.append((.warning, "Installed, but the background service is not running."))
            }
            if let message = result.message, !result.running {
                lines.append((.warning, message))
            }
            lines.append((verified ? .ok : .warning, "Verification: \(verified ? "PASS" : "FAIL")"))
            if !loginPathContainsLocalBin() {
                lines.append((.warning, "~/.local/bin is not on your PATH. Add this line to ~/.zshrc: " + pathLine))
            }
            return (lines, false, !result.running && result.exit78)
        } catch {
            lines.append((.warning, "cursoradmin could not install: " + String(describing: error)))
            return (lines, false, false)
        }
    }

    /// Status window, a regular titled window with close and minimize buttons.
    /// It shows the status, Start or Stop (depending on whether the daemon
    /// process is alive), Uninstall…, and the Pointer settings section.
    /// The red close button or Cmd-W closes it.
    private static func presentInstalledStatus(installBinary: String? = nil, launchIssue: String? = nil) -> Int32 {
        let controller = StatusWindowController(daemonIsThisProcess: CommandLine.arguments.contains("launchd"))
        if let launchIssue {
            controller.model.log(.warning, launchIssue)
        }
        if let installBinary {
            controller.installOnShow = installBinary
        }
        statusController = controller
        controller.show()
        if CommandLine.arguments.contains("launchd") {
            // The daemon keeps its run loop; the window lives alongside it.
            return 0
        }
        NSApp.run()
        statusController = nil
        return 0
    }

    private static var statusController: StatusWindowController?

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
}
