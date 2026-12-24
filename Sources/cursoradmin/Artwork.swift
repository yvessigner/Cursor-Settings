import CoreGraphics
import Foundation

struct CursorArtwork {
    var fill: CGPath
    var outline: CGPath
    var viewBox: CGSize
    var pointSize: CGSize
    var hotspot: CGPoint
    /// Custom single-shape SVGs: draw the outline as a stroke of the outline
    /// color around the fill when outlineWidth is "artwork".
    var strokeOutline: Bool = false
}

enum ArtworkError: Error, CustomStringConvertible {
    case missingResource(String)
    case parse(String)

    var description: String {
        switch self {
        case .missingResource(let name):
            return "missing artwork resource \(name)"
        case .parse(let message):
            return message
        }
    }
}

enum ArtworkLoader {
    static let pointerPointSize = CGSize(width: 24, height: 24)
    static let beamPointSize = CGSize(width: 24, height: 24)

    static func loadPointer() throws -> CursorArtwork {
        let svg = try loadSVG(named: "cursoroutline")
        let paths = try SVGDocument.parse(svg)
        guard paths.count >= 2 else {
            throw ArtworkError.parse("cursoroutline.svg needs a fill path and an outline path")
        }
        return CursorArtwork(
            fill: paths[0],
            outline: paths[1],
            viewBox: CGSize(width: 160, height: 160),
            pointSize: pointerPointSize,
            hotspot: CGPoint(x: 0, y: 0)
        )
    }

    static func loadBeam() throws -> CursorArtwork {
        let svg = try loadSVG(named: "IBeam")
        let paths = try SVGDocument.parse(svg)
        guard paths.count >= 2 else {
            throw ArtworkError.parse("IBeam.svg needs a fill shape and an outline path")
        }
        return CursorArtwork(
            fill: paths[0],
            outline: paths[1],
            viewBox: CGSize(width: 160, height: 160),
            pointSize: beamPointSize,
            hotspot: CGPoint(x: 12, y: 12)
        )
    }

    private static func loadSVG(named name: String) throws -> String {
        let file = "\(name).svg"
        var candidates: [URL] = []
        if let url = Bundle.main.url(forResource: name, withExtension: "svg") {
            candidates.append(url)
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent(file))
        }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let macOS = executable.deletingLastPathComponent()
        candidates.append(macOS.appendingPathComponent("cursoradmin_cursoradmin.bundle").appendingPathComponent(file))
        candidates.append(macOS.deletingLastPathComponent().appendingPathComponent("Resources").appendingPathComponent(file))
        candidates.append(macOS.deletingLastPathComponent().appendingPathComponent("Resources/cursoradmin_cursoradmin.bundle").appendingPathComponent(file))
        candidates.append(macOS.appendingPathComponent(file))
        // Bundle.module is last: its generated accessor traps if the SPM bundle is missing.
        if let url = Bundle.module.url(forResource: name, withExtension: "svg") {
            candidates.append(url)
        }

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        throw ArtworkError.missingResource(file)
    }
}

struct SVGShape {
    var path: CGPath
    /// nil when the element does not say; otherwise whether fill is "none".
    var fillNone: Bool?
    /// nil when the element does not say; otherwise whether a stroke is set.
    var stroked: Bool?
}

enum SVGDocument {
    static func parse(_ svg: String) throws -> [CGPath] {
        try parseShapes(svg).map(\.path)
    }

    /// Like parse, but keeps each element's fill/stroke hints (used for custom shapes).
    static func parseShapes(_ svg: String) throws -> [SVGShape] {
        var paths: [SVGShape] = []
        let cleaned = stripNonRendered(svg)
        let pattern = #"<(path|rect|circle|ellipse|polygon|polyline)\b([^>]*)>"#
        let regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        let ns = cleaned as NSString
        let matches = regex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let tag = ns.substring(with: match.range(at: 1)).lowercased()
            let attrs = ns.substring(with: match.range(at: 2))
            let before = paths.count
            if tag == "path" {
                guard let d = attribute("d", in: attrs) else {
                    throw ArtworkError.parse("path is missing a d attribute")
                }
                paths.append(SVGShape(path: try SVGPath.parse(d)))
            } else if tag == "circle" || tag == "ellipse" {
                let cx = number("cx", in: attrs)
                let cy = number("cy", in: attrs)
                let rx = tag == "circle" ? number("r", in: attrs) : number("rx", in: attrs)
                let ry = tag == "circle" ? number("r", in: attrs) : number("ry", in: attrs)
                guard rx > 0, ry > 0 else { continue }
                let path = CGMutablePath()
                path.addEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry))
                paths.append(SVGShape(path: path))
            } else if tag == "polygon" || tag == "polyline" {
                guard let points = attribute("points", in: attrs) else { continue }
                let values = points.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { Double($0) }
                guard values.count >= 4 else { continue }
                let path = CGMutablePath()
                path.move(to: CGPoint(x: values[0], y: values[1]))
                var i = 2
                while i + 1 < values.count {
                    path.addLine(to: CGPoint(x: values[i], y: values[i + 1]))
                    i += 2
                }
                path.closeSubpath()
                paths.append(SVGShape(path: path))
            } else if tag == "rect" {
                let x = CGFloat(Double(attribute("x", in: attrs) ?? "0") ?? 0)
                let y = CGFloat(Double(attribute("y", in: attrs) ?? "0") ?? 0)
                let w = CGFloat(Double(attribute("width", in: attrs) ?? "0") ?? 0)
                let h = CGFloat(Double(attribute("height", in: attrs) ?? "0") ?? 0)
                let path = CGMutablePath()
                path.addRect(CGRect(x: x, y: y, width: w, height: h))
                paths.append(SVGShape(path: path))
            }
            if paths.count > before {
                paths[paths.count - 1].fillNone = paintIsNone("fill", in: attrs, svg: svg)
                paths[paths.count - 1].stroked = hasStroke(in: attrs, svg: svg)
            }
        }
        if paths.isEmpty {
            throw ArtworkError.parse("SVG contained no path, rect, circle, ellipse or polygon geometry")
        }
        return paths
    }

    /// Removes comments and containers whose contents are not drawn directly.
    private static func stripNonRendered(_ svg: String) -> String {
        var text = svg
        for pattern in [#"<!--[\s\S]*?-->"#, #"<defs\b[\s\S]*?</defs>"#, #"<clipPath\b[\s\S]*?</clipPath>"#,
                        #"<mask\b[\s\S]*?</mask>"#, #"<symbol\b[\s\S]*?</symbol>"#, #"<style\b[\s\S]*?</style>"#] {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                text = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
            }
        }
        return text
    }

    /// Class styles from the document's <style> block, e.g. ".cls-1 { fill: none; }".
    private static func classStyle(_ attrs: String, svg: String, property: String) -> String? {
        guard let cls = attribute("class", in: attrs) else { return nil }
        for name in cls.split(separator: " ") {
            let pattern = #"\.\#(NSRegularExpression.escapedPattern(for: String(name)))\s*\{([^}]*)\}"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: svg, range: NSRange(location: 0, length: (svg as NSString).length)) else { continue }
            let body = (svg as NSString).substring(with: match.range(at: 1))
            for decl in body.split(separator: ";") {
                let parts = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                if parts.count == 2, parts[0] == property { return parts[1] }
            }
        }
        return nil
    }

    private static func styleProperty(_ name: String, in attrs: String, svg: String) -> String? {
        if let style = attribute("style", in: attrs) {
            for decl in style.split(separator: ";") {
                let parts = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                if parts.count == 2, parts[0] == name { return parts[1] }
            }
        }
        if let value = attribute(name, in: attrs) { return value.lowercased() }
        return classStyle(attrs, svg: svg, property: name)
    }

    private static func paintIsNone(_ name: String, in attrs: String, svg: String) -> Bool? {
        guard let value = styleProperty(name, in: attrs, svg: svg) else { return nil }
        return value == "none"
    }

    private static func hasStroke(_ attrs: String, svg: String) -> Bool? {
        guard let value = styleProperty("stroke", in: attrs, svg: svg) else { return nil }
        return value != "none"
    }

    static func number(_ name: String, in attrs: String) -> CGFloat {
        guard let raw = attribute(name, in: attrs) else { return 0 }
        let trimmed = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "px", with: "")
        return CGFloat(Double(trimmed) ?? 0)
    }

    private static func rootAttributes(of svg: String) -> String? {
        guard let rootRegex = try? NSRegularExpression(pattern: #"<svg\b([^>]*)>"#, options: [.caseInsensitive]),
              let match = rootRegex.firstMatch(in: svg, range: NSRange(location: 0, length: (svg as NSString).length)) else { return nil }
        return (svg as NSString).substring(with: match.range(at: 1))
    }

    /// The root <svg> viewBox, or its width/height, in user units.
    static func viewBox(of svg: String) -> CGRect? {
        guard let attrs = rootAttributes(of: svg) else { return nil }
        if let vb = attribute("viewBox", in: attrs) {
            let v = vb.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { Double($0) }
            if v.count == 4, v[2] > 0, v[3] > 0 {
                return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            }
        }
        let w = number("width", in: attrs)
        let h = number("height", in: attrs)
        if w > 0, h > 0 { return CGRect(x: 0, y: 0, width: w, height: h) }
        return nil
    }

    /// data-hotspot="x,y" on the root <svg>, in user units.
    static func dataHotspot(of svg: String) -> CGPoint? {
        guard let attrs = rootAttributes(of: svg), let raw = attribute("data-hotspot", in: attrs) else { return nil }
        let v = raw.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { Double($0) }
        guard v.count == 2 else { return nil }
        return CGPoint(x: v[0], y: v[1])
    }

    static func attribute(_ name: String, in attrs: String) -> String? {
        let pattern = #"\#(name)\s*=\s*"([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = attrs as NSString
        guard let match = regex.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }
}

enum SVGPath {
    static func parse(_ d: String) throws -> CGPath {
        var scanner = PathScanner(d)
        let path = CGMutablePath()
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastCommand: Character = "M"
        var lastCubicControl: CGPoint?
        var lastQuadControl: CGPoint?

        while scanner.skipSeparators(), let command = scanner.readCommand() ?? implicitCommand(after: lastCommand) {
            lastCommand = command
            if !"QqTt".contains(command) {
                lastQuadControl = nil
            }
            switch command {
            case "M", "m":
                let relative = command == "m"
                var first = true
                while let x = scanner.readNumber(), let y = scanner.readNumber() {
                    var point = CGPoint(x: x, y: y)
                    if relative { point.x += current.x; point.y += current.y }
                    if first {
                        path.move(to: point)
                        start = point
                        first = false
                    } else {
                        path.addLine(to: point)
                    }
                    current = point
                    lastCubicControl = nil
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "L", "l":
                let relative = command == "l"
                while let x = scanner.readNumber(), let y = scanner.readNumber() {
                    var point = CGPoint(x: x, y: y)
                    if relative { point.x += current.x; point.y += current.y }
                    path.addLine(to: point)
                    current = point
                    lastCubicControl = nil
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "H", "h":
                let relative = command == "h"
                while let x = scanner.readNumber() {
                    let point = CGPoint(x: relative ? current.x + x : x, y: current.y)
                    path.addLine(to: point)
                    current = point
                    lastCubicControl = nil
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "V", "v":
                let relative = command == "v"
                while let y = scanner.readNumber() {
                    let point = CGPoint(x: current.x, y: relative ? current.y + y : y)
                    path.addLine(to: point)
                    current = point
                    lastCubicControl = nil
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "C", "c":
                let relative = command == "c"
                while let x1 = scanner.readNumber(), let y1 = scanner.readNumber(),
                      let x2 = scanner.readNumber(), let y2 = scanner.readNumber(),
                      let x = scanner.readNumber(), let y = scanner.readNumber() {
                    var c1 = CGPoint(x: x1, y: y1)
                    var c2 = CGPoint(x: x2, y: y2)
                    var point = CGPoint(x: x, y: y)
                    if relative {
                        c1.x += current.x; c1.y += current.y
                        c2.x += current.x; c2.y += current.y
                        point.x += current.x; point.y += current.y
                    }
                    path.addCurve(to: point, control1: c1, control2: c2)
                    current = point
                    lastCubicControl = c2
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "S", "s":
                let relative = command == "s"
                while let x2 = scanner.readNumber(), let y2 = scanner.readNumber(),
                      let x = scanner.readNumber(), let y = scanner.readNumber() {
                    var c2 = CGPoint(x: x2, y: y2)
                    var point = CGPoint(x: x, y: y)
                    if relative {
                        c2.x += current.x; c2.y += current.y
                        point.x += current.x; point.y += current.y
                    }
                    let c1: CGPoint
                    if let previous = lastCubicControl {
                        c1 = CGPoint(x: 2 * current.x - previous.x, y: 2 * current.y - previous.y)
                    } else {
                        c1 = current
                    }
                    path.addCurve(to: point, control1: c1, control2: c2)
                    current = point
                    lastCubicControl = c2
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "Q", "q":
                let relative = command == "q"
                while let x1 = scanner.readNumber(), let y1 = scanner.readNumber(),
                      let x = scanner.readNumber(), let y = scanner.readNumber() {
                    var control = CGPoint(x: x1, y: y1)
                    var point = CGPoint(x: x, y: y)
                    if relative {
                        control.x += current.x; control.y += current.y
                        point.x += current.x; point.y += current.y
                    }
                    path.addQuadCurve(to: point, control: control)
                    current = point
                    lastQuadControl = control
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "T", "t":
                let relative = command == "t"
                while let x = scanner.readNumber(), let y = scanner.readNumber() {
                    var point = CGPoint(x: x, y: y)
                    if relative { point.x += current.x; point.y += current.y }
                    let control: CGPoint
                    if let previous = lastQuadControl {
                        control = CGPoint(x: 2 * current.x - previous.x, y: 2 * current.y - previous.y)
                    } else {
                        control = current
                    }
                    path.addQuadCurve(to: point, control: control)
                    current = point
                    lastQuadControl = control
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "A", "a":
                let relative = command == "a"
                while let rx = scanner.readNumber(), let ry = scanner.readNumber(),
                      let rotation = scanner.readNumber(),
                      let largeArc = scanner.readFlag(), let sweep = scanner.readFlag(),
                      let x = scanner.readNumber(), let y = scanner.readNumber() {
                    var point = CGPoint(x: x, y: y)
                    if relative { point.x += current.x; point.y += current.y }
                    SVGPath.addArc(to: path, from: current, to: point, rx: abs(rx), ry: abs(ry),
                                   rotationDegrees: rotation, largeArc: largeArc, sweep: sweep)
                    current = point
                    lastCubicControl = nil
                    scanner.skipSeparators()
                    if scanner.peekIsCommand() { break }
                }
            case "Z", "z":
                path.closeSubpath()
                current = start
                lastCubicControl = nil
            default:
                throw ArtworkError.parse("unsupported SVG path command \(command)")
            }
        }
        return path
    }

    /// Appends an SVG elliptical arc (endpoint parameterization, SVG spec F.6.5)
    /// as cubic Bezier segments.
    static func addArc(
        to path: CGMutablePath,
        from p0: CGPoint,
        to p1: CGPoint,
        rx rxIn: CGFloat,
        ry ryIn: CGFloat,
        rotationDegrees: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        if p0 == p1 { return }
        if rxIn == 0 || ryIn == 0 {
            path.addLine(to: p1)
            return
        }
        var rx = rxIn
        var ry = ryIn
        let phi = rotationDegrees * .pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2
        let dy = (p0.y - p1.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            rx *= sqrt(lambda)
            ry *= sqrt(lambda)
        }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coefficient = denominator > 0 ? sqrt(max(0, numerator / denominator)) : 0
        if largeArc == sweep { coefficient = -coefficient }
        let cx1 = coefficient * rx * y1 / ry
        let cy1 = -coefficient * ry * x1 / rx
        let cx = cosPhi * cx1 - sinPhi * cy1 + (p0.x + p1.x) / 2
        let cy = sinPhi * cx1 + cosPhi * cy1 + (p0.y + p1.y) / 2

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
            var a = acos(min(1, max(-1, len > 0 ? dot / len : 1)))
            if ux * vy - uy * vx < 0 { a = -a }
            return a
        }
        let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2) - 1e-9)))
        let step = delta / CGFloat(segments)
        let alpha = 4.0 / 3.0 * tan(step / 4)
        func map(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * x * cosPhi - ry * y * sinPhi,
                    y: cy + rx * x * sinPhi + ry * y * cosPhi)
        }
        var theta = theta1
        for _ in 0..<segments {
            let next = theta + step
            let c1 = map(cos(theta) - alpha * sin(theta), sin(theta) + alpha * cos(theta))
            let c2 = map(cos(next) + alpha * sin(next), sin(next) - alpha * cos(next))
            let end = map(cos(next), sin(next))
            path.addCurve(to: end, control1: c1, control2: c2)
            theta = next
        }
    }

    private static func implicitCommand(after command: Character) -> Character? {
        switch command {
        case "M": return "L"
        case "m": return "l"
        case "Z", "z": return nil
        default: return command
        }
    }
}

private struct PathScanner {
    private let chars: [Character]
    private var index: Int = 0

    init(_ string: String) {
        chars = Array(string)
    }

    @discardableResult
    mutating func skipSeparators() -> Bool {
        while index < chars.count {
            let c = chars[index]
            if c == "," || c.isWhitespace {
                index += 1
            } else {
                break
            }
        }
        return index < chars.count
    }

    func peekIsCommand() -> Bool {
        guard index < chars.count else { return false }
        return chars[index].isLetter
    }

    /// Arc flags are a single "0" or "1" and may be run together with neighbors.
    mutating func readFlag() -> Bool? {
        skipSeparators()
        guard index < chars.count, chars[index] == "0" || chars[index] == "1" else { return nil }
        let flag = chars[index] == "1"
        index += 1
        return flag
    }

    mutating func readCommand() -> Character? {
        guard index < chars.count, chars[index].isLetter else { return nil }
        let command = chars[index]
        index += 1
        return command
    }

    mutating func readNumber() -> CGFloat? {
        skipSeparators()
        guard index < chars.count else { return nil }
        let start = index
        if chars[index] == "+" || chars[index] == "-" {
            index += 1
        }
        var sawDigit = false
        while index < chars.count, chars[index].isNumber {
            sawDigit = true
            index += 1
        }
        if index < chars.count, chars[index] == "." {
            index += 1
            while index < chars.count, chars[index].isNumber {
                sawDigit = true
                index += 1
            }
        }
        if sawDigit, index < chars.count, chars[index] == "e" || chars[index] == "E" {
            let beforeExponent = index
            index += 1
            if index < chars.count, chars[index] == "+" || chars[index] == "-" {
                index += 1
            }
            var sawExponentDigit = false
            while index < chars.count, chars[index].isNumber {
                sawExponentDigit = true
                index += 1
            }
            if !sawExponentDigit {
                index = beforeExponent
            }
        }
        guard sawDigit else {
            index = start
            return nil
        }
        return CGFloat(Double(String(chars[start..<index])) ?? 0)
    }
}
