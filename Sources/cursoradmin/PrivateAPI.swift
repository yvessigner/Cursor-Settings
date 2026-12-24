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
