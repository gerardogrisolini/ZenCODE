import FeatureKit
import Foundation

/// The arguments of one `gptlive.call` request.
enum LiveCallRequest: Decodable, Equatable, Sendable {
    /// Opens the microphone and prepares the call. Answered with the SDP offer.
    case offer(video: Bool)
    /// Connects the call with the SDP answer of the provider. Answered with
    /// whether the provider takes the video.
    case answer(sdp: String)
    /// The latest image of the shared screen, or `nil` when sharing ended.
    case frame(jpeg: Data?)
    /// Plays the voice of the model, or silences it.
    case playback(enabled: Bool)
    case close

    private enum Action: String, Decodable {
        case offer, answer, frame, playback, close
    }

    private enum CodingKeys: String, CodingKey {
        case action, video, sdp, jpeg, enabled
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Action.self, forKey: .action) {
        case .offer:
            self = .offer(video: try container.decodeIfPresent(Bool.self, forKey: .video) ?? false)
        case .answer:
            self = .answer(sdp: try container.decode(String.self, forKey: .sdp))
        case .frame:
            self = .frame(jpeg: try container.decodeIfPresent(Data.self, forKey: .jpeg))
        case .playback:
            self = .playback(enabled: try container.decode(Bool.self, forKey: .enabled))
        case .close:
            self = .close
        }
    }
}

/// The `output` of a successful request. A field that does not belong to the
/// action is left out.
struct LiveCallReply: Encodable, Equatable, Sendable {
    /// The SDP offer, with its candidates.
    var sdp: String?
    /// Whether the provider takes the video.
    var video: Bool?
}

/// What the feature tells its host while a call is connected.
enum LiveCallEvent: Equatable, Sendable {
    enum EndReason: String, Sendable {
        case connectionLost = "connection_lost"
        case deviceChanged = "device_changed"
    }

    /// The voice of the model, as the user hears it, started or stopped: while
    /// playback is off it counts as silent, even if the model goes on speaking.
    case speaking(Bool)
    /// The call ended on its own, and the feature has closed it.
    case ended(EndReason)

    var persistentEvent: FeaturePersistentEvent {
        switch self {
        case .speaking(let active):
            FeaturePersistentEvent(event: "live.speaking", attributes: ["active": active ? "true" : "false"])
        case .ended(let reason):
            FeaturePersistentEvent(event: "live.ended", attributes: ["reason": reason.rawValue])
        }
    }
}

enum LiveCallError: LocalizedError, Equatable {
    case unknownTool(String)
    case invalidArguments
    case microphoneAccessDenied
    case noCall
    case noVideo
    case invalidFrame
    case connectionUnavailable
    case connectionFailed
    case connectionTimedOut

    var errorDescription: String? {
        switch self {
        case .unknownTool(let name):
            "Unknown feature tool: \(name)"
        case .invalidArguments:
            "Invalid arguments for \(LiveCallService.toolName)."
        case .microphoneAccessDenied:
            "Microphone access is not granted. Allow ZenCODE, or your terminal app, under System Settings > Privacy & Security > Microphone, then run /live again."
        case .noCall:
            "There is no live call in progress."
        case .noVideo:
            "The live call has no video."
        case .invalidFrame:
            "The screen image is not a valid JPEG."
        case .connectionUnavailable:
            "The live call could not be prepared."
        case .connectionFailed:
            "The live call could not connect."
        case .connectionTimedOut:
            "The live call did not connect in time."
        }
    }
}
