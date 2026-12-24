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
        CursorType(id: "crosshair", title: "Crosshair", names: ["com.apple.cursor.7"], defaultAssignment: "system"),
    ]

    /// Every system name any type can replace.
    static let allNames: [String] = all.flatMap { $0.names }

    static func named(_ id: String) -> CursorType? { all.first { $0.id == id } }
}
