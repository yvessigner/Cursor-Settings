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
        if FileManager.default.fileExists(atPath: url.path) { return }
        var payload: [String: Any] = [:]
        for name in CursorName.all {
            guard let snapshot = copyCursor(name) else { continue }
            payload[name] = encode(snapshot)
        }
        (payload as NSDictionary).write(to: url, atomically: true)
    }

    static func applyCurrentAppearance() throws -> [RegistrationCheck] {
        backupIfNeeded()
        let appearance = AppearanceResolver.resolve()
        let pointerArt = ShapeResolver.resolve().artwork
        let beamArt = try ArtworkLoader.loadBeam()
        let pointer = CursorRenderer.render(
            pointerArt,
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth,
            pointerScale: appearance.scale
        )
        let beam = CursorRenderer.render(
            beamArt,
            fill: appearance.fill,
            outline: appearance.outline,
            opacity: appearance.opacity,
            outlineWidth: appearance.outlineWidth,
            pointerScale: appearance.scale
        )

        // Register the macOS 26 names first. The legacy Arrow and IBeam names
        // return success but are ignored until ArrowS and IBeamS are set, and
        // reading them back then returns the newer name's images.
        for name in [CursorName.arrowS, CursorName.arrow] {
            try register(name: name, cursor: pointer)
        }
        for name in [CursorName.iBeamS, CursorName.cursor26, CursorName.iBeam] {
            try register(name: name, cursor: beam)
        }
        var checks: [RegistrationCheck] = []
        for name in CursorName.pointerNames {
            checks.append(verify(name: name, size: pointer.size, hotspot: pointer.hotspot, expectedImages: pointer.images))
        }
        for name in CursorName.beamNames {
            checks.append(verify(name: name, size: beam.size, hotspot: beam.hotspot, expectedImages: beam.images))
        }
        writeStatus(checks: checks, appearance: appearance)
        return checks
    }

    static func restore() {
        let backup = NSDictionary(contentsOf: backupURL()) as? [String: Any] ?? [:]
        for name in CursorName.all {
            if let encoded = backup[name] as? [String: Any], let snapshot = decode(encoded, name: name) {
                _ = registerImages(
                    name: name,
                    size: snapshot.size,
                    hotspot: snapshot.hotspot,
                    frameCount: max(snapshot.frameCount, 1),
                    frameDuration: snapshot.frameDuration,
                    images: snapshot.images
                )
            }
            _ = name.withCString { pointer in
                CGSRemoveRegisteredCursor(CGSMainConnectionID(), UnsafeMutablePointer(mutating: pointer), false)
            }
        }
        _ = CoreCursorUnregisterAll(CGSMainConnectionID())
        for cursorID: Int32 in 0..<45 {
            _ = CoreCursorSet(CGSMainConnectionID(), cursorID)
        }
        try? FileManager.default.removeItem(at: backupURL())
        try? FileManager.default.removeItem(at: statusURL())
    }

    static func verifyExpected() -> [RegistrationCheck] {
        let appearance = AppearanceResolver.resolve()
        _ = appearance
        var checks: [RegistrationCheck] = []
        // The triangle's hotspot is (0, 0); dot, Lapsus and custom shapes can differ.
        let factor = CGFloat(AppSettings.clampScale(SettingsStore.load().scale))
        let base = ShapeResolver.resolve().artwork.hotspot
        let pointerHotspot = CGPoint(x: base.x * factor, y: base.y * factor)
        let pointerSize = CGSize(width: ArtworkLoader.pointerPointSize.width * factor, height: ArtworkLoader.pointerPointSize.height * factor)
        let beamSize = CGSize(width: ArtworkLoader.beamPointSize.width * factor, height: ArtworkLoader.beamPointSize.height * factor)
        for name in CursorName.pointerNames {
            checks.append(verify(name: name, size: pointerSize, hotspot: pointerHotspot))
        }
        for name in CursorName.beamNames {
            checks.append(verify(name: name, size: beamSize, hotspot: CGPoint(x: 12 * factor, y: 12 * factor)))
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
        images: [CGImage]
    ) -> CGError {
        var seed: Int32 = 0
        return name.withCString { pointer in
            CGSRegisterCursorWithImages(
                CGSMainConnectionID(),
                UnsafeMutablePointer(mutating: pointer),
                true,
                true,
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
            return RegistrationCheck(name: name, registered: false, verified: false, detail: "read-back failed")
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
        let detail = "size=\(fmt(snapshot.size.width))x\(fmt(snapshot.size.height)) hotspot=\(fmt(snapshot.hotspot.x)),\(fmt(snapshot.hotspot.y)) frames=\(snapshot.frameCount) images=\(snapshot.images.map { "\($0.width)x\($0.height)" }.joined(separator: ","))"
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
