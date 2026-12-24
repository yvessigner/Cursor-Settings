import AppKit
import CoreGraphics
import Foundation

enum IconMaker {
    /// Pixel sizes required by iconutil, covering 16 through 1024 at 1x and 2x.
    static let entries: [(name: String, pixels: Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]

    static func writeIconset(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let artwork = try ArtworkLoader.loadPointer()
        for entry in entries {
            let image = render(artwork: artwork, pixels: entry.pixels)
            try CursorRenderer.writePreviewPNG(image, to: directory.appendingPathComponent(entry.name))
        }
    }

    static func render(artwork: CursorArtwork, pixels: Int) -> CGImage {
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
        context.setShouldAntialias(true)
        context.interpolationQuality = .high

        let size = CGFloat(pixels)
        // macOS icon grid: the tile sits inside a small margin so the shadow can show.
        let margin = size * 0.08
        let tile = CGRect(x: margin, y: margin, width: size - margin * 2, height: size - margin * 2)
        let tilePath = squircle(in: tile)

        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -size * 0.012),
            blur: size * 0.045,
            color: CGColor(gray: 0, alpha: 0.28)
        )
        context.addPath(tilePath)
        context.setFillColor(CGColor(gray: 0.92, alpha: 1))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(tilePath)
        context.clip()
        let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1),
                CGColor(srgbRed: 0.90, green: 0.91, blue: 0.93, alpha: 1)
            ] as CFArray,
            locations: [0, 1]
        )!
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: tile.midX, y: tile.maxY),
            end: CGPoint(x: tile.midX, y: tile.minY),
            options: []
        )
        context.restoreGState()

        // Center the triangle in the tile. The SVG box has empty space around the arrow.
        let cursorBox = tile.insetBy(dx: tile.width * 0.18, dy: tile.height * 0.16)
        drawCursor(artwork, in: cursorBox, context: context)
        return context.makeImage()!
    }

    private static func drawCursor(_ artwork: CursorArtwork, in box: CGRect, context: CGContext) {
        context.saveGState()
        // Soft shadow under the cursor itself.
        context.setShadow(
            offset: CGSize(width: 0, height: -box.height * 0.015),
            blur: box.width * 0.04,
            color: CGColor(gray: 0, alpha: 0.22)
        )

        let bounds = artwork.fill.boundingBoxOfPath.union(artwork.outline.boundingBoxOfPath)
        let scale = min(box.width / bounds.width, box.height / bounds.height)
        let drawn = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let origin = CGPoint(
            x: box.midX - drawn.width / 2,
            y: box.midY - drawn.height / 2
        )

        // SVG is y-down. Flip into the cursor box, then place the artwork bounds.
        context.translateBy(x: origin.x, y: origin.y + drawn.height)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)

        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(artwork.fill)
        context.fillPath()

        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(artwork.outline)
        context.fillPath(using: .evenOdd)
        context.restoreGState()
    }

    /// Superellipse close to the macOS rounded-square icon shape.
    private static func squircle(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let steps = 96
        let n: CGFloat = 5
        let a = rect.width / 2
        let b = rect.height / 2
        let cx = rect.midX
        let cy = rect.midY
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
            let cosT = cos(t)
            let sinT = sin(t)
            let x = cx + a * copysign(pow(abs(cosT), 2 / n), cosT)
            let y = cy + b * copysign(pow(abs(sinT), 2 / n), sinT)
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        path.closeSubpath()
        return path
    }
}
