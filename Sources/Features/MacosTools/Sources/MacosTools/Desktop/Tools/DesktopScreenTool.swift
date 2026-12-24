import FeatureKit
import ToolCore

enum ScreenStreamAction: String, Codable, Sendable {
    case start, status, stop
}

struct ScreenStreamInput: Decodable, Sendable {
    let action: ScreenStreamAction
}

struct ScreenStreamOutput: Encodable, Sendable {
    let ok = true
    let action: ScreenStreamAction
    let summary: String
    let streaming: Bool
    var expires_at: String?
    var hint: String?
}

struct DesktopScreenTool: FeatureTool {
    static let name = "macos.screen"
    static let description = """
    Start only if the user explicitly asks you to watch or follow their screen or clearly accepts your offer to share it. \
    If sharing is off and seeing the screen would materially help, briefly offer once, explain why, and wait for an explicit yes before calling start. \
    A request for help alone is not consent. If declined, continue without sharing. \
    Share the main display with the model of this ZenCODE session (video only, no audio). \
    ZenCODE sends the screen to the model provider: as a live video stream (about one frame per second) to live models that accept video, otherwise as the latest screen image with each request. \
    No URL is created and nothing is written to disk. Requires Screen Recording access (check with macos.run action=permissions). \
    Stops after five minutes, on stop, or when the session ends. For a detailed still image use macos.run action=screenshot.
    """
    static let inputSchema = #"""
    {
      "type": "object", "additionalProperties": false, "required": ["action"],
      "properties": {
        "action": { "type": "string", "enum": ["start", "status", "stop"], "description": "start shares the main display with the model; status tells whether sharing is active; stop ends it." }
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
        "expires_at": { "type": "string", "format": "date-time", "description": "ISO 8601 time at which sharing stops by itself; present only while sharing is active." },
        "hint": { "type": "string" }
      }
    }
    """#
    static let presentation = ToolPresentationDefinition(
        title: "Screen sharing", action: "Control", kind: .manage,
        target: .argument(["action"], format: .text), sections: [.parameters()],
        summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
    )

    /// The host never names the tools: these texts, which it shows to the model
    /// next to its own, do.
    static var hostContract: ToolHostContract? {
        ToolHostContract(liveFrames: ToolLiveFrameSource(
            guidance: "For requested desktop control, prefer Accessibility elements. Otherwise, when macos.run supports coordinate_space=screen_normalized, use fractions of the whole frame (0 to 1 from top left) for pointer actions, never JPEG pixels as desktop points. Check the result with wait_for or a newer frame instead of repeated screenshots.",
            staleFrameHint: "Verify the real state with macos.run (wait_for, list_windows, list_elements) before repeating or forcing it.",
            unsupportedModelHint: "use macos.run with action=screenshot to see the screen instead."
        ))
    }

    func run(_ input: ScreenStreamInput, context: FeatureContext) async throws -> ScreenStreamOutput {
        switch input.action {
        case .start:
            return try await ScreenController.shared.start(
                hostAcceptsEvents: context.hostAcceptsEvents, captureID: context.eventStreamID
            )
        case .status: return await ScreenController.shared.status(captureID: context.eventStreamID)
        case .stop: return await ScreenController.shared.stop(captureID: context.eventStreamID)
        }
    }
}
