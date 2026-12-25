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
        outlineOpacity: Double = 1,
        mirror: Bool = false,
        pointerScale: Double = 1,
        shadow: CursorShadow = CursorShadow.current()
    ) -> RenderedCursor {
        // Pointer size (settings key scale): register the same bitmaps at a
        // larger logical size, with the hotspot scaled by the same factor. The
        // global cursor scale (System Settings pointer size) is left alone.
        let factor = CGFloat(AppSettings.clampScale(pointerScale))
        // Shadow padding in points of the unscaled cursor, so it scales with the pointer size.
        let pads = shadow.enabled ? shadow.padding() : (left: CGFloat(0), right: CGFloat(0), top: CGFloat(0), bottom: CGFloat(0))
        let images = scales.map { scale in
            renderImage(
                artwork,
                pixels: Int(artwork.pointSize.width) * scale,
                fill: fill,
                outline: outline,
                opacity: opacity,
                outlineWidth: outlineWidth,
                outlineOpacity: outlineOpacity,
                mirror: mirror,
                shadow: shadow,
                pads: pads,
                pixelScale: CGFloat(scale)
            )
        }
        return RenderedCursor(
            size: CGSize(
                width: (artwork.pointSize.width + pads.left + pads.right) * factor,
                height: (artwork.pointSize.height + pads.top + pads.bottom) * factor
            ),
            hotspot: CGPoint(
                x: ((mirror ? artwork.pointSize.width - artwork.hotspot.x : artwork.hotspot.x) + pads.left) * factor,
                y: (artwork.hotspot.y + pads.top) * factor
            ),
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
        outlineWidth: Double?,
        outlineOpacity: Double = 1,
        mirror: Bool = false,
        shadow: CursorShadow = CursorShadow(enabled: false),
        pads: (left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) = (0, 0, 0, 0),
        pixelScale: CGFloat = 1
    ) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let contentPixels = CGFloat(pixels)
        let width = Int((contentPixels + (pads.left + pads.right) * pixelScale).rounded())
        let height = Int((contentPixels * artwork.pointSize.height / artwork.pointSize.width + (pads.top + pads.bottom) * pixelScale).rounded())
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)

        // SVG user space is y-down; Core Graphics bitmaps are y-up.
        let scale = contentPixels / artwork.viewBox.width
        context.translateBy(x: pads.left * pixelScale, y: CGFloat(height) - pads.top * pixelScale)
        context.scaleBy(x: scale, y: -scale)

        // Mirror: flip the artwork paths horizontally in user space. The shadow is
        // drawn afterwards from these paths, so it still falls right and down.
        var flip = CGAffineTransform(translationX: artwork.viewBox.width, y: 0).scaledBy(x: -1, y: 1)
        let fillPath: CGPath = mirror ? (artwork.fill.copy(using: &flip) ?? artwork.fill) : artwork.fill
        let outlinePath: CGPath = mirror ? (artwork.outline.copy(using: &flip) ?? artwork.outline) : artwork.outline

        if shadow.enabled && shadow.opacity > 0 {
            context.saveGState()
            // Draw the silhouette once with a shadow, then draw the real cursor on top.
            // The shadow offset is in base space (y-up), so down is negative.
            // Core Graphics blur is about twice the Gaussian sigma.
            let away = CGFloat(max(width, height)) * 4 + 1000
            context.translateBy(x: -away / scale, y: 0)
            context.setShadow(
                offset: CGSize(width: shadow.offsetX * pixelScale + away, height: -shadow.offsetY * pixelScale),
                blur: 2 * shadow.sigma * pixelScale,
                color: shadow.color.cgColor(opacity: shadow.opacity)
            )
            // Draw the silhouette far outside the bitmap so only its shadow lands
            // inside. Otherwise the opaque black silhouette stays under the cursor
            // and hides the pointer Opacity setting. The shadow offset is in base
            // space, so it is shifted by the same amount.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(fillPath)
            context.fillPath()
            context.addPath(outlinePath)
            context.fillPath(using: .evenOdd)
            if let outlineWidth, outlineWidth > 0 {
                context.setStrokeColor(CGColor(gray: 0, alpha: 1))
                context.setLineWidth(CGFloat(outlineWidth) * (artwork.viewBox.width / artwork.pointSize.width))
                context.addPath(fillPath)
                context.strokePath()
            } else if artwork.strokeOutline {
                context.setStrokeColor(CGColor(gray: 0, alpha: 1))
                context.setLineWidth(1.2 * (artwork.viewBox.width / artwork.pointSize.width))
                context.addPath(fillPath)
                context.strokePath()
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }

        let fillColor = fill.cgColor(opacity: opacity)
        let outlineColor = outline.cgColor(opacity: opacity * min(1, max(0, outlineOpacity)))

        context.setFillColor(fillColor)
        context.addPath(fillPath)
        context.fillPath()

        if artwork.strokeOutline && !(outlineWidth != nil && outlineWidth! > 0) {
            // Single-shape custom SVG with outlineWidth "artwork": a stroke of
            // about 1.2 pt, similar to the built-in outline.
            let svgStroke = 1.2 * (artwork.viewBox.width / artwork.pointSize.width)
            context.setStrokeColor(outlineColor)
            context.setLineWidth(svgStroke)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.addPath(fillPath)
            context.strokePath()
        } else if let outlineWidth, outlineWidth > 0 {
            // outlineWidth is in points of the 24 pt box.
            let svgStroke = CGFloat(outlineWidth) * (artwork.viewBox.width / artwork.pointSize.width)
            context.setStrokeColor(outlineColor)
            context.setLineWidth(svgStroke)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.addPath(fillPath)
            context.strokePath()
        } else {
            context.setFillColor(outlineColor)
            context.addPath(outlinePath)
            context.fillPath(using: .evenOdd)
        }

        return context.makeImage()!
    }
}

/// Cursor drop shadow, baked into the registered images like the system cursors.
struct CursorShadow {
    var enabled: Bool
    /// 0...1
    var opacity: Double = 0.42
    /// Gaussian sigma in points.
    var sigma: CGFloat = 0.6
    /// Points to the right.
    var offsetX: CGFloat = 0.2
    /// Points down.
    var offsetY: CGFloat = 0.4
    /// Shadow color; opacity still sets the alpha.
    var color: RGBAColor = .black

    static func current() -> CursorShadow {
        let settings = SettingsStore.load()
        return CursorShadow(
            enabled: settings.shadow,
            opacity: settings.shadowOpacity,
            sigma: CGFloat(settings.shadowBlur),
            offsetX: CGFloat(settings.shadowOffsetX),
            offsetY: CGFloat(settings.shadowOffsetY),
            color: settings.shadowColor ?? .black
        )
    }

    /// Space around the cursor for the shadow: about 3 sigma plus the offset on each side.
    func padding() -> (left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        let reach = 3 * max(sigma, 0)
        return (
            left: max(0, reach - offsetX),
            right: max(0, reach + offsetX),
            top: max(0, reach - offsetY),
            bottom: max(0, reach + offsetY)
        )
    }
}
