import CoreGraphics
import Foundation

enum DrawAction: String, Codable, Sendable {
    case draw, clear, status
}

struct DrawPointInput: Decodable, Sendable {
    var x: Double
    var y: Double
}

struct DrawShapeInput: Decodable, Sendable {
    var type: String
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var to_x: Double?
    var to_y: Double?
    var points: [DrawPointInput]?
    var text: String?
    var color: String?
    var fill: String?
    var line_width: Double?
    var font_size: Double?
}

struct DrawInput: Decodable, Sendable {
    var action: DrawAction
    var shapes: [DrawShapeInput]?
    var coordinate_space: DesktopRunInput.CoordinateSpace?
    var duration: Double?
    var replace: Bool?
}

struct DrawOutput: Encodable, Sendable {
    let ok = true
    let action: DrawAction
    let summary: String
    let visible: Bool
    let shape_count: Int
    var expires_at: String?
    var hint: String?
}

struct DrawColor: Codable, Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    static let named: [String: DrawColor] = [
        "red": DrawColor(red: 1, green: 0.23, blue: 0.19, alpha: 1),
        "orange": DrawColor(red: 1, green: 0.58, blue: 0, alpha: 1),
        "yellow": DrawColor(red: 1, green: 0.84, blue: 0, alpha: 1),
        "green": DrawColor(red: 0.2, green: 0.78, blue: 0.35, alpha: 1),
        "cyan": DrawColor(red: 0.2, green: 0.8, blue: 0.9, alpha: 1),
        "blue": DrawColor(red: 0, green: 0.48, blue: 1, alpha: 1),
        "purple": DrawColor(red: 0.69, green: 0.32, blue: 0.87, alpha: 1),
        "pink": DrawColor(red: 1, green: 0.18, blue: 0.57, alpha: 1),
        "white": DrawColor(red: 1, green: 1, blue: 1, alpha: 1),
        "black": DrawColor(red: 0, green: 0, blue: 0, alpha: 1)
    ]

    static let defaultStroke = DrawColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)
    static let textBackground = DrawColor(red: 0, green: 0, blue: 0, alpha: 0.6)

    /// A color name, `#RRGGBB`, or `#RRGGBBAA`.
    static func parse(_ text: String, name: String) throws -> DrawColor {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let color = named[value] { return color }
        let digits = value.dropFirst()
        if value.hasPrefix("#"), digits.count == 6 || digits.count == 8,
           digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), let number = UInt32(digits, radix: 16) {
            let rgba = digits.count == 6 ? (number << 8) | 0xFF : number
            func channel(_ shift: UInt32) -> Double { Double((rgba >> shift) & 0xFF) / 255 }
            return DrawColor(red: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
        }
        throw DesktopControlError.invalidArgument(
            name, "use #RRGGBB, #RRGGBBAA, or one of \(named.keys.sorted().joined(separator: ", "))."
        )
    }
}

enum DrawGeometry: Codable, Equatable, Sendable {
    case line(from: CGPoint, to: CGPoint, arrow: Bool)
    case rectangle(CGRect)
    case ellipse(CGRect)
    case path([CGPoint])
    case text(String, at: CGPoint, fontSize: Double)
}

/// A shape in global Quartz desktop points (origin at the upper-left of the
/// main display, y down), whatever coordinate space the call used.
struct DrawShape: Codable, Equatable, Sendable {
    let geometry: DrawGeometry
    let stroke: DrawColor
    let fill: DrawColor?
    let lineWidth: Double
}

/// Pure validation of a `macos.draw` call: nothing here touches the screen.
enum DrawPlan {
    static let maximumShapesPerCall = 50
    static let maximumShapesOnScreen = 200
    static let maximumPathPoints = 500
    static let maximumTextLength = 200
    static let durationRange: ClosedRange<Double> = 0.5...3600
    static let lineWidthRange: ClosedRange<Double> = 1...40
    static let fontSizeRange: ClosedRange<Double> = 8...200
    static let defaultLineWidth: Double = 4
    static let defaultFontSize: Double = 24
    private static let desktopRange: ClosedRange<Double> = -100_000...100_000

    /// `nil` when the call sets no deadline: the drawing then stays until the
    /// screen changes or it is cleared.
    static func duration(_ input: DrawInput) throws -> Double? {
        guard let duration = input.duration else { return nil }
        guard duration.isFinite, durationRange.contains(duration) else {
            throw DesktopControlError.invalidArgument(
                "duration", "must be between \(durationRange.lowerBound) and \(durationRange.upperBound) seconds."
            )
        }
        return duration
    }

    /// `mainDisplay` is read only for `screen_normalized` coordinates.
    static func shapes(_ input: DrawInput, mainDisplay: () throws -> CGRect) throws -> [DrawShape] {
        guard let shapes = input.shapes, !shapes.isEmpty else {
            throw DesktopControlError.missingArgument("shapes", DrawAction.draw.rawValue)
        }
        guard shapes.count <= maximumShapesPerCall else {
            throw DesktopControlError.invalidArgument("shapes", "at most \(maximumShapesPerCall) shapes per call.")
        }
        var bounds: CGRect?
        if input.coordinate_space == .screenNormalized {
            let display = try mainDisplay()
            guard display.width.isFinite, display.height.isFinite, display.width >= 1, display.height >= 1,
                  display.origin.x.isFinite, display.origin.y.isFinite else {
                throw DesktopControlError.operationFailed("The main display has no usable bounds.")
            }
            bounds = display
        }
        return try shapes.enumerated().map { index, shape in
            try Resolver(prefix: "shapes[\(index)]", bounds: bounds).shape(shape)
        }
    }

    private struct Resolver {
        let prefix: String
        /// The main display for normalized coordinates; `nil` for desktop points.
        let bounds: CGRect?

        private func name(_ field: String) -> String { "\(prefix).\(field)" }

        private func required(_ value: Double?, _ field: String) throws -> Double {
            guard let value else {
                throw DesktopControlError.invalidArgument(name(field), "is required for this shape type.")
            }
            return value
        }

        private func checked(_ value: Double, _ field: String) throws -> Double {
            let range = bounds == nil ? DrawPlan.desktopRange : 0...1
            guard value.isFinite, range.contains(value) else {
                let unit = bounds == nil ? "desktop points" : "as a fraction of the main display"
                throw DesktopControlError.invalidArgument(
                    name(field), "must be between \(range.lowerBound) and \(range.upperBound) \(unit)."
                )
            }
            return value
        }

        private func horizontal(_ value: Double, _ field: String) throws -> Double {
            let value = try checked(value, field)
            guard let bounds else { return value }
            return bounds.minX + value * bounds.width
        }

        private func vertical(_ value: Double, _ field: String) throws -> Double {
            let value = try checked(value, field)
            guard let bounds else { return value }
            return bounds.minY + value * bounds.height
        }

        private func point(_ x: Double?, _ y: Double?, _ xField: String, _ yField: String) throws -> CGPoint {
            CGPoint(
                x: try horizontal(try required(x, xField), xField),
                y: try vertical(try required(y, yField), yField)
            )
        }

        private func rect(_ input: DrawShapeInput) throws -> CGRect {
            let origin = try point(input.x, input.y, "x", "y")
            var width = try checked(try required(input.width, "width"), "width")
            var height = try checked(try required(input.height, "height"), "height")
            guard width > 0, height > 0 else {
                throw DesktopControlError.invalidArgument(name("width/height"), "must be greater than 0.")
            }
            if let bounds {
                width *= bounds.width
                height *= bounds.height
            }
            return CGRect(x: origin.x, y: origin.y, width: width, height: height)
        }

        private func bounded(
            _ value: Double?, _ field: String, range: ClosedRange<Double>, fallback: Double
        ) throws -> Double {
            guard let value else { return fallback }
            guard value.isFinite, range.contains(value) else {
                throw DesktopControlError.invalidArgument(
                    name(field), "must be between \(range.lowerBound) and \(range.upperBound) points."
                )
            }
            return value
        }

        func shape(_ input: DrawShapeInput) throws -> DrawShape {
            let stroke = try input.color.map { try DrawColor.parse($0, name: name("color")) } ?? .defaultStroke
            let fill = try input.fill.map { try DrawColor.parse($0, name: name("fill")) }
            let lineWidth = try bounded(
                input.line_width, "line_width", range: DrawPlan.lineWidthRange, fallback: DrawPlan.defaultLineWidth
            )
            let type = input.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let geometry: DrawGeometry
            switch type {
            case "line", "arrow":
                geometry = .line(
                    from: try point(input.x, input.y, "x", "y"),
                    to: try point(input.to_x, input.to_y, "to_x", "to_y"),
                    arrow: type == "arrow"
                )
            case "rectangle":
                geometry = .rectangle(try rect(input))
            case "ellipse":
                geometry = .ellipse(try rect(input))
            case "path":
                guard let points = input.points, points.count >= 2 else {
                    throw DesktopControlError.invalidArgument(name("points"), "a path needs at least 2 points.")
                }
                guard points.count <= DrawPlan.maximumPathPoints else {
                    throw DesktopControlError.invalidArgument(
                        name("points"), "at most \(DrawPlan.maximumPathPoints) points."
                    )
                }
                geometry = .path(try points.enumerated().map { index, value in
                    try point(value.x, value.y, "points[\(index)].x", "points[\(index)].y")
                })
            case "text":
                guard let text = input.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                    throw DesktopControlError.invalidArgument(name("text"), "is required for a text shape.")
                }
                guard text.count <= DrawPlan.maximumTextLength else {
                    throw DesktopControlError.invalidArgument(
                        name("text"), "at most \(DrawPlan.maximumTextLength) characters."
                    )
                }
                geometry = .text(
                    text,
                    at: try point(input.x, input.y, "x", "y"),
                    fontSize: try bounded(
                        input.font_size, "font_size", range: DrawPlan.fontSizeRange, fallback: DrawPlan.defaultFontSize
                    )
                )
            default:
                throw DesktopControlError.invalidArgument(
                    name("type"), "use line, arrow, rectangle, ellipse, path, or text."
                )
            }
            return DrawShape(geometry: geometry, stroke: stroke, fill: fill, lineWidth: lineWidth)
        }
    }
}
