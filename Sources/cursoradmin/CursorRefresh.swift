import ApplicationServices
import CoreGraphics
import Foundation

/// Forces the window server to redraw the cursor that is on screen.
///
/// Registering new cursor images updates what the window server will hand out
/// the next time an app sets the cursor, but the cursor currently displayed
/// keeps its old image until some app sets a cursor again (for example when
/// the pointer crosses into another window). After each successful reapply the
/// daemon asks the window server to set the cursor again without changing
/// which cursor is shown or where the pointer is.
///
/// Fallback chain:
/// 1. Scale nudge (private CGSSetCursorScale, loaded with dlsym): set the
///    cursor scale a hair higher and straight back. MaCursor uses the same
///    trick to make macOS 26 pick up newly registered cursors. The cursor is
///    rebuilt from the registered images, no matter which cursor is showing,
///    and the pointer does not move. Skipped when no symbol is found.
/// 2. Mouse nudge: a synthetic mouseMoved event at the pointer's current
///    location with zero delta. The window under the pointer then sets its
///    cursor again, as it does when the pointer moves. Posting synthetic
///    events can need Accessibility / event-posting permission; that is
///    checked first and reported, never requested with a prompt.
enum CursorRefresh {
    static let scaleBump: Float = 0.01

    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias GetScaleFn = @convention(c) (Int32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetScaleFn = @convention(c) (Int32, Float) -> Int32
    private typealias CurrentSeedFn = @convention(c) () -> Int32

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) // RTLD_DEFAULT
    }

    private static let mainConnection: MainConnectionFn? = symbol("CGSMainConnectionID").map {
        unsafeBitCast($0, to: MainConnectionFn.self)
    }
    private static let getCursorScale: GetScaleFn? = symbol("CGSGetCursorScale").map {
        unsafeBitCast($0, to: GetScaleFn.self)
    }
    private static let setCursorScale: SetScaleFn? = symbol("CGSSetCursorScale").map {
        unsafeBitCast($0, to: SetScaleFn.self)
    }
    private static let currentCursorSeed: CurrentSeedFn? = symbol("CGSCurrentCursorSeed").map {
        unsafeBitCast($0, to: CurrentSeedFn.self)
    }

    static var scaleSymbolsAvailable: Bool {
        mainConnection != nil && getCursorScale != nil && setCursorScale != nil
    }

    private static var statusURL: URL {
        SettingsStore.supportDirectory().appendingPathComponent("last-refresh.plist")
    }

    private static func seedDescription() -> String {
        guard let currentCursorSeed else { return "unavailable" }
        return String(currentCursorSeed())
    }

    /// Runs the refresh if forceRefresh is yes. Returns a short summary for the log.
    @discardableResult
    static func refreshAfterApply(reason: String) -> String {
        var report: [String: Any] = [
            "updated": ISO8601DateFormatter().string(from: Date()),
            "reason": reason,
            "scaleSymbols": scaleSymbolsAvailable ? "found" : "missing"
        ]
        guard SettingsStore.load().forceRefresh else {
            report["method"] = "none"
            report["success"] = "skipped"
            report["detail"] = "forceRefresh = no"
            save(report)
            return "refresh skipped (forceRefresh = no)"
        }

        let seedBefore = currentCursorSeed?()
        report["seedBefore"] = seedDescription()
        var attempts: [String] = []
        var method = "none"
        var success = false

        // 1. Scale nudge.
        if let nudge = scaleNudge() {
            attempts.append(nudge.detail)
            if nudge.ok {
                method = "scaleNudge"
                success = true
                // If the cursor seed did not change, the window server may not
                // have rebuilt the cursor; try the mouse nudge as well.
                if let seedBefore, let currentCursorSeed, currentCursorSeed() == seedBefore {
                    attempts.append("cursor seed unchanged after scaleNudge")
                    success = false
                    method = "none"
                }
            }
        } else {
            attempts.append("scaleNudge: CGSSetCursorScale not found")
        }

        // 2. Mouse nudge.
        let scaleOK = success || method == "scaleNudge" || attempts.contains("cursor seed unchanged after scaleNudge");
        if !success {
            let nudge = mouseNudge()
            attempts.append(nudge.detail)
            report["eventPostingAccess"] = nudge.access
            if nudge.ok {
                method = scaleOK ? "scaleNudge+mouseNudge" : "mouseNudge"
                success = true
            } else if scaleOK {
                // The scale nudge itself succeeded; only the extra attempt did not.
                method = "scaleNudge"
                success = true
            }
        } else {
            report["eventPostingAccess"] = eventPostingAccessDescription()
        }

        report["seedAfter"] = seedDescription()
        report["method"] = method
        report["success"] = success ? "yes" : "no"
        report["detail"] = attempts.joined(separator: "; ")
        save(report)
        return "refresh " + (success ? "ok" : "failed") + " via " + method + ": " + attempts.joined(separator: "; ")
    }

    private static func scaleNudge() -> (ok: Bool, detail: String)? {
        guard let mainConnection, let getCursorScale, let setCursorScale else { return nil }
        let cid = mainConnection()
        var scale: Float = 0
        let getErr = getCursorScale(cid, &scale)
        guard getErr == 0, scale > 0, scale.isFinite else {
            return (false, "scaleNudge: CGSGetCursorScale failed (\(getErr), scale \(scale))")
        }
        // Stay within the range System Settings allows (1.0 ... 4.0).
        let bumped = scale + scaleBump <= 4.0 ? scale + scaleBump : scale - scaleBump
        let upErr = setCursorScale(cid, bumped)
        let downErr = setCursorScale(cid, scale)
        var after: Float = 0
        _ = getCursorScale(cid, &after)
        let ok = upErr == 0 && downErr == 0 && abs(after - scale) < 0.0005
        var detail = "scaleNudge: \(fmt(scale)) -> \(fmt(bumped)) -> \(fmt(scale)), errors \(upErr)/\(downErr), now \(fmt(after))"
        if !ok { detail += " (failed)" }
        return (ok, detail)
    }

    private static func eventPostingAccessDescription() -> String {
        CGPreflightPostEventAccess() ? "yes" : "no"
    }

    private static func mouseNudge() -> (ok: Bool, detail: String, access: String) {
        let access = eventPostingAccessDescription()
        let trusted = AXIsProcessTrusted()
        guard access == "yes" || trusted else {
            return (false, "mouseNudge: skipped, no permission to post events (Accessibility not granted)", access)
        }
        guard let location = CGEvent(source: nil)?.location else {
            return (false, "mouseNudge: could not read the pointer location", access)
        }
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: location,
            mouseButton: .left
        ) else {
            return (false, "mouseNudge: could not create the event", access)
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: 0)
        event.setIntegerValueField(.mouseEventDeltaY, value: 0)
        event.post(tap: .cghidEventTap)
        return (true, "mouseNudge: posted mouseMoved at \(fmt(location.x)),\(fmt(location.y))", access)
    }

    private static func save(_ report: [String: Any]) {
        (report as NSDictionary).write(to: statusURL, atomically: true)
    }

    /// Lines for cursoradmin fullstatus. The daemon's saved report is shown,
    /// because the refresh runs inside the daemon.
    static func fullStatusLines() -> [String] {
        var lines: [String] = []
        let settings = SettingsStore.load()
        lines.append("cursoradmin:forceRefresh = \(settings.forceRefresh ? "yes" : "no")")
        lines.append("cursoradmin:refresh:scaleSymbols = \"\(scaleSymbolsAvailable ? "found" : "missing")\"")
        if let report = NSDictionary(contentsOf: statusURL) as? [String: Any] {
            for key in ["updated", "reason", "method", "success", "detail", "scaleSymbols", "eventPostingAccess", "seedBefore", "seedAfter"] {
                if let value = report[key] {
                    lines.append("cursoradmin:refresh:\(key) = \"\(value)\"")
                }
            }
        } else {
            lines.append("cursoradmin:refresh = \"no daemon report yet\"")
        }
        return lines
    }

    private static func fmt(_ value: Float) -> String { String(format: "%g", value) }
    private static func fmt(_ value: CGFloat) -> String { String(format: "%g", Double(value)) }
}
