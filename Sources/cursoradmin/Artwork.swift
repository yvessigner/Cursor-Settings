import CoreGraphics
import Foundation

struct CursorArtwork {
    var fill: CGPath
    var outline: CGPath
    var viewBox: CGSize
    var pointSize: CGSize
    var hotspot: CGPoint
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

enum SVGDocument {
    static func parse(_ svg: String) throws -> [CGPath] {
        var paths: [CGPath] = []
        let pattern = #"<(path|rect)\b([^>]*)/?>"#
        let regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        let ns = svg as NSString
        let matches = regex.matches(in: svg, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let tag = ns.substring(with: match.range(at: 1)).lowercased()
            let attrs = ns.substring(with: match.range(at: 2))
            if tag == "path" {
                guard let d = attribute("d", in: attrs) else {
                    throw ArtworkError.parse("path is missing a d attribute")
                }
                paths.append(try SVGPath.parse(d))
            } else if tag == "rect" {
                let x = CGFloat(Double(attribute("x", in: attrs) ?? "0") ?? 0)
                let y = CGFloat(Double(attribute("y", in: attrs) ?? "0") ?? 0)
                let w = CGFloat(Double(attribute("width", in: attrs) ?? "0") ?? 0)
                let h = CGFloat(Double(attribute("height", in: attrs) ?? "0") ?? 0)
                let path = CGMutablePath()
                path.addRect(CGRect(x: x, y: y, width: w, height: h))
                paths.append(path)
            }
        }
        if paths.isEmpty {
            throw ArtworkError.parse("SVG contained no path or rect geometry")
        }
        return paths
    }

    private static func attribute(_ name: String, in attrs: String) -> String? {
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

        while scanner.skipSeparators(), let command = scanner.readCommand() ?? implicitCommand(after: lastCommand) {
            lastCommand = command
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
        guard sawDigit else {
            index = start
            return nil
        }
        return CGFloat(Double(String(chars[start..<index])) ?? 0)
    }
}
