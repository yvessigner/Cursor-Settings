import CoreGraphics
import Foundation
import NotifyShim

typealias CGSConnectionID = Int32

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> CGSConnectionID

@_silgen_name("CGSRegisterCursorWithImages")
func CGSRegisterCursorWithImages(
    _ cid: CGSConnectionID,
    _ cursorName: UnsafeMutablePointer<CChar>,
    _ setGlobally: Bool,
    _ instantly: Bool,
    _ cursorSize: CGSize,
    _ hotspot: CGPoint,
    _ frameCount: UInt,
    _ frameDuration: CGFloat,
    _ imageArray: CFArray,
    _ seed: UnsafeMutablePointer<Int32>
) -> CGError

@_silgen_name("CGSCopyRegisteredCursorImages")
func CGSCopyRegisteredCursorImages(
    _ cid: CGSConnectionID,
    _ cursorName: UnsafeMutablePointer<CChar>,
    _ imageSize: UnsafeMutablePointer<CGSize>,
    _ hotSpot: UnsafeMutablePointer<CGPoint>,
    _ frameCount: UnsafeMutablePointer<UInt>,
    _ frameDuration: UnsafeMutablePointer<CGFloat>,
    _ imageArray: UnsafeMutablePointer<Unmanaged<CFArray>?>
) -> CGError

@_silgen_name("CGSRemoveRegisteredCursor")
func CGSRemoveRegisteredCursor(
    _ cid: CGSConnectionID,
    _ cursorName: UnsafeMutablePointer<CChar>,
    _ unknownFlag: Bool
) -> CGError

@_silgen_name("CGSGetCursorScale")
func CGSGetCursorScale(
    _ cid: CGSConnectionID,
    _ outScale: UnsafeMutablePointer<Float>
) -> CGError

@_silgen_name("CoreCursorUnregisterAll")
func CoreCursorUnregisterAll(_ cid: CGSConnectionID) -> CGError

@_silgen_name("CoreCursorSet")
func CoreCursorSet(_ cid: CGSConnectionID, _ cursorID: Int32) -> CGError


enum CursorName {
    static let arrow = "com.apple.coregraphics.Arrow"
    static let arrowS = "com.apple.coregraphics.ArrowS"
    static let iBeam = "com.apple.coregraphics.IBeam"
    static let iBeamS = "com.apple.coregraphics.IBeamS"
    static let cursor26 = "com.apple.cursor.26"

    static let pointerNames = [arrow, arrowS]
    static let beamNames = [iBeam, iBeamS, cursor26]
    static let all = pointerNames + beamNames
}

/// A system cursor type that can be assigned its own image.
struct CursorType {
    let id: String
    let title: String
    let names: [String]
    /// Assignment when nothing is saved: triangle, beam (the I-beam artwork) or system.
    let defaultAssignment: String

    static let all: [CursorType] = [
        CursorType(id: "arrow", title: "Arrow", names: CursorName.pointerNames, defaultAssignment: "triangle"),
        CursorType(id: "hand", title: "Pointing hand", names: ["com.apple.cursor.13"], defaultAssignment: "triangle"),
        CursorType(id: "ibeam", title: "I-beam", names: CursorName.beamNames, defaultAssignment: "beam"),
        CursorType(id: "openhand", title: "Open hand", names: ["com.apple.cursor.12"], defaultAssignment: "system"),
        CursorType(id: "closedhand", title: "Closed hand", names: ["com.apple.cursor.11"], defaultAssignment: "system"),
        CursorType(id: "crosshair", title: "Crosshair", names: ["com.apple.cursor.7", "com.apple.cursor.8"], defaultAssignment: "system"),
        CursorType(id: "notallowed", title: "Not allowed", names: ["com.apple.cursor.3", "com.apple.coregraphics.NotAllowed"], defaultAssignment: "system"),
        CursorType(id: "copy", title: "Drag copy", names: ["com.apple.cursor.5", "com.apple.coregraphics.Copy"], defaultAssignment: "system"),
        CursorType(id: "link", title: "Drag link", names: ["com.apple.cursor.2", "com.apple.coregraphics.Alias"], defaultAssignment: "system"),
        CursorType(id: "contextualmenu", title: "Contextual menu", names: ["com.apple.cursor.24", "com.apple.coregraphics.ArrowCtx"], defaultAssignment: "system"),
        CursorType(id: "poof", title: "Disappearing item", names: ["com.apple.cursor.25"], defaultAssignment: "system"),
        CursorType(id: "busy", title: "Busy", names: ["com.apple.cursor.4", "com.apple.coregraphics.Wait"], defaultAssignment: "system"),
        CursorType(id: "help", title: "Help", names: ["com.apple.cursor.40"], defaultAssignment: "system"),
        CursorType(id: "resizeleft", title: "Resize left", names: ["com.apple.cursor.17"], defaultAssignment: "system"),
        CursorType(id: "resizeright", title: "Resize right", names: ["com.apple.cursor.18"], defaultAssignment: "system"),
        CursorType(id: "resizeup", title: "Resize up", names: ["com.apple.cursor.21"], defaultAssignment: "system"),
        CursorType(id: "resizedown", title: "Resize down", names: ["com.apple.cursor.22"], defaultAssignment: "system"),
        CursorType(id: "resizeleftright", title: "Resize left/right", names: ["com.apple.cursor.19"], defaultAssignment: "system"),
        CursorType(id: "resizeupdown", title: "Resize up/down", names: ["com.apple.cursor.23"], defaultAssignment: "system"),
    ]

    /// Every system name any type can replace.
    static let allNames: [String] = all.flatMap { $0.names }

    static func named(_ id: String) -> CursorType? { all.first { $0.id == id } }
}
