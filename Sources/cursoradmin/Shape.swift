import CoreGraphics
import Foundation

/// The pointer shape chosen with "cursor:shape".
/// Built-ins: triangle (the Magnes artwork, default), lapsus (the Lapsus
/// "centered" variant of the same arrow), dot (an iPadOS-style circle).
/// Anything else is an absolute path to an SVG file.
struct ResolvedShape {
    /// The stored setting.
    var requested: String
    /// The shape actually drawn: triangle, lapsus, dot, or the custom path.
    var effective: String
    /// builtin, custom or fallback.
    var source: String
    var error: String?
    var artwork: CursorArtwork
}

enum ShapeResolver {
    static let builtins = ["triangle", "lapsus", "dot"]
    private static var lastLoggedError: String?

    static func resolve(settings: AppSettings = SettingsStore.load()) -> ResolvedShape {
        let requested = settings.shape.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = requested.lowercased()
        do {
            if requested.isEmpty || lowered == "triangle" || lowered == "default" || lowered == "artwork" {
                return ResolvedShape(requested: requested.isEmpty ? "triangle" : requested, effective: "triangle",
                                     source: "builtin", error: nil, artwork: try ArtworkLoader.loadPointer())
            }
            if lowered == "lapsus" {
                return ResolvedShape(requested: requested, effective: "lapsus", source: "builtin", error: nil,
                                     artwork: try ArtworkLoader.loadLapsus())
            }
            if lowered == "dot" {
                return ResolvedShape(requested: requested, effective: "dot", source: "builtin", error: nil,
                                     artwork: ArtworkLoader.dot())
            }
            guard requested.hasPrefix("/") else {
                throw ArtworkError.parse("shape must be triangle, lapsus, dot, or an absolute path to an SVG file")
            }
            let artwork = try ArtworkLoader.loadCustom(path: requested)
            return ResolvedShape(requested: requested, effective: requested, source: "custom", error: nil, artwork: artwork)
        } catch {
            let message = "shape \"\(requested)\": \(error); using triangle"
            logOnce(message)
            let fallback = (try? ArtworkLoader.loadPointer()) ?? ArtworkLoader.dot()
            return ResolvedShape(requested: requested, effective: "triangle", source: "fallback", error: message, artwork: fallback)
        }
    }

    /// Lines for "cursoradmin fullstatus".
    static func fullStatusLines() -> [String] {
        let shape = resolve()
        var lines = [
            "cursoradmin:shape = \"\(escape(shape.requested))\"",
            "cursoradmin:shapeSource = \"\(shape.source)\""
        ]
        if shape.source == "fallback" {
            lines.append("cursoradmin:shapeEffective = \"\(shape.effective)\"")
        }
        if let error = shape.error {
            lines.append("cursoradmin:shapeError = \"\(escape(error))\"")
        }
        return lines
    }

    private static func logOnce(_ message: String) {
        guard message != lastLoggedError else { return }
        lastLoggedError = message
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
        var info = stat()
        if fstat(STDERR_FILENO, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG {
            return
        }
        if let handle = try? FileHandle(forWritingTo: LaunchAgent.logURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        }
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

extension ArtworkLoader {
    /// Lapsus assets/cursoroutline_center.svg: the same arrow as cursoroutline.svg,
    /// moved by (+24, +7.485) in the 160-unit viewBox. The hotspot moves with the
    /// tip, so clicks land on the tip as with the triangle.
    static func loadLapsus() throws -> CursorArtwork {
        let svg = try loadSVG(named: "lapsus")
        let paths = try SVGDocument.parse(svg)
        guard paths.count >= 2 else {
            throw ArtworkError.parse("lapsus.svg needs a fill path and an outline path")
        }
        let unit = pointerPointSize.width / 160
        return CursorArtwork(
            fill: paths[0],
            outline: paths[1],
            viewBox: CGSize(width: 160, height: 160),
            pointSize: pointerPointSize,
            hotspot: CGPoint(x: 24 * unit, y: 7.485 * unit)
        )
    }

    /// iPadOS-style filled circle with a ring outline, centered, hotspot at the center.
    /// The outer diameter (about 19 pt of the 24 pt box) is close to the triangle's size.
    static func dot() -> CursorArtwork {
        let fill = CGMutablePath()
        fill.addEllipse(in: CGRect(x: 24, y: 24, width: 112, height: 112))
        let outline = CGMutablePath()
        outline.addEllipse(in: CGRect(x: 16, y: 16, width: 128, height: 128))
        outline.addEllipse(in: CGRect(x: 24, y: 24, width: 112, height: 112))
        return CursorArtwork(
            fill: fill,
            outline: outline,
            viewBox: CGSize(width: 160, height: 160),
            pointSize: pointerPointSize,
            hotspot: CGPoint(x: pointerPointSize.width / 2, y: pointerPointSize.height / 2)
        )
    }

    /// A user SVG. Colors are ignored; fill and outline come from cursoradmin.
    /// Two or more shapes: the first is the fill, the rest are the outline
    /// (like the built-in artwork), unless the first shape is unfilled and
    /// stroked, in which case every shape is drawn as a filled silhouette with
    /// a stroke of the outline color. One shape: same silhouette treatment.
    /// The SVG is fitted into the 24 pt box, keeping its aspect ratio and centered.
    static func loadCustom(path: String) throws -> CursorArtwork {
        guard FileManager.default.fileExists(atPath: path) else {
            throw ArtworkError.parse("file not found: \(path)")
        }
        let svg: String
        do {
            svg = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw ArtworkError.parse("cannot read \(path): \(error.localizedDescription)")
        }
        let shapes = try SVGDocument.parseShapes(svg)
        var box = SVGDocument.viewBox(of: svg)
        if box == nil {
            var union = CGRect.null
            for shape in shapes { union = union.union(shape.path.boundingBoxOfPath) }
            guard !union.isNull, union.width > 0 || union.height > 0 else {
                throw ArtworkError.parse("SVG has no usable size")
            }
            let side = max(union.width, union.height)
            box = CGRect(x: union.midX - side / 2, y: union.midY - side / 2, width: side, height: side)
        }
        guard let viewBox = box else {
            throw ArtworkError.parse("SVG has no viewBox")
        }

        // A square viewBox is used as is. A non-square one is fitted into a square
        // box, keeping its aspect ratio and centered.
        let side = max(viewBox.width, viewBox.height)
        var transform = CGAffineTransform.identity
        if viewBox.width != viewBox.height {
            let fit: CGFloat = 1
            let offsetX = (side - viewBox.width * fit) / 2
            let offsetY = (side - viewBox.height * fit) / 2
            transform = CGAffineTransform(translationX: offsetX, y: offsetY)
                .scaledBy(x: fit, y: fit)
                .translatedBy(x: -viewBox.origin.x, y: -viewBox.origin.y)
        } else if viewBox.origin != .zero {
            transform = CGAffineTransform(translationX: -viewBox.origin.x, y: -viewBox.origin.y)
        }

        func transformed(_ p: CGPath) -> CGPath {
            var t = transform
            return p.copy(using: &t) ?? p
        }

        let first = shapes[0]
        let silhouette = shapes.count == 1 || (first.fillNone == true && first.stroked == true)
        let fill = CGMutablePath()
        let outline = CGMutablePath()
        if silhouette {
            for shape in shapes { fill.addPath(shape.path) }
        } else {
            fill.addPath(first.path)
            for shape in shapes.dropFirst() { outline.addPath(shape.path) }
        }

        let unit = pointerPointSize.width / side
        // Hotspot: top-left of the viewBox unless the root <svg> has data-hotspot="x,y".
        let hotspotUser = SVGDocument.dataHotspot(of: svg) ?? viewBox.origin
        let mapped = hotspotUser.applying(transform)
        let hotspot = CGPoint(x: mapped.x * unit, y: mapped.y * unit)

        var artwork = CursorArtwork(
            fill: transformed(fill),
            outline: transformed(outline),
            viewBox: CGSize(width: side, height: side),
            pointSize: pointerPointSize,
            hotspot: hotspot
        )
        artwork.strokeOutline = silhouette
        return artwork
    }
}
