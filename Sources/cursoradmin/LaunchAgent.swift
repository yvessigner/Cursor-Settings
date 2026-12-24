import AppKit
import Darwin
import Foundation
import Security
import ServiceManagement

/// Locates the running executable and the installed cursoradmin.app.
///
/// Only a binary inside an installed app bundle may register the LaunchAgent.
/// A binary in the repo folder or in .build would be registered by its own
/// path, would not find the bundled artwork, and would not get the app's
/// Full Disk Access.
enum AppBundle {
    static let bundleIdentifier = "local.cursoradmin"

    /// Path of this executable with symlinks resolved (~/.local/bin/cursoradmin
    /// resolves to the binary inside the app).
    static var executableURL: URL {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        if _NSGetExecutablePath(&buffer, &size) == 0 {
            let path = String(cString: buffer)
            return URL(fileURLWithPath: path).resolvingSymlinksInPath()
        }
        return URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    }

    /// The app bundle that contains `executable`, if it sits in X.app/Contents/MacOS.
    static func bundle(containing executable: URL) -> URL? {
        let macOS = executable.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS" else { return nil }
        let contents = macOS.deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents" else { return nil }
        let app = contents.deletingLastPathComponent()
        guard app.pathExtension == "app" else { return nil }
        return app
    }

    /// The app bundle this process runs from, if any.
    static var currentAppBundle: URL? {
        bundle(containing: executableURL)
    }

    static var isInsideAppBundle: Bool {
        currentAppBundle != nil
    }

    /// True when Bundle.main is the app bundle. SMAppService looks for the
    /// agent plist in Bundle.main, so it must be.
    static var mainBundleIsApp: Bool {
        Bundle.main.bundleURL.resolvingSymlinksInPath().pathExtension == "app"
    }

    static func binary(in app: URL) -> URL {
        app.appendingPathComponent("Contents/MacOS/cursoradmin")
    }

    /// True when `app` is a usable cursoradmin.app with its bundled LaunchAgent.
    static func isUsableApp(_ app: URL) -> Bool {
        let fm = FileManager.default
        let agent = app.appendingPathComponent("Contents/Library/LaunchAgents/\(LaunchAgent.plistName)")
        guard fm.isExecutableFile(atPath: binary(in: app).path), fm.fileExists(atPath: agent.path) else {
            return false
        }
        // Never delegate to a copy on a disk image or another read-only volume.
        let resolved = app.resolvingSymlinksInPath().path
        if resolved.hasPrefix("/Volumes/") { return false }
        if let values = try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]), values.volumeIsReadOnly == true {
            return false
        }
        let identifier = Bundle(url: app)?.bundleIdentifier
        return identifier == nil || identifier == bundleIdentifier
    }

    /// The installed cursoradmin.app: /Applications, ~/Applications, then
    /// whatever LaunchServices knows, skipping copies that are not usable.
    static func installedApp() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates = [
            URL(fileURLWithPath: "/Applications/cursoradmin.app"),
            home.appendingPathComponent("Applications/cursoradmin.app")
        ]
        if let known = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            candidates.append(known)
        }
        return candidates.first(where: isUsableApp)?.resolvingSymlinksInPath()
    }

    static let installHint = "Install cursoradmin.app in /Applications (make dmg, then drag it there) and open it once."

    /// Makes sure commands run from the binary inside the installed app.
    /// - Outside any app bundle: re-executes the installed app's binary with the
    ///   same arguments. Without an installed app, `start` and `launchd` fail
    ///   with a hint; other commands continue (they never register anything).
    /// - Inside an app bundle that Bundle.main does not see (for example when
    ///   started through a symlink): re-executes the real binary path.
    /// Returns only when the current process may continue. Otherwise it exits.
    static func ensureRunningFromApp() {
        let command = CommandLine.arguments.dropFirst().first ?? ""
        // Build steps run the freshly built binary from .build.
        if command == "icon" || command == "preview" { return }
        if ProcessInfo.processInfo.environment["CURSORADMIN_REEXEC"] == "1" { return }

        let executable = executableURL
        if let app = currentAppBundle {
            if mainBundleIsApp { return }
            if isUsableApp(app) {
                reexec(binary(in: app).path)
            }
            return
        }

        if let app = installedApp() {
            let target = binary(in: app).resolvingSymlinksInPath().path
            if target != executable.path {
                reexec(target)
            }
        }

        if command == "start" || command == "launchd" {
            let message = "cursoradmin: \(executable.path) is not inside cursoradmin.app, and no installed cursoradmin.app was found. \(installHint)"
            fputs(message + "\n", stderr)
            if command == "launchd" {
                LaunchAgent.appendLog(message)
            }
            exit(1)
        }
    }

    private static func reexec(_ path: String) -> Never {
        var arguments = CommandLine.arguments
        if arguments.isEmpty { arguments = [path] }
        arguments[0] = path
        var cArguments: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        cArguments.append(nil)
        var environment = ProcessInfo.processInfo.environment
        environment["CURSORADMIN_REEXEC"] = "1"
        var cEnvironment: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
        cEnvironment.append(nil)
        _ = execve(path, cArguments, cEnvironment)
        let reason = String(cString: strerror(errno))
        fputs("cursoradmin: could not run \(path): \(reason)\n", stderr)
        exit(1)
    }
}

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

    /// Appends a line to ~/Library/Logs/cursoradmin.log.
    static func appendLog(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = logURL
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// The cursoradmin.app bundle this executable belongs to, if any.
    static var appBundleURL: URL? {
        AppBundle.currentAppBundle
    }

    static var bundledAgentPlistURL: URL? {
        guard let app = appBundleURL else { return nil }
        let url = app.appendingPathComponent("Contents/Library/LaunchAgents/\(plistName)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// True when the agent is managed by SMAppService from the bundle's
    /// Contents/Library/LaunchAgents plist.
    static var usesServiceManagement: Bool {
        bundledAgentPlistURL != nil && AppBundle.mainBundleIsApp
    }

    private static var service: SMAppService {
        SMAppService.agent(plistName: plistName)
    }

    /// Result of one `cursoradmin start`.
    struct StartResult {
        var running: Bool
        var requiresApproval: Bool
        var message: String?
        /// True when a stale registration from a previous build was replaced.
        var reregistered: Bool = false
        /// True when the daemon did not start with exit code 78 (EX_CONFIG).
        var exit78: Bool = false
    }

    // MARK: - Stale registrations after a rebuild

    static let updatedMessage = "Updated app detected — re-registered background service"

    static let exit78Message = "The background service could not start (exit code 78, EX_CONFIG). This is usually a stale registration from a previous build: launchd still pins the old build's code signature. Click Re-register (or run cursoradmin reregister) to register the current build again."

    private static var registeredHashURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/cursoradmin", isDirectory: true)
            .appendingPathComponent("registered-cdhash")
    }

    /// The code signature hash (cdhash) of the app's binary, as hex.
    static func currentCDHash() -> String? {
        guard let binary = AppBundle.executableURL as URL? else { return nil }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(binary as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else {
            return nil
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let unique = dictionary[kSecCodeInfoUnique as String] as? Data else {
            return nil
        }
        return unique.map { String(format: "%02x", $0) }.joined()
    }

    private static func savedCDHash() -> String? {
        guard let text = try? String(contentsOf: registeredHashURL, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func saveCDHash(_ hash: String?) {
        guard let hash else { return }
        try? FileManager.default.createDirectory(at: registeredHashURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (hash + "\n").write(to: registeredHashURL, atomically: true, encoding: .utf8)
    }

    /// Unregisters with the completion-handler API and waits (bounded) for it.
    private static func unregisterAndWait(_ service: SMAppService) {
        if service.status == .notRegistered || service.status == .notFound { return }
        let done = DispatchSemaphore(value: 0)
        service.unregister { _ in done.signal() }
        _ = done.wait(timeout: .now() + 5)
    }

    /// Replaces the SMAppService registration with one for the current build:
    /// unregister (awaited), bootout, register, then save the new cdhash.
    @discardableResult
    static func reregister() throws -> StartResult {
        guard usesServiceManagement else {
            throw CLIError.message("\(AppBundle.executableURL.path) is not inside an installed cursoradmin.app. \(AppBundle.installHint)")
        }
        let service = self.service
        unregisterAndWait(service)
        _ = runLaunchctl(["bootout", "gui/\(getuid())/\(label)"], timeout: 5)
        do {
            try service.register()
        } catch {
            if service.status != .requiresApproval && service.status != .enabled {
                if LoginItemsHelp.isNotPermitted(error) {
                    return StartResult(running: false, requiresApproval: true, message: LoginItemsHelp.guidance, reregistered: true)
                }
                throw CLIError.message("SMAppService register failed: \(error.localizedDescription)")
            }
        }
        saveCDHash(currentCDHash())
        if service.status == .requiresApproval {
            return StartResult(running: false, requiresApproval: true, message: LoginItemsHelp.guidance, reregistered: true)
        }
        if waitUntilRunning(timeout: 5) {
            return StartResult(running: true, requiresApproval: false, message: updatedMessage, reregistered: true)
        }
        let job = jobInfo()
        return StartResult(
            running: false,
            requiresApproval: false,
            message: "Re-registered the background service, but it is not running" + (job.map { " (launchd: \($0.summary))" } ?? "") + ".",
            reregistered: true,
            exit78: job?.lastExitCode == 78
        )
    }

    /// True when the registration is stale: the binary's cdhash differs from the
    /// one saved at the last registration, or launchd refuses to spawn it
    /// (exit 78, or "spawn scheduled" after failed runs).
    static func registrationIsStale() -> Bool {
        guard usesServiceManagement else { return false }
        let current = currentCDHash()
        if let current, let saved = savedCDHash(), saved != current {
            return true
        }
        guard let job = jobInfo() else { return false }
        if job.lastExitCode == 78 { return true }
        if let state = job.state, state.contains("spawn scheduled"), (job.runs ?? 0) > 0, !isRunning() {
            return true
        }
        // A rebuilt app can be refused by a launch constraint (LWCR) or a
        // code-signing check without exit code 78 in the job info.
        if !isRunning() {
            let text = job.rawOutput
            if text.contains("lwcr") || text.contains("launch constraint") || text.contains("code signature")
                || text.contains("codesigning") || text.contains("exit code 78") || text.contains("ex_config") {
                return true
            }
        }
        return false
    }

    /// Called on app launch and before starting: re-registers when stale.
    /// Returns a message to show when it re-registered.
    static func reregisterIfStale() -> String? {
        guard registrationIsStale() else { return nil }
        do {
            let result = try reregister()
            return result.message ?? updatedMessage
        } catch {
            return "Could not re-register the background service: \(error)"
        }
    }

    /// Registers the bundle's LaunchAgent with SMAppService so Login Items
    /// shows the app's name and icon. A legacy ~/Library/LaunchAgents plist is
    /// booted out and removed first. Never registers a binary outside a bundle,
    /// and never waits on `launchctl kickstart`.
    static func start() throws -> StartResult {
        guard usesServiceManagement else {
            throw CLIError.message("\(AppBundle.executableURL.path) is not inside an installed cursoradmin.app. \(AppBundle.installHint)")
        }
        registerWithLaunchServices()
        let hadLegacy = removeLegacyAgent()

        // After a rebuild the ad-hoc signature changes and launchd refuses the
        // old registration (exit 78). Register the current build again.
        if registrationIsStale() {
            return try reregister()
        }

        let service = self.service
        if service.status == .enabled && !hadLegacy {
            if isRunning() {
                return StartResult(running: true, requiresApproval: false, message: nil)
            }
        } else if service.status == .enabled && hadLegacy {
            // The legacy job used the same label; register afresh.
            try? service.unregister()
        }

        if service.status != .enabled {
            do {
                try service.register()
            } catch {
                if service.status != .requiresApproval && service.status != .enabled {
                    if LoginItemsHelp.isNotPermitted(error) {
                        // Background permission for cursoradmin is off in Login Items.
                        return StartResult(running: false, requiresApproval: true, message: LoginItemsHelp.guidance)
                    }
                    throw CLIError.message("SMAppService register failed: \(error.localizedDescription)")
                }
            }
        }

        if service.status == .requiresApproval {
            return StartResult(
                running: false,
                requiresApproval: true,
                message: LoginItemsHelp.guidance
            )
        }

        if waitUntilRunning(timeout: 2.5) {
            saveCDHash(currentCDHash())
            return StartResult(running: true, requiresApproval: false, message: nil)
        }

        // Registered but not running. Ask launchd to start it, without waiting.
        if isLoaded() {
            _ = runLaunchctl(["kickstart", "gui/\(getuid())/\(label)"], timeout: 2)
            if waitUntilRunning(timeout: 2.5) {
                saveCDHash(currentCDHash())
                return StartResult(running: true, requiresApproval: false, message: nil)
            }
        }

        // Still not running: a stale registration can show up only now.
        if registrationIsStale() {
            return try reregister()
        }

        let job = jobInfo()
        var message = "the LaunchAgent is registered, but the daemon is not running"
        if let job {
            message += " (launchd: \(job.summary))"
            if job.lastExitCode == 78 {
                return StartResult(running: false, requiresApproval: false, message: exit78Message, exit78: true)
            }
        }
        message += ". See ~/Library/Logs/cursoradmin.log and: launchctl print gui/\(getuid())/\(label)"
        return StartResult(running: false, requiresApproval: false, message: message)
    }

    /// Unregisters the agent and removes any legacy plist. Never blocks for long.
    static func stop() {
        if usesServiceManagement {
            let service = self.service
            if service.status != .notRegistered && service.status != .notFound {
                try? service.unregister()
            }
        }
        if launchdKnowsJob() {
            _ = bootout()
        }
        removeLegacyAgent()
    }

    static func unloadAndRemove() {
        stop()
    }

    /// True when the daemon process is actually alive.
    static func isRunning() -> Bool {
        guard let pid = jobInfo()?.pid, pid > 0 else { return false }
        if kill(pid_t(pid), 0) == 0 { return true }
        return errno == EPERM
    }

    /// True when launchd knows the job or SMAppService has it registered.
    /// A registered job is not necessarily running; use isRunning() for that.
    static func isLoaded() -> Bool {
        if usesServiceManagement {
            let status = service.status
            if status == .enabled { return true }
            if status == .requiresApproval { return false }
        }
        return launchdKnowsJob()
    }

    static func serviceStatusDescription() -> String {
        var parts: [String] = []
        if usesServiceManagement {
            switch service.status {
            case .notRegistered: parts.append("SMAppService: not registered")
            case .enabled: parts.append("SMAppService: enabled")
            case .requiresApproval: parts.append("SMAppService: requires approval in Login Items")
            case .notFound: parts.append("SMAppService: not found")
            @unknown default: parts.append("SMAppService: unknown")
            }
        } else {
            parts.append("not running from an app bundle")
        }
        if FileManager.default.fileExists(atPath: plistURL.path) {
            parts.append("legacy plist present: \(plistURL.path)")
        }
        return parts.joined(separator: "; ")
    }

    static func pid() -> Int? {
        jobInfo()?.pid
    }

    /// What `launchctl print` says about the job.
    struct JobInfo {
        var path: String?
        var program: String?
        var state: String?
        var pid: Int?
        var lastExitCode: Int?
        var runs: Int?
        /// Lowercased launchctl print output, for messages such as a code-signing constraint failure.
        var rawOutput = ""

        var summary: String {
            var parts: [String] = []
            if let state { parts.append("state = \(state)") }
            if let runs { parts.append("runs = \(runs)") }
            if let lastExitCode { parts.append("last exit code = \(lastExitCode)") }
            if let path { parts.append("path = \(path)") }
            if let program { parts.append("program = \(program)") }
            return parts.joined(separator: ", ")
        }
    }

    static func jobInfo() -> JobInfo? {
        let printed = runLaunchctl(["print", "gui/\(getuid())/\(label)"], timeout: 5)
        guard printed.status == 0 else { return nil }
        var info = JobInfo()
        info.rawOutput = printed.output.lowercased()
        var inArguments = false
        for rawLine in printed.output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if inArguments {
                if line == "}" {
                    inArguments = false
                } else if info.program == nil {
                    info.program = line
                }
                continue
            }
            if line == "arguments = {" {
                inArguments = true
            } else if line.hasPrefix("path = ") && info.path == nil {
                info.path = String(line.dropFirst(7))
            } else if line.hasPrefix("program = ") && info.program == nil {
                info.program = String(line.dropFirst(10))
            } else if line.hasPrefix("state = ") && info.state == nil {
                info.state = String(line.dropFirst(8))
            } else if line.hasPrefix("pid = ") && info.pid == nil {
                info.pid = Int(line.dropFirst(6))
            } else if line.hasPrefix("runs = ") && info.runs == nil {
                info.runs = Int(line.dropFirst(7))
            } else if line.hasPrefix("last exit code = ") && info.lastExitCode == nil {
                let value = line.dropFirst(17).split(separator: ":").first.map(String.init) ?? ""
                info.lastExitCode = Int(value.trimmingCharacters(in: .whitespaces))
            }
        }
        return info
    }

    static func waitUntilRunning(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if isRunning() { return true }
            if Date() >= deadline { return false }
            usleep(200_000)
        }
    }

    static func waitUntilStopped(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if !isRunning() { return true }
            if Date() >= deadline { return false }
            usleep(100_000)
        }
    }

    static func registerWithLaunchServices() {
        guard let app = appBundleURL else { return }
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        guard FileManager.default.isExecutableFile(atPath: lsregister) else { return }
        _ = runProcess(lsregister, ["-f", app.path], timeout: 10)
    }

    private static func launchdKnowsJob() -> Bool {
        let printed = runLaunchctl(["print", "gui/\(getuid())/\(label)"], timeout: 5)
        if printed.status == 0 { return true }
        let listed = runLaunchctl(["list", label], timeout: 5)
        return listed.status == 0
    }

    /// Boots out and removes a legacy ~/Library/LaunchAgents/local.cursoradmin.plist.
    /// Returns true when a legacy plist or a job loaded from outside the app was found.
    @discardableResult
    static func removeLegacyAgent() -> Bool {
        let fileExists = FileManager.default.fileExists(atPath: plistURL.path)
        let job = jobInfo()
        let jobFromLegacyFile = job?.path?.hasSuffix("/Library/LaunchAgents/\(label).plist") ?? false
        let jobOutsideBundle: Bool = {
            guard let program = job?.program else { return false }
            return program.hasPrefix("/") && !program.contains(".app/Contents/MacOS/")
        }()
        guard fileExists || jobFromLegacyFile || jobOutsideBundle else { return false }

        // Remove the plist before bootout. Stopping the LaunchAgent can
        // terminate this process before a later delete would run.
        if fileExists {
            try? FileManager.default.removeItem(at: plistURL)
        }
        if job != nil {
            _ = bootout()
        }
        if fileExists {
            _ = runLaunchctl(["unload", "-w", plistURL.path], timeout: 5)
        }
        appendLog("removed legacy LaunchAgent (plist: \(fileExists ? "yes" : "no"), program: \(job?.program ?? "none"))")
        // Give launchd a moment to drop the old job before registering.
        for _ in 0..<20 where launchdKnowsJob() && jobInfo()?.pid == nil {
            usleep(100_000)
        }
        return true
    }

    private static func bootout() -> (status: Int32, output: String) {
        let result = runLaunchctl(["bootout", "gui/\(getuid())/\(label)"], timeout: 5)
        return (result.status, result.output)
    }

    private static func runLaunchctl(_ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String) {
        let result = runProcess("/bin/launchctl", arguments, timeout: timeout)
        return (result.status, result.output)
    }

    /// Runs a tool and gives up after `timeout` seconds, so no command can hang
    /// on a child process. Output is drained while the tool runs.
    static func runProcess(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> (status: Int32, output: String, timedOut: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return (1, error.localizedDescription, false)
        }

        let lock = NSLock()
        var data = Data()
        let reader = DispatchGroup()
        reader.enter()
        DispatchQueue.global().async {
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock()
            data = output
            lock.unlock()
            reader.leave()
        }

        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 1)
            }
        }
        _ = reader.wait(timeout: .now() + 1)
        lock.lock()
        let output = String(data: data, encoding: .utf8) ?? ""
        lock.unlock()
        let status: Int32 = process.isRunning ? -1 : process.terminationStatus
        return (timedOut ? -1 : status, output, timedOut)
    }
}

enum CLIError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self {
        case .message(let text): return text
        }
    }
}

/// Guidance when macOS does not let cursoradmin run in the background:
/// SMAppService register fails with "Operation not permitted" (EPERM), or the
/// agent needs approval in Login Items.
enum LoginItemsHelp {
    static let title = "cursoradmin is not allowed to run in the background"

    static let guidance = """
    Background permission for cursoradmin is off, so macOS did not start its background service.
    Open System Settings › General › Login Items & Extensions, turn on cursoradmin under "Allow in the Background", then run cursoradmin start (or click Start in the cursoradmin window).
    """

    static func isNotPermitted(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EPERM) { return true }
        if nsError.code == Int(EPERM) && nsError.domain != NSCocoaErrorDomain { return true }
        let text = (nsError.localizedDescription + " " + String(describing: error)).lowercased()
        if text.contains("operation not permitted") { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlying.code == Int(EPERM) && underlying.domain == NSPOSIXErrorDomain
        }
        return false
    }

    static func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Shows the explanation with an "Open Login Items" button. As a sheet on
    /// `window` when one is given.
    static func presentAlert(on window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = guidance
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open Login Items")
        alert.addButton(withTitle: "Cancel")
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    openLoginItems()
                }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                openLoginItems()
            }
        }
    }
}
