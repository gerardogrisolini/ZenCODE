import Foundation

/// An unsolicited message a persistent (`--serve`) feature process sends to its
/// host while no request is being answered, for example a captured frame.
///
/// An event travels on the same stdout JSON-lines channel as responses. Its line
/// carries a fresh `id` and no `responseData`/`error`, so it also decodes as a
/// `FeaturePersistentResponse` whose `id` matches no request: a host that does
/// not know events keeps skipping it, exactly as it skips any response for a
/// request it is no longer waiting for. Hosts that do know events recognise the
/// line by its `event` key.
public struct FeaturePersistentEvent: Codable, Equatable, Sendable {
    /// Unique per event; a new value for every emitted event.
    public let id: UUID
    /// Feature-defined event name.
    public let event: String
    /// Small string metadata. Decodes to `[:]` when the line has no `attributes`.
    public let attributes: [String: String]
    /// Optional binary payload, carried as base64 on the wire.
    public let data: Data?

    public init(
        id: UUID = UUID(),
        event: String,
        attributes: [String: String] = [:],
        data: Data? = nil
    ) {
        self.id = id
        self.event = event
        self.attributes = attributes
        self.data = data
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case event
        case attributes
        case data
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.event = try container.decode(String.self, forKey: .event)
        self.attributes = try container.decodeIfPresent([String: String].self, forKey: .attributes) ?? [:]
        self.data = try container.decodeIfPresent(Data.self, forKey: .data)
    }
}

/// What a `FeaturePersistentProcess` reports to its optional `eventHandler`.
public enum FeaturePersistentProcessEvent: Sendable, Equatable {
    /// The feature process emitted an event.
    case event(FeaturePersistentEvent)
    /// The feature process the handler was listening to is gone: it exited,
    /// closed its stdout, or the session closed it. Delivered once per child
    /// process, after the last event of that child.
    case processEnded
}

/// Constants of the persistent JSON-lines framing shared by both ends.
enum FeaturePersistentWire {
    /// The largest stdout frame a host accepts before it fails the request in
    /// flight; a feature must not emit a longer line.
    static let maximumResponseFrameBytes = 32 * 1024 * 1024
}

/// One decoded stdout line of a persistent feature process.
///
/// The line is parsed once and then classified by its `event` key: responses
/// never carry it, events always do. A line that carries `event` but is not a
/// valid event is invalid, not a response.
enum FeaturePersistentFrame: Decodable {
    case response(FeaturePersistentResponse)
    case event(FeaturePersistentEvent)

    private enum DiscriminatorKey: String, CodingKey {
        case event
    }

    init(from decoder: any Decoder) throws {
        let discriminator = try decoder.container(keyedBy: DiscriminatorKey.self)
        if discriminator.contains(.event) {
            self = .event(try FeaturePersistentEvent(from: decoder))
        } else {
            self = .response(try FeaturePersistentResponse(from: decoder))
        }
    }
}
