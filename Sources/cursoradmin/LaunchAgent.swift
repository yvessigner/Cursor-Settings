import Foundation
import ServiceManagement

enum LaunchAgent {
    static let label = "local.cursoradmin"
    static let plistName = "local.cursoradmin.plist"
    static let bundleIdentifier = "local.cursoradmin"

    /// Legacy location used before the agent moved into the app bundle.
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var logURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cursoradmin.log")
    }

    /// The cursoradmin.app bundle this executable belongs to, if any.
    static var appBundleURL: URL? {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard bundle.pathExtension == "app" else { return nil }
        return bundle
    }

    static var bundledAgentPlistURL: URL? {
        guard let app = appBundleURL else { return nil }
        let url = app.appendingPathComponent("Contents/Library/LaunchAgents/\(plistName)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// True when the agent is managed by SMAppService from the bundle's
    /// Contents/Library/LaunchAgents plist.
    static var usesServiceManagement: Bool {
        bundledAgentPlistURL != nil
    }

    private static var service: SMAppService {
        SMAppService.agent(plistName: plistName)
    }

    /// Registers the agent. The bundle's own LaunchAgent is preferred so Login
    /// Items shows the app's name and icon; the legacy ~/Library/LaunchAgents
    /// plist is only used when running outside an app bundle.
    static func installAndLoad(binaryPath: String) throws {
        registerWithLaunchServices()
        // Old installs left a plist in ~/Library/LaunchAgents. Remove it first so
        // two copies of the agent never run at once.
        removeLegacyPlist()

        if usesServiceManagement {
            let service = self.service
            if service.status == .enabled {
                // Already registered. Make sure it is running.
                if pid() == nil {
                    _ = runLaunchctl(["kickstart", "gui/\(getuid())/\(label)"])
                }
                return
            }
            do {
                try service.register()
            } catch {
                if service.status != .requiresApproval {
                    throw CLIError.message("SMAppService register failed: \(error.localizedDescription)")
                }
            }
            if service.status == .requiresApproval {
                fputs("cursoradmin: allow cursoradmin in System Settings > General > Login Items to start it.\n", stderr)
                SMAppService.openSystemSettingsLoginItems()
            }
            return
        }

        try installLegacy(binaryPath: binaryPath)
    }

    static func unloadAndRemove() {
        if usesServiceManagement {
            let service = self.service
            if service.status != .notRegistered && service.status != .notFound {
                do {
                    try service.unregister()
                } catch {
                    // Fall through and make sure launchd lets go of the job.
                }
            }
            if isLoaded() {
                _ = bootout()
            }
        }
        if !usesServiceManagement {
            _ = bootout()
        }
        removeLegacyPlist()
    }

    static func isLoaded() -> Bool {
        if usesServiceManagement {
            let status = service.status
            if status == .enabled { return true }
            if status == .requiresApproval { return false }
        }
        return launchdKnowsJob()
    }

    static func serviceStatusDescription() -> String {
        guard usesServiceManagement else { return "legacy LaunchAgent (~/Library/LaunchAgents)" }
        switch service.status {
        case .notRegistered: return "not registered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requires approval in Login Items"
        case .notFound: return "not found"
        @unknown default: return "unknown"
        }
    }

    static func pid() -> Int? {
        let uid = getuid()
        let printed = runLaunchctl(["print", "gui/\(uid)/\(label)"])
        for line in printed.output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("pid = ") {
                return Int(trimmed.dropFirst(6))
            }
        }
        return nil
    }

    static func registerWithLaunchServices() {
        guard let app = appBundleURL else { return }
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        guard FileManager.default.isExecutableFile(atPath: lsregister) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: lsregister)
        process.arguments = ["-f", app.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    private static func launchdKnowsJob() -> Bool {
        let uid = getuid()
        let printed = runLaunchctl(["print", "gui/\(uid)/\(label)"])
        if printed.status == 0 { return true }
        let listed = runLaunchctl(["list", label])
        return listed.status == 0
    }

    private static func removeLegacyPlist() {
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return }
        // Remove the plist before bootout. Stopping the LaunchAgent can
        // terminate this process before a later delete would run.
        try? FileManager.default.removeItem(at: plistURL)
        _ = bootout()
        _ = runLaunchctl(["unload", "-w", plistURL.path])
    }

    private static func installLegacy(binaryPath: String) throws {
        let template = try loadTemplate()
        let rendered = template
            .replacingOccurrences(of: "__CURSORADMIN_PATH__", with: binaryPath)
            .replacingOccurrences(of: "__LOG_PATH__", with: logURL.path)
        let directory = plistURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rendered.write(to: plistURL, atomically: true, encoding: .utf8)

        _ = bootout()
        let uid = getuid()
        let bootstrap = runLaunchctl(["bootstrap", "gui/\(uid)", plistURL.path])
        if bootstrap.status != 0 {
            // Older launchctl fallback.
            let load = runLaunchctl(["load", "-w", plistURL.path])
            if load.status != 0 {
                throw CLIError.message("launchctl bootstrap failed: \(bootstrap.output)\(load.output)")
            }
        }
        // RunAtLoad starts the agent on bootstrap. kickstart -k can hang if the
        // process is still coming up, so only kick if it is not running yet.
        if pid() == nil {
            _ = runLaunchctl(["kickstart", "gui/\(uid)/\(label)"])
        }
    }

    private static func bootout() -> (status: Int32, output: String) {
        let uid = getuid()
        return runLaunchctl(["bootout", "gui/\(uid)/\(label)"])
    }

    private static func loadTemplate() throws -> String {
        let candidates = [
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("local.cursoradmin.plist"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/LaunchAgents/local.cursoradmin.plist"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/LaunchAgents/local.cursoradmin.plist")
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        return embeddedTemplate
    }

    private static func runLaunchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    private static let embeddedTemplate = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>Label</key>
    	<string>local.cursoradmin</string>
    	<key>AssociatedBundleIdentifiers</key>
    	<array>
    		<string>local.cursoradmin</string>
    	</array>
    	<key>ProgramArguments</key>
    	<array>
    		<string>__CURSORADMIN_PATH__</string>
    		<string>launchd</string>
    	</array>
    	<key>RunAtLoad</key>
    	<true/>
    	<key>KeepAlive</key>
    	<true/>
    	<key>LimitLoadToSessionType</key>
    	<string>Aqua</string>
    	<key>ProcessType</key>
    	<string>Interactive</string>
    	<key>StandardOutPath</key>
    	<string>__LOG_PATH__</string>
    	<key>StandardErrorPath</key>
    	<string>__LOG_PATH__</string>
    </dict>
    </plist>
    """
}

enum CLIError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): return text
        }
    }
}
