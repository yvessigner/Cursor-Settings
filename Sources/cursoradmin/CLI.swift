import Foundation

enum CLI {
    static func run(arguments: [String]) -> Int32 {
        let args = Array(arguments.dropFirst())
        guard let command = args.first else {
            printHelp()
            return 1
        }

        do {
            switch command {
            case "start":
                try start()
            case "stop":
                stop()
            case "reregister":
                try reregister()
            case "uninstall":
                return Uninstaller.runCLI(arguments: Array(args.dropFirst()))
            case "status":
                printStatus()
            case "fullstatus":
                printFullStatus()
            case "settings", "set":
                try settings(Array(args.dropFirst()))
            case "launchd":
                CursorDaemon().run()
            case "help", "-h", "--help":
                printHelp()
            case "preview":
                try preview()
            case "preset", "presets":
                try preset(Array(args.dropFirst()))
            case "icon":
                try icon(Array(args.dropFirst()))
            default:
                fputs("cursoradmin: unknown command \(command)\n", stderr)
                printHelp()
                return 1
            }
            return 0
        } catch {
            fputs("cursoradmin: \(error)\n", stderr)
            return 1
        }
    }

    private static func reregister() throws {
        let result = try LaunchAgent.reregister()
        if result.requiresApproval {
            fputs("cursoradmin: \(result.message ?? LoginItemsHelp.guidance)\n", stderr)
            exit(2)
        }
        guard result.running else {
            fputs("cursoradmin: \(result.message ?? "the background service is not running")\n", stderr)
            exit(1)
        }
        _ = try? CursorRegistrar.applyCurrentAppearance()
        print("cursoradmin: re-registered the background service")
    }

    private static func start() throws {
        let result = try LaunchAgent.start()
        if result.reregistered && result.running {
            print("cursoradmin: \(LaunchAgent.updatedMessage)")
        }
        if let message = result.message, !result.running {
            fputs("cursoradmin: \(message)\n", stderr)
        }
        guard result.running else {
            exit(result.requiresApproval ? 2 : 1)
        }
        // Apply immediately as well, in case the agent takes a moment to launch.
        let checks = try CursorRegistrar.applyCurrentAppearance()
        let failed = checks.filter { !$0.verified }
        if !failed.isEmpty {
            fputs("cursoradmin: started, but read-back failed for \(failed.map(\.name).joined(separator: ", "))\n", stderr)
        }
        print("cursoradmin: started")
    }

    private static func stop() {
        let daemonPID = LaunchAgent.pid()
        LaunchAgent.stop()
        // Wait for the daemon to exit so it cannot clear the flag again after
        // it is restored here (up to 3 seconds).
        if let daemonPID {
            for _ in 0..<30 where kill(pid_t(daemonPID), 0) == 0 {
                usleep(100_000)
            }
        }
        CustomizedFlag.restoreOriginal(reason: "cursoradmin stop")
        CursorRegistrar.restore()
        print("cursoradmin: stopped")
    }

    private static func printStatus() {
        let running = LaunchAgent.isRunning()
        print("cursoradmin:state = \"\(running ? "RUNNING" : "STOPPED")\"")
    }

    private static func printFullStatus() {
        let running = LaunchAgent.isRunning()
        let appearance = AppearanceResolver.resolve()
        let settings = SettingsStore.load()
        let checks = running ? CursorRegistrar.verifyExpected() : []
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"

        print("cursoradmin:state = \"\(running ? "RUNNING" : "STOPPED")\"")
        if let pid = LaunchAgent.pid() {
            print("cursoradmin:pid = \(pid)")
        }
        print("cursoradmin:service = \"\(escape(LaunchAgent.serviceStatusDescription()))\"")
        print("cursoradmin:executable = \"\(escape(AppBundle.executableURL.path))\"")
        if let job = LaunchAgent.jobInfo() {
            print("cursoradmin:launchdJob = \"\(escape(job.summary))\"")
        } else {
            print("cursoradmin:launchdJob = \"not loaded\"")
        }
        print("cursoradmin:macOS = \"\(versionString)\"")
        print("cursoradmin:scale = \(CursorRegistrar.currentScale())")
        print("cursoradmin:pointerScale = \(settings.scale)")
        print("cursoradmin:sidebarIcons = \"\(settings.sidebarIcons)\"")
        print("cursoradmin:shadow = \(settings.shadow ? "yes" : "no")")
        print("cursoradmin:shadowOpacity = \(settings.shadowOpacity)")
        print("cursoradmin:shadowBlur = \(settings.shadowBlur)")
        print("cursoradmin:shadowOffsetX = \(settings.shadowOffsetX)")
        print("cursoradmin:shadowOffsetY = \(settings.shadowOffsetY)")
        print("cursoradmin:shadowColor = \"\((settings.shadowColor ?? .black).hexString)\"")
        print("cursoradmin:systemColorsReadable = \(appearance.system.readable ? "yes" : "no")")
        if let error = appearance.system.readError {
            print("cursoradmin:systemColorsError = \"\(escape(error))\"")
        }
        print("cursoradmin:fillColor = \"\(appearance.fill.hexString)\"")
        print("cursoradmin:fillSource = \"\(appearance.fillSource)\"")
        print("cursoradmin:outlineColor = \"\(appearance.outline.hexString)\"")
        print("cursoradmin:outlineSource = \"\(appearance.outlineSource)\"")
        print("cursoradmin:opacity = \(settings.opacity)")
        if let width = settings.outlineWidth {
            print("cursoradmin:outlineWidth = \(width)")
        } else {
            print("cursoradmin:outlineWidth = \"artwork\"")
        }
        print("cursoradmin:followSystemColors = \(settings.followSystemColors ? "yes" : "no")")
        for line in CustomizedFlag.fullStatusLines() {
            print(line)
        }
        for line in CursorRefresh.fullStatusLines() {
            print(line)
        }
        for type in CursorType.all {
            print("cursoradmin:cursor.\(type.id) = \"\(settings.assignment(for: type))\"")
        }
        for line in ShapeResolver.fullStatusLines() {
            print(line)
        }
        print("cursoradmin:registeredNames = \"\(CursorName.all.joined(separator: ","))\"")
        if checks.isEmpty {
            print("cursoradmin:verification = \"not applied\"")
        } else {
            for (index, check) in checks.enumerated() {
                print("cursoradmin:verification:_array_index:\(index):name = \"\(check.name)\"")
                print("cursoradmin:verification:_array_index:\(index):verified = \(check.verified ? "yes" : "no")")
                print("cursoradmin:verification:_array_index:\(index):detail = \"\(escape(check.detail))\"")
            }
            let allOK = checks.allSatisfy(\.verified)
            print("cursoradmin:verification = \"\(allOK ? "PASS" : "FAIL")\"")
        }
    }

    private static func preset(_ args: [String]) throws {
        let action = args.first ?? "list"
        let name = args.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
        switch action {
        case "list":
            let names = PresetStore.names()
            if names.isEmpty { print("cursoradmin:presets = none") }
            for n in names { print("cursoradmin:preset = \"\(n)\"") }
        case "save":
            guard !name.isEmpty else { throw CLIError.message("usage: cursoradmin preset save <name>") }
            try PresetStore.save(name: name)
            print("cursoradmin:presetSaved = \"\(name)\"")
        case "apply":
            guard !name.isEmpty else { throw CLIError.message("usage: cursoradmin preset apply <name>") }
            guard PresetStore.apply(name: name) else { throw CLIError.message("no preset named \(name)") }
            print("cursoradmin:presetApplied = \"\(name)\"")
            if LaunchAgent.isRunning() {
                _ = try? CursorRegistrar.applyCurrentAppearance()
            }
        case "active":
            if let name = PresetStore.activeName() {
                let state = PresetStore.matchesCurrent(name) ? "unmodified" : "modified"
                print("cursoradmin:activePreset = \"\(name)\"")
                print("cursoradmin:activePresetState = \(state)")
            } else {
                print("cursoradmin:activePreset = none")
            }
        case "delete", "remove":
            guard !name.isEmpty else { throw CLIError.message("usage: cursoradmin preset delete <name>") }
            guard try PresetStore.delete(name: name) else { throw CLIError.message("no preset named \(name)") }
            print("cursoradmin:presetDeleted = \"\(name)\"")
        default:
            throw CLIError.message("usage: cursoradmin preset list | save <name> | apply <name> | delete <name> | active")
        }
    }

    private static func settings(_ args: [String]) throws {
        if args.isEmpty {
            printAllSettings()
            return
        }

        let joined = args.joined(separator: " ")
        // "cursoradmin settings sidebarIcons monochrome": a key and a value separated by a space.
        if !joined.contains("="), args.count >= 2, (normalizeKey(args[0]) == "sidebarIcons" || normalizeKey(args[0]) == "mirror" || normalizeKey(args[0]) == "outlineOpacity" || normalizeKey(args[0]).hasPrefix("shadow") || normalizeKey(args[0]).hasPrefix("cursor.")) {
            try writeSetting(key: args[0], value: stripQuotes(args.dropFirst().joined(separator: " ")))
            try printSetting(args[0])
            return
        }

        if let eq = joined.range(of: "=") {
            let key = String(joined[..<eq.lowerBound]).trimmingCharacters(in: .whitespaces)
            let value = String(joined[eq.upperBound...]).trimmingCharacters(in: .whitespaces)
            try writeSetting(key: key, value: stripQuotes(value))
            try printSetting(key)
            if LaunchAgent.isRunning() {
                _ = try? CursorRegistrar.applyCurrentAppearance()
            }
            return
        }

        try printSetting(joined.trimmingCharacters(in: .whitespaces))
    }

    private static func printAllSettings() {
        for key in AppSettings.keys {
            try? printSetting("cursor:\(key)")
        }
    }

    private static func printSetting(_ rawKey: String) throws {
        let key = normalizeKey(rawKey)
        let settings = SettingsStore.load()
        switch key {
        case "followSystemColors":
            print("cursor:followSystemColors = \(settings.followSystemColors ? "yes" : "no")")
        case "overrideCustomizedFlag":
            print("cursor:overrideCustomizedFlag = \(settings.overrideCustomizedFlag ? "yes" : "no")")
        case "forceRefresh":
            print("cursor:forceRefresh = \(settings.forceRefresh ? "yes" : "no")")
        case "fillColor":
            print("cursor:fillColor = \"\(settings.fillColor?.hexString ?? "system")\"")
        case "outlineColor":
            print("cursor:outlineColor = \"\(settings.outlineColor?.hexString ?? "system")\"")
        case "outlineWidth":
            if let width = settings.outlineWidth {
                print("cursor:outlineWidth = \(width)")
            } else {
                print("cursor:outlineWidth = \"artwork\"")
            }
        case "opacity":
            print("cursor:opacity = \(settings.opacity)")
        case "outlineOpacity":
            print("cursor:outlineOpacity = \(settings.outlineOpacity)")
        case "mirror":
            print("cursor:mirror = \(settings.mirror ? "yes" : "no")")
        case "scale":
            print("cursor:scale = \(settings.scale)")
        case "shape":
            print("cursor:shape = \"\(settings.shape)\"")
        case let cursorKey where cursorKey.hasPrefix("cursor."):
            guard let type = CursorType.named(String(cursorKey.dropFirst("cursor.".count))) else {
                throw CLIError.message("unknown setting \(rawKey)")
            }
            print("cursor:\(cursorKey) = \"\(settings.assignment(for: type))\"")
        case "sidebarIcons":
            print("cursor:sidebarIcons = \"\(settings.sidebarIcons)\"")
        case "shadow":
            print("cursor:shadow = \(settings.shadow ? "yes" : "no")")
        case "shadowOpacity":
            print("cursor:shadowOpacity = \(settings.shadowOpacity)")
        case "shadowBlur":
            print("cursor:shadowBlur = \(settings.shadowBlur)")
        case "shadowOffsetX":
            print("cursor:shadowOffsetX = \(settings.shadowOffsetX)")
        case "shadowOffsetY":
            print("cursor:shadowOffsetY = \(settings.shadowOffsetY)")
        case "shadowColor":
            print("cursor:shadowColor = \"\((settings.shadowColor ?? .black).hexString)\"")
        default:
            throw CLIError.message("unknown setting \(rawKey)")
        }
    }

    private static func writeSetting(key rawKey: String, value: String) throws {
        let key = normalizeKey(rawKey)
        var settings = SettingsStore.load()
        let lowered = value.lowercased()
        let follow = value.isEmpty || lowered == "system" || lowered == "artwork"

        switch key {
        case "followSystemColors":
            if follow {
                settings.followSystemColors = true
            } else if ["yes", "true", "1"].contains(lowered) {
                settings.followSystemColors = true
            } else if ["no", "false", "0"].contains(lowered) {
                settings.followSystemColors = false
            } else {
                throw CLIError.message("followSystemColors expects yes or no")
            }
        case "overrideCustomizedFlag":
            if follow {
                settings.overrideCustomizedFlag = true
            } else if ["yes", "true", "1"].contains(lowered) {
                settings.overrideCustomizedFlag = true
            } else if ["no", "false", "0"].contains(lowered) {
                settings.overrideCustomizedFlag = false
            } else {
                throw CLIError.message("overrideCustomizedFlag expects yes or no")
            }
        case "forceRefresh":
            if follow {
                settings.forceRefresh = true
            } else if ["yes", "true", "1"].contains(lowered) {
                settings.forceRefresh = true
            } else if ["no", "false", "0"].contains(lowered) {
                settings.forceRefresh = false
            } else {
                throw CLIError.message("forceRefresh expects yes or no")
            }
        case "fillColor":
            if follow {
                settings.fillColor = nil
            } else if let color = RGBAColor.parse(value) {
                settings.fillColor = color
            } else {
                throw CLIError.message("fillColor expects #RRGGBB, #RRGGBBAA, or system")
            }
        case "outlineColor":
            if follow {
                settings.outlineColor = nil
            } else if let color = RGBAColor.parse(value) {
                settings.outlineColor = color
            } else {
                throw CLIError.message("outlineColor expects #RRGGBB, #RRGGBBAA, or system")
            }
        case "outlineWidth":
            if follow {
                settings.outlineWidth = nil
            } else if let width = Double(value), width >= 0 {
                settings.outlineWidth = width
            } else {
                throw CLIError.message("outlineWidth expects a number of points, or artwork")
            }
        case let cursorKey where cursorKey.hasPrefix("cursor."):
            guard let type = CursorType.named(String(cursorKey.dropFirst("cursor.".count))) else {
                throw CLIError.message("unknown setting \(rawKey)")
            }
            if value.isEmpty || lowered == "default" || lowered == "artwork" {
                settings.cursorAssignments.removeValue(forKey: type.id)
                if type.id == "arrow" { settings.shape = "triangle" }
            } else if lowered == "system" {
                settings.setAssignment("system", for: type)
            } else if lowered == "triangle" || (lowered == "dot" && type.id == "arrow") || (lowered == "beam" && type.id == "ibeam") || lowered == "classic" {
                settings.setAssignment(lowered, for: type)
            } else if value.hasPrefix("/") || value.hasPrefix("~/") {
                let path = value.hasPrefix("~/") ? NSHomeDirectory() + String(value.dropFirst(1)) : value
                guard FileManager.default.fileExists(atPath: path) else {
                    throw CLIError.message("\(cursorKey): no file at \(path)")
                }
                settings.setAssignment(path, for: type)
            } else {
                throw CLIError.message("\(cursorKey) expects triangle, classic, system, default, or an absolute path to an SVG file")
            }
        case "shape":
            settings.cursorAssignments.removeValue(forKey: "arrow")
            if value.isEmpty || ["artwork", "default", "triangle"].contains(lowered) {
                settings.shape = "triangle"
            } else if ["dot", "classic"].contains(lowered) {
                settings.shape = lowered
            } else if value.hasPrefix("/") {
                settings.shape = value
            } else if value.hasPrefix("~/") {
                settings.shape = NSHomeDirectory() + String(value.dropFirst(1))
            } else {
                throw CLIError.message("shape expects triangle, dot, classic, or an absolute path to an SVG file (artwork or default resets to triangle)")
            }
        case "scale":
            if value.isEmpty || ["default", "system", "artwork"].contains(lowered) {
                settings.scale = 1
            } else {
                let text = lowered.hasSuffix("x") || lowered.hasSuffix("×") ? String(lowered.dropLast()) : lowered
                guard let scale = Double(text.trimmingCharacters(in: .whitespaces)), scale.isFinite,
                      scale >= AppSettings.minimumScale, scale <= AppSettings.maximumScale else {
                    throw CLIError.message("scale expects a number from 1.0 to 4.0, or default")
                }
                settings.scale = (scale * 100).rounded() / 100
            }
        case "mirror":
            if follow || ["no", "false", "0", "off"].contains(lowered) {
                settings.mirror = false
            } else if ["yes", "true", "1", "on"].contains(lowered) {
                settings.mirror = true
            } else {
                throw CLIError.message("mirror expects yes or no")
            }
        case "outlineOpacity":
            if follow {
                settings.outlineOpacity = 1
            } else if let opacity = Double(value), opacity >= 0, opacity <= 1 {
                settings.outlineOpacity = opacity
            } else {
                throw CLIError.message("outlineOpacity expects a number from 0 to 1")
            }
        case "opacity":
            if follow {
                settings.opacity = 1
            } else if let opacity = Double(value), opacity >= 0, opacity <= 1 {
                settings.opacity = opacity
            } else {
                throw CLIError.message("opacity expects a number from 0 to 1")
            }
        case "shadow":
            if follow || ["yes", "true", "1", "on"].contains(lowered) {
                settings.shadow = true
            } else if ["no", "false", "0", "off"].contains(lowered) {
                settings.shadow = false
            } else {
                throw CLIError.message("shadow expects yes or no")
            }
        case "shadowOpacity":
            if follow || lowered == "default" {
                settings.shadowOpacity = AppSettings.defaultShadowOpacity
            } else if let v = Double(value), v >= 0, v <= 1 {
                settings.shadowOpacity = v
            } else if let v = Double(value.replacingOccurrences(of: "%", with: "")), value.hasSuffix("%"), v >= 0, v <= 100 {
                settings.shadowOpacity = v / 100
            } else {
                throw CLIError.message("shadowOpacity expects a number from 0 to 1 (or 0% to 100%)")
            }
        case "shadowBlur":
            if follow || lowered == "default" {
                settings.shadowBlur = AppSettings.defaultShadowBlur
            } else if let v = Double(value), v >= 0, v <= 3 {
                settings.shadowBlur = v
            } else {
                throw CLIError.message("shadowBlur expects a Gaussian sigma in points from 0 to 3")
            }
        case "shadowOffsetX":
            if follow || lowered == "default" {
                settings.shadowOffsetX = AppSettings.defaultShadowOffsetX
            } else if let v = Double(value), v >= -2, v <= 2 {
                settings.shadowOffsetX = v
            } else {
                throw CLIError.message("shadowOffsetX expects points from -2 to 2 (positive is right)")
            }
        case "shadowColor":
            if follow || lowered == "default" || lowered == "black" {
                settings.shadowColor = nil
            } else if let color = RGBAColor.parse(value) {
                settings.shadowColor = color
            } else {
                throw CLIError.message("shadowColor expects #RRGGBB or default (black)")
            }
        case "shadowOffsetY":
            if follow || lowered == "default" {
                settings.shadowOffsetY = AppSettings.defaultShadowOffsetY
            } else if let v = Double(value), v >= -2, v <= 2 {
                settings.shadowOffsetY = v
            } else {
                throw CLIError.message("shadowOffsetY expects points from -2 to 2 (positive is down)")
            }
        case "sidebarIcons":
            if follow || ["colored", "color", "colour"].contains(lowered) {
                settings.sidebarIcons = "colored"
            } else if ["monochrome", "mono", "gray", "grey"].contains(lowered) {
                settings.sidebarIcons = "monochrome"
            } else {
                throw CLIError.message("sidebarIcons expects colored or monochrome")
            }
        default:
            throw CLIError.message("unknown setting \(rawKey)")
        }
        SettingsStore.save(settings)
    }

    private static func icon(_ args: [String]) throws {
        let output = args.first.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("AppIcon.iconset", isDirectory: true)
        try IconMaker.writeIconset(to: output)
        print("cursoradmin:iconset = \"\(output.path)\"")
    }

    private static func preview() throws {
        let appearance = AppearanceResolver.resolve()
        let pointer = CursorRenderer.render(
            ShapeResolver.resolve().artwork,
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth,
            outlineOpacity: appearance.outlineOpacity,
            mirror: appearance.mirror,
            pointerScale: appearance.scale
        )
        let beam = CursorRenderer.render(
            try ArtworkLoader.loadBeam(),
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth,
            outlineOpacity: appearance.outlineOpacity,
            mirror: appearance.mirror,
            pointerScale: appearance.scale
        )
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        try CursorRenderer.writePreviewPNG(pointer.images[3], to: dir.appendingPathComponent("preview-pointer.png"))
        try CursorRenderer.writePreviewPNG(beam.images[3], to: dir.appendingPathComponent("preview-beam.png"))
        print("cursoradmin:previewPointer = \"preview-pointer.png\"")
        print("cursoradmin:previewBeam = \"preview-beam.png\"")
    }

    private static func normalizeKey(_ raw: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespaces)
        if key.hasPrefix("cursor:") {
            key.removeFirst("cursor:".count)
        }
        if key.hasPrefix("cursoradmin:") {
            key.removeFirst("cursoradmin:".count)
        }
        return key
    }

    private static func stripQuotes(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespaces)
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") {
            text.removeFirst()
            text.removeLast()
        }
        return text
    }

    private static func resolvedBinaryPath() -> String {
        let arg0 = CommandLine.arguments[0]
        let raw: String
        if arg0.hasPrefix("/") {
            raw = arg0
        } else {
            let cwd = FileManager.default.currentDirectoryPath
            let candidate = URL(fileURLWithPath: cwd).appendingPathComponent(arg0).path
            raw = FileManager.default.isExecutableFile(atPath: candidate) ? candidate : arg0
        }
        // Prefer the real binary inside cursoradmin.app so Login Items can
        // associate the LaunchAgent with the bundle icon.
        return URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func printHelp() {
        print("""
        cursoradmin start
        cursoradmin stop
        cursoradmin reregister
        cursoradmin status
        cursoradmin fullstatus
        cursoradmin settings
        cursoradmin settings cursor:fillColor
        cursoradmin settings cursor:fillColor = "#8e8e8e99"
        cursoradmin help
        cursoradmin preset list | save <name> | apply <name> | delete <name> | active

        cursoradmin uninstall [--yes] [--keep-app]

        Settings keys: followSystemColors, overrideCustomizedFlag, forceRefresh, fillColor, outlineColor, outlineWidth, opacity, shape, scale.
        Shape: triangle (default), dot, or an absolute path to an SVG file. artwork or default resets to triangle.
        Scale: pointer size from 1.0 to 4.0 (default 1.0). default resets to 1.0.
        Uninstall: restores the system cursors, unregisters the background service, removes the CLI symlink, settings and log, and moves cursoradmin.app to the Trash. Asks first; --yes skips the question, --keep-app leaves the app in place.
        Write an empty value or "system" to follow System Settings.
        """)
    }
}
