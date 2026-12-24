import Foundation

/// What a feature tells the host about a call before the host runs it.
///
/// Only a tool whose `hostContract` has `requiresPreflight` is asked. A
/// preflight has no effects, and an empty one means the call needs nothing from
/// the host. The host runs a call only with a preflight it could read: a new
/// kind of authorization must therefore be a new `kind` of
/// ``FeatureToolAuthorization``, which an older host refuses, never an extra
/// field, which it would ignore.
public struct FeatureToolPreflight: Codable, Hashable, Sendable {
    /// The user's authorization the call needs, if any.
    public let authorization: FeatureToolAuthorization?
    /// How the call depends on live frames, if it does.
    public let liveFrames: FeatureLiveFrameUse?

    public init(authorization: FeatureToolAuthorization? = nil, liveFrames: FeatureLiveFrameUse? = nil) {
        self.authorization = authorization
        self.liveFrames = liveFrames
    }
}

/// The authorization the host must obtain from the user before a call.
///
/// On the wire it is an object with a `kind`. Decoding fails on an unknown kind,
/// a missing field, or a blank text: the host cannot ask for something it cannot
/// show.
public enum FeatureToolAuthorization: Codable, Hashable, Sendable {
    /// An operation of the feature: `title` names it and `command` is the exact
    /// operation the user approves.
    case operation(title: String, command: String, destructive: Bool)
    /// A shell command, which follows the host's own policy for shell commands.
    case shellCommand(command: String)

    private enum Kind: String, Codable {
        case operation, shellCommand
    }

    private enum CodingKeys: String, CodingKey {
        case kind, title, command, destructive
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String {
            let value = try container.decode(String.self, forKey: key)
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: key,
                    in: container,
                    debugDescription: "An authorization must not have a blank \(key.rawValue)."
                )
            }
            return value
        }
        switch try container.decode(Kind.self, forKey: .kind) {
        case .operation:
            self = .operation(
                title: try text(.title),
                command: try text(.command),
                destructive: try container.decode(Bool.self, forKey: .destructive)
            )
        case .shellCommand:
            self = .shellCommand(command: try text(.command))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .operation(title, command, destructive):
            try container.encode(Kind.operation, forKey: .kind)
            try container.encode(title, forKey: .title)
            try container.encode(command, forKey: .command)
            try container.encode(destructive, forKey: .destructive)
        case let .shellCommand(command):
            try container.encode(Kind.shellCommand, forKey: .kind)
            try container.encode(command, forKey: .command)
        }
    }
}

/// How a call depends on the frames of a live capture opened by a tool that
/// declares `ToolHostContract.liveFrames`.
public struct FeatureLiveFrameUse: Codable, Hashable, Sendable {
    /// The call is meaningful only with an active capture that has delivered a
    /// frame, for example because its coordinates refer to that frame.
    public let requiresActiveCapture: Bool
    /// The call may change what the capture shows, so the frames that precede
    /// its end are stale.
    public let mayChangeFrames: Bool

    public init(requiresActiveCapture: Bool, mayChangeFrames: Bool) {
        self.requiresActiveCapture = requiresActiveCapture
        self.mayChangeFrames = mayChangeFrames
    }
}
