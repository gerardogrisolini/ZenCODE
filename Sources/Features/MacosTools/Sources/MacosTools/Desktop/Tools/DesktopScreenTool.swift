import FeatureKit
import ToolCore

enum ScreenStreamAction: String, Codable, Sendable {
    case start, status, stop
}

struct ScreenStreamInput: Decodable, Sendable {
    let action: ScreenStreamAction
    let confirm: Bool?
}

struct ScreenStreamOutput: Encodable, Sendable {
    let ok = true
    let action: ScreenStreamAction
    let summary: String
    let streaming: Bool
    var stream_url: String?
    var hint: String?
}

struct DesktopScreenTool: FeatureTool {
    static let name = "macos.screen"
    static let description = "Start or stop a video-only live stream of the main display. Before start, ask for explicit approval to share the screen and set confirm=true only after approval. Requires macOS Screen Recording access (check with macos.run action=permissions). Open the private stream_url in a browser or MJPEG player on this Mac; do not share the URL. No recording is written to disk. Stops after five minutes, on stop, or when the feature process exits."
    static let inputSchema = #"""
    {
      "type": "object", "additionalProperties": false, "required": ["action"],
      "properties": {
        "action": { "type": "string", "enum": ["start", "status", "stop"], "description": "start returns the local URL; status checks capture; stop disconnects viewers and ends capture." },
        "confirm": { "type": "boolean", "description": "Required and true for start only after explicit user approval to share the screen." }
      }
    }
    """#
    static let outputSchema: String? = #"""
    {
      "type": "object", "required": ["ok", "action", "summary", "streaming"],
      "properties": {
        "ok": { "type": "boolean", "const": true },
        "action": { "type": "string", "enum": ["start", "status", "stop"] },
        "summary": { "type": "string" }, "streaming": { "type": "boolean" },
        "stream_url": { "type": "string", "format": "uri", "description": "Private loopback MJPEG URL, returned only by start." },
        "hint": { "type": "string" }
      }
    }
    """#
    static let presentation = ToolPresentationDefinition(
        title: "Screen sharing", action: "Control", kind: .manage,
        target: .argument(["action"], format: .text), sections: [.parameters()],
        summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
    )

    func run(_ input: ScreenStreamInput, context: FeatureContext) async throws -> ScreenStreamOutput {
        switch input.action {
        case .start:
            guard input.confirm == true else {
                throw DesktopControlError.invalidArgument("confirm", "Start requires explicit approval to share the screen. Ask the user before setting confirm=true.")
            }
            return try await ScreenController.shared.start()
        case .status: return await ScreenController.shared.status()
        case .stop: return try await ScreenController.shared.stop()
        }
    }
}
