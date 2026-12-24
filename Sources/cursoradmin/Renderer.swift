import AppKit
import CoreGraphics
import Foundation

struct RenderedCursor {
    var size: CGSize
    var hotspot: CGPoint
    var images: [CGImage]
}

enum CursorRenderer {
    /// 1x, 2x, 5x and 10x of the 24 pt box, matching Apple and Mousecape.
    static let scales = [1, 2, 5, 10]

    static func render(
        _ artwork: CursorArtwork,
        fill: RGBAColor,
        outline: RGBAColor,
        opacity: Double,
        outlineWidth: Double?,
        pointerScale: Double = 1
    ) -> RenderedCursor {
        let images = scales.map { scale in
            renderImage(
                artwork,
                pixels: Int(artwork.pointSize.width) * scale,
                fill: fill,
                outline: outline,
                opacity: opacity,
                outlineWidth: outlineWidth
            )
        }
        // Pointer size (settings key scale): register the same bitmaps at a
        // larger logical size, with the hotspot scaled by the same factor. The
        // global cursor scale (System Settings pointer size) is left alone.
        let factor = CGFloat(AppSettings.clampScale(pointerScale))
        return RenderedCursor(
            size: CGSize(width: artwork.pointSize.width * factor, height: artwork.pointSize.height * factor),
            hotspot: CGPoint(x: artwork.hotspot.x * factor, y: artwork.hotspot.y * factor),
            images: images
        )
    }

    static func writePreviewPNG(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw ArtworkError.parse("could not encode preview PNG")
        }
        try data.write(to: url)
    }

    private static func renderImage(
        _ artwork: CursorArtwork,
        pixels: Int,
        fill: RGBAColor,
        outline: RGBAColor,
        opacity: Double,
        outlineWidth: Double?
    ) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: pixels,
            height: pixels,
            bitsPerComponent: 8,
            bytesPerRow: pixels * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)

        // SVG user space is y-down; Core Graphics bitmaps are y-up.
        let scale = CGFloat(pixels) / artwork.viewBox.width
        context.translateBy(x: 0, y: CGFloat(pixels))
        context.scaleBy(x: scale, y: -scale)

        let fillColor = fill.cgColor(opacity: opacity)
        let outlineColor = outline.cgColor(opacity: opacity)

        context.setFillColor(fillColor)
        context.addPath(artwork.fill)
        context.fillPath()

        if artwork.strokeOutline && !(outlineWidth != nil && outlineWidth! > 0) {
            // Single-shape custom SVG with outlineWidth "artwork": a stroke of
            // about 1.2 pt, similar to the built-in outline.
            let svgStroke = 1.2 * (artwork.viewBox.width / artwork.pointSize.width)
            context.setStrokeColor(outlineColor)
            context.setLineWidth(svgStroke)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.addPath(artwork.fill)
            context.strokePath()
        } else if let outlineWidth, outlineWidth > 0 {
            // outlineWidth is in points of the 24 pt box.
            let svgStroke = CGFloat(outlineWidth) * (artwork.viewBox.width / artwork.pointSize.width)
            context.setStrokeColor(outlineColor)
            context.setLineWidth(svgStroke)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.addPath(artwork.fill)
            context.strokePath()
        } else {
            context.setFillColor(outlineColor)
            context.addPath(artwork.outline)
            context.fillPath(using: .evenOdd)
        }

        return context.makeImage()!
    }
}
