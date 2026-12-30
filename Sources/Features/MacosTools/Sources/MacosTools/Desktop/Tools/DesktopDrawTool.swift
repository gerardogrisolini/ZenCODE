import FeatureKit
import ToolCore

struct DesktopDrawTool: FeatureTool {
    static let name = "macos.draw"
    static let description = """
    Draw on the user's screen to point at or annotate what you are talking about: arrows, lines, rectangles, ellipses, freehand paths, and short text labels. \
    The drawing is a transparent overlay above every window on all displays; it never receives clicks or keys and does not take the focus, so the user keeps working underneath. \
    action=draw adds shapes (replace=true removes the previous ones first). The drawing has no time limit: it stays until the screen changes, that is until a window is opened, closed, moved, resized, or brought to the front, or the displays change, and until the session ends; a change inside a window (scrolling, a new page) does not remove it. \
    So call action=clear as soon as the drawing is no longer needed, or when the user asks to clean the screen; action=status tells whether one is visible and, after it was removed, why. Pass duration only when the drawing should also disappear by itself after that many seconds; each draw sets or lifts that deadline for everything visible. \
    Coordinates default to global Quartz desktop points, origin at the upper-left of the main display, y down: the same points as macos.run (element frames with include_details, window bounds, screenshot artifact.desktop_bounds). \
    With coordinate_space=screen_normalized every x, y, width, height, to_x, to_y, and path point is a fraction (0 to 1 from the top left) of the main display, which matches a macos.screen frame; line_width and font_size are always in points. \
    To highlight an area use a rectangle with a translucent fill such as #FFD60055. The drawing shows up in screenshots and in a shared screen, so clear it before capturing the screen without it. \
    Use it when showing the user where something is helps; it is not a way to act on the desktop.
    """
    static let inputSchema = #"""
    {
      "type": "object", "additionalProperties": false, "required": ["action"],
      "properties": {
        "action": { "type": "string", "enum": ["draw", "clear", "status"], "description": "draw shows shapes on the screen; clear removes the whole drawing; status tells whether a drawing is visible." },
        "shapes": {
          "type": "array", "minItems": 1, "maxItems": 50,
          "description": "Required for draw: the shapes to add, drawn in order (later ones on top). At most 200 shapes can be visible together.",
          "items": {
            "type": "object", "additionalProperties": false, "required": ["type"],
            "properties": {
              "type": { "type": "string", "enum": ["line", "arrow", "rectangle", "ellipse", "path", "text"], "description": "line and arrow go from (x, y) to (to_x, to_y), the arrow head at (to_x, to_y). rectangle and ellipse fill the box with upper-left corner (x, y) and size width x height. path joins points in order. text writes text with its upper-left corner at (x, y) on a rounded background." },
              "x": { "type": "number", "description": "Start X of a line or arrow, or left edge of a rectangle, ellipse, or text." },
              "y": { "type": "number", "description": "Start Y of a line or arrow, or top edge of a rectangle, ellipse, or text." },
              "to_x": { "type": "number", "description": "End X of a line or arrow." },
              "to_y": { "type": "number", "description": "End Y of a line or arrow." },
              "width": { "type": "number", "description": "Width of a rectangle or ellipse, greater than 0." },
              "height": { "type": "number", "description": "Height of a rectangle or ellipse, greater than 0." },
              "points": {
                "type": "array", "minItems": 2, "maxItems": 500, "description": "Points of a path, in order.",
                "items": { "type": "object", "additionalProperties": false, "required": ["x", "y"], "properties": { "x": { "type": "number" }, "y": { "type": "number" } } }
              },
              "text": { "type": "string", "maxLength": 200, "description": "Label of a text shape, on one line." },
              "color": { "type": "string", "description": "Stroke or text color: red (default), orange, yellow, green, cyan, blue, purple, pink, white, black, #RRGGBB, or #RRGGBBAA." },
              "fill": { "type": "string", "description": "Optional fill color of a rectangle, ellipse, or path, or the background of a text (default translucent black); same forms as color. Use an alpha such as #FFD60055 to keep what is underneath visible." },
              "line_width": { "type": "number", "minimum": 1, "maximum": 40, "description": "Stroke width in points. Default 4." },
              "font_size": { "type": "number", "minimum": 8, "maximum": 200, "description": "Font size of a text in points. Default 24." }
            }
          }
        },
        "coordinate_space": { "type": "string", "enum": ["desktop", "screen_normalized"], "description": "Default desktop: global Quartz points. screen_normalized: fractions (0 to 1 from the top left) of the main display." },
        "duration": { "type": "number", "minimum": 0.5, "maximum": 3600, "description": "Optional: seconds after which the whole drawing is removed by itself. Omit it to keep the drawing until the screen changes or action=clear." },
        "replace": { "type": "boolean", "description": "For draw: true removes the shapes already visible first. Default false, which adds to them." }
      }
    }
    """#
    static let outputSchema: String? = #"""
    {
      "type": "object", "required": ["ok", "action", "summary", "visible", "shape_count"],
      "properties": {
        "ok": { "type": "boolean", "const": true },
        "action": { "type": "string", "enum": ["draw", "clear", "status"] },
        "summary": { "type": "string" },
        "visible": { "type": "boolean", "description": "Whether a drawing is on the screen after this call." },
        "shape_count": { "type": "integer", "description": "Shapes visible after this call." },
        "expires_at": { "type": "string", "format": "date-time", "description": "ISO 8601 time at which the drawing is removed by itself; present only for a visible drawing that was given a duration." },
        "hint": { "type": "string" }
      }
    }
    """#
    static let presentation = ToolPresentationDefinition(
        title: "Screen drawing", action: "Draw", kind: .manage,
        target: .argument(["action"], format: .text), sections: [.parameters()],
        summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
    )

    static var hostContract: ToolHostContract? { ToolHostContract(requiresPreflight: true) }

    /// Drawing and clearing change what a screen share shows, so the host
    /// treats the frames that precede the call as stale. Nothing here needs the
    /// operator's consent: the overlay cannot act on the desktop.
    func preflight(_ input: DrawInput, context _: FeatureContext) async throws -> FeatureToolPreflight {
        switch input.action {
        case .draw:
            _ = try DrawPlan.duration(input)
            _ = try await MainActor.run {
                try DrawPlan.shapes(input, mainDisplay: DrawOverlayController.mainDisplayBounds)
            }
        case .clear:
            break
        case .status:
            return FeatureToolPreflight()
        }
        return FeatureToolPreflight(
            liveFrames: FeatureLiveFrameUse(requiresActiveCapture: false, mayChangeFrames: true)
        )
    }

    func run(_ input: DrawInput, context _: FeatureContext) async throws -> DrawOutput {
        switch input.action {
        case .draw:
            let duration = try DrawPlan.duration(input)
            let shapes = try await MainActor.run {
                try DrawPlan.shapes(input, mainDisplay: DrawOverlayController.mainDisplayBounds)
            }
            return try await DrawOverlayController.shared.draw(
                shapes, replace: input.replace == true, duration: duration
            )
        case .clear:
            return await DrawOverlayController.shared.clear()
        case .status:
            return await DrawOverlayController.shared.status()
        }
    }
}
