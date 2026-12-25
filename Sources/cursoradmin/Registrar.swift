import AppKit
import CoreGraphics
import Foundation

struct CursorSnapshot {
    var name: String
    var size: CGSize
    var hotspot: CGPoint
    var frameCount: UInt
    var frameDuration: CGFloat
    var images: [CGImage]
}

struct RegistrationCheck {
    var name: String
    var registered: Bool
    var verified: Bool
    var detail: String
}

enum RegistrarError: Error, CustomStringConvertible {
    case artwork(String)
    case register(String, Int32)

    var description: String {
        switch self {
        case .artwork(let message): return message
        case .register(let name, let code): return "register \(name) failed with CGError \(code)"
        }
    }
}

enum CursorRegistrar {
    static func currentScale() -> Float {
        var scale: Float = 1
        let err = CGSGetCursorScale(CGSMainConnectionID(), &scale)
        if err != .success || !(scale > 0) { return 1 }
        return scale
    }

    static func copyCursor(_ name: String) -> CursorSnapshot? {
        var size = CGSize.zero
        var hotspot = CGPoint.zero
        var frameCount: UInt = 0
        var frameDuration: CGFloat = 0
        var imagesRef: Unmanaged<CFArray>?
        let err = name.withCString { pointer in
            CGSCopyRegisteredCursorImages(
                CGSMainConnectionID(),
                UnsafeMutablePointer(mutating: pointer),
                &size,
                &hotspot,
                &frameCount,
                &frameDuration,
                &imagesRef
            )
        }
        guard err == .success, let array = imagesRef?.takeRetainedValue() else { return nil }
        var images: [CGImage] = []
        let count = CFArrayGetCount(array)
        for index in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(array, index) else { continue }
            images.append(unsafeBitCast(raw, to: CGImage.self))
        }
        return CursorSnapshot(
            name: name,
            size: size,
            hotspot: hotspot,
            frameCount: frameCount,
            frameDuration: frameDuration,
            images: images
        )
    }

    static func backupIfNeeded() {
        let url = backupURL()
        var payload: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            // Older backups lack the names of cursor types added later. Add those
            // names while they still show the system images (before the first apply).
            payload = NSDictionary(contentsOf: url) as? [String: Any] ?? [:]
            let missing = CursorType.allNames.filter { payload[$0] == nil }
            if missing.isEmpty { return }
            for name in missing {
                guard let snapshot = copyCursor(name) else { continue }
                payload[name] = encode(snapshot)
            }
            (payload as NSDictionary).write(to: url, atomically: true)
            return
        }
        for name in CursorType.allNames {
            guard let snapshot = copyCursor(name) else { continue }
            payload[name] = encode(snapshot)
        }
        (payload as NSDictionary).write(to: url, atomically: true)
    }

    static func applyCurrentAppearance() throws -> [RegistrationCheck] {
        backupIfNeeded()
        let settings = SettingsStore.load()
        let appearance = AppearanceResolver.resolve()

        var checks: [RegistrationCheck] = []
        let assigned = Set(settings.cursorAssignments.keys)
        for type in CursorType.all {
            let assignment = settings.assignment(for: type)
            guard assignment != "system", let cursor = render(assignment: assignment, type: type, appearance: appearance) else {
                // System default: put back the original images for this type, but only
                // if we replaced it earlier. Doing this on every apply re-registered and
                // removed the crosshair (and the hands) each time, which switched the
                // cursor shown on screen to the crosshair.
                if restoredSystemTypes.insert(type.id).inserted || assigned.contains(type.id) || lastAppliedSystem[type.id] == false {
                    restoreNames(type.names, deleteBackup: false)
                }
                lastAppliedSystem[type.id] = true
                continue
            }
            lastAppliedSystem[type.id] = false
            // Register the macOS 26 names first. The legacy Arrow and IBeam names
            // return success but are ignored until ArrowS and IBeamS are set, and
            // reading them back then returns the newer name's images.
            for name in type.names.sorted(by: { registrationRank($0) < registrationRank($1) }) {
                try register(name: name, cursor: cursor)
            }
            for name in type.names {
                checks.append(verify(name: name, size: cursor.size, hotspot: cursor.hotspot, expectedImages: cursor.images))
            }
        }
        writeStatus(checks: checks, appearance: appearance)
        return checks
    }

    /// Types already put back to the system default since the daemon started.
    private static var restoredSystemTypes = Set<String>()
    /// Whether each type was left at the system default on the previous apply.
    private static var lastAppliedSystem: [String: Bool] = [:]

    /// macOS 26 names (ArrowS, IBeamS, cursor.26) go first; see applyCurrentAppearance.
    private static func registrationRank(_ name: String) -> Int {
        if name.hasSuffix("S") || name == CursorName.cursor26 { return 0 }
        return 1
    }

    /// Renders the image for an assignment, or nil for "system".
    static func render(assignment: String, type: CursorType, appearance: ResolvedAppearance) -> RenderedCursor? {
        let artwork: CursorArtwork
        switch assignment {
        case "system":
            return nil
        case "beam":
            guard let beam = try? ArtworkLoader.loadBeam() else { return nil }
            artwork = beam
        case "dot":
            artwork = ArtworkLoader.dot()
        case "classic":
            artwork = ArtworkLoader.classicArrow()
        case "triangle":
            guard let triangle = try? ArtworkLoader.loadPointer() else { return nil }
            artwork = triangle
        default:
            if assignment.hasPrefix("/"), let custom = try? ArtworkLoader.loadCustom(path: assignment) {
                artwork = custom
            } else if type.id == "ibeam", let beam = try? ArtworkLoader.loadBeam() {
                artwork = beam
            } else {
                guard let triangle = try? ArtworkLoader.loadPointer() else { return nil }
                artwork = triangle
            }
        }
        return CursorRenderer.render(
            artwork,
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth,
            outlineOpacity: appearance.outlineOpacity,
            mirror: appearance.mirror,
            pointerScale: appearance.scale
        )
    }

    /// Restores the given system cursor names from the backup, then removes
    /// the registrations so the system images show again.
    private static func restoreNames(_ names: [String], deleteBackup: Bool) {
        let backup = NSDictionary(contentsOf: backupURL()) as? [String: Any] ?? [:]
        for name in names {
            if let encoded = backup[name] as? [String: Any], let snapshot = decode(encoded, name: name) {
                _ = registerImages(
                    name: name,
                    size: snapshot.size,
                    hotspot: snapshot.hotspot,
                    frameCount: max(snapshot.frameCount, 1),
                    frameDuration: snapshot.frameDuration,
                    images: snapshot.images,
                    instantly: false
                )
            }
            _ = name.withCString { pointer in
                CGSRemoveRegisteredCursor(CGSMainConnectionID(), UnsafeMutablePointer(mutating: pointer), false)
            }
        }
        if deleteBackup {
            try? FileManager.default.removeItem(at: backupURL())
        }
    }

    static func restore() {
        restoreNames(CursorType.allNames, deleteBackup: true)
        _ = CoreCursorUnregisterAll(CGSMainConnectionID())
        for cursorID: Int32 in 0..<45 {
            _ = CoreCursorSet(CGSMainConnectionID(), cursorID)
        }
        try? FileManager.default.removeItem(at: statusURL())
    }

    static func verifyExpected() -> [RegistrationCheck] {
        let settings = SettingsStore.load()
        let appearance = AppearanceResolver.resolve()
        var checks: [RegistrationCheck] = []
        for type in CursorType.all {
            let assignment = settings.assignment(for: type)
            guard let cursor = render(assignment: assignment, type: type, appearance: appearance) else { continue }
            for name in type.names {
                // Compare against exactly what applyCurrentAppearance registers,
                // including the shadow padding in size, hotspot and image pixels.
                checks.append(verify(name: name, size: cursor.size, hotspot: cursor.hotspot, expectedImages: cursor.images))
            }
        }
        return checks
    }

    static func lastStatus() -> [String: Any]? {
        NSDictionary(contentsOf: statusURL()) as? [String: Any]
    }

    private static func register(name: String, cursor: RenderedCursor) throws {
        let err = registerImages(
            name: name,
            size: cursor.size,
            hotspot: cursor.hotspot,
            frameCount: 1,
            frameDuration: 0,
            images: cursor.images
        )
        if err != .success {
            throw RegistrarError.register(name, err.rawValue)
        }
    }

    @discardableResult
    private static func registerImages(
        name: String,
        size: CGSize,
        hotspot: CGPoint,
        frameCount: UInt,
        frameDuration: CGFloat,
        images: [CGImage],
        instantly: Bool = true
    ) -> CGError {
        var seed: Int32 = 0
        return name.withCString { pointer in
            CGSRegisterCursorWithImages(
                CGSMainConnectionID(),
                UnsafeMutablePointer(mutating: pointer),
                true,
                instantly,
                size,
                hotspot,
                frameCount,
                frameDuration,
                images as CFArray,
                &seed
            )
        }
    }

    private static func verify(
        name: String,
        size: CGSize,
        hotspot: CGPoint,
        expectedImages: [CGImage]? = nil
    ) -> RegistrationCheck {
        guard let snapshot = copyCursor(name) else {
            return RegistrationCheck(name: name, registered: false, verified: false, detail: "mismatch: read-back failed")
        }
        let sizeOK = abs(snapshot.size.width - size.width) < 0.5 && abs(snapshot.size.height - size.height) < 0.5
        let hotOK = abs(snapshot.hotspot.x - hotspot.x) < 0.5 && abs(snapshot.hotspot.y - hotspot.y) < 0.5
        let framesOK = snapshot.frameCount == 1
        var imagesOK = snapshot.images.count >= 1
        if let expectedImages {
            imagesOK = snapshot.images.count == expectedImages.count
            if imagesOK {
                for (got, want) in zip(snapshot.images, expectedImages) {
                    if got.width != want.width || got.height != want.height {
                        imagesOK = false
                        break
                    }
                }
            }
        } else if let first = snapshot.images.first {
            imagesOK = first.width == Int(size.width) || snapshot.images.contains(where: { $0.width == Int(size.width) * 2 })
        }
        let verified = sizeOK && hotOK && framesOK && imagesOK
        var problems: [String] = []
        if !sizeOK { problems.append("size") }
        if !hotOK { problems.append("hotspot") }
        if !framesOK { problems.append("frames") }
        if !imagesOK { problems.append("images") }
        let detail = (problems.isEmpty ? "" : "mismatch: " + problems.joined(separator: "+") + "; ") + "size=\(fmt(snapshot.size.width))x\(fmt(snapshot.size.height)) hotspot=\(fmt(snapshot.hotspot.x)),\(fmt(snapshot.hotspot.y)) frames=\(snapshot.frameCount) images=\(snapshot.images.map { "\($0.width)x\($0.height)" }.joined(separator: ","))"
        return RegistrationCheck(name: name, registered: true, verified: verified, detail: detail)
    }

    private static func encode(_ snapshot: CursorSnapshot) -> [String: Any] {
        let pngs: [Data] = snapshot.images.compactMap { image in
            let rep = NSBitmapImageRep(cgImage: image)
            return rep.representation(using: .png, properties: [:])
        }
        return [
            "width": snapshot.size.width,
            "height": snapshot.size.height,
            "hotX": snapshot.hotspot.x,
            "hotY": snapshot.hotspot.y,
            "frameCount": snapshot.frameCount,
            "frameDuration": snapshot.frameDuration,
            "images": pngs
        ]
    }

    private static func decode(_ dict: [String: Any], name: String) -> CursorSnapshot? {
        guard
            let width = number(dict["width"]),
            let height = number(dict["height"]),
            let hotX = number(dict["hotX"]),
            let hotY = number(dict["hotY"]),
            let pngs = dict["images"] as? [Data]
        else { return nil }
        let images: [CGImage] = pngs.compactMap { data in
            guard let rep = NSBitmapImageRep(data: data) else { return nil }
            return rep.cgImage
        }
        guard !images.isEmpty else { return nil }
        return CursorSnapshot(
            name: name,
            size: CGSize(width: width, height: height),
            hotspot: CGPoint(x: hotX, y: hotY),
            frameCount: UInt(number(dict["frameCount"]) ?? 1),
            frameDuration: CGFloat(number(dict["frameDuration"]) ?? 0),
            images: images
        )
    }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let d = value as? Double { return d }
        return nil
    }

    private static func writeStatus(checks: [RegistrationCheck], appearance: ResolvedAppearance) {
        var payload: [String: Any] = [
            "updated": ISO8601DateFormatter().string(from: Date()),
            "fill": appearance.fill.hexString,
            "outline": appearance.outline.hexString,
            "fillSource": appearance.fillSource,
            "outlineSource": appearance.outlineSource,
            "opacity": appearance.opacity,
            "scale": currentScale(),
            "systemReadable": appearance.system.readable
        ]
        if let width = appearance.outlineWidth {
            payload["outlineWidth"] = width
        }
        var results: [[String: Any]] = []
        for check in checks {
            results.append([
                "name": check.name,
                "registered": check.registered,
                "verified": check.verified,
                "detail": check.detail
            ])
        }
        payload["checks"] = results
        (payload as NSDictionary).write(to: statusURL(), atomically: true)
    }

    private static func backupURL() -> URL {
        SettingsStore.supportDirectory().appendingPathComponent("cursor-backup.plist")
    }

    private static func statusURL() -> URL {
        SettingsStore.supportDirectory().appendingPathComponent("last-apply.plist")
    }

    private static func fmt(_ value: CGFloat) -> String {
        String(format: "%g", value)
    }
}
