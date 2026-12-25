import Foundation

/// A request sent over the private, session-scoped JSON-lines transport used by
/// opt-in feature executables. Invoke requests carry the same argument bytes a
/// one-shot `--invoke` process receives on stdin; response framing remains
/// separate so the public feature command protocol stays unchanged.
public struct FeaturePersistentRequest: Codable, Sendable {
    public enum Operation: String, Codable, Sendable {
        case listTools
        case invoke
        /// Asks for the preflight of the invocation the other fields describe.
        /// Sent only for a tool whose `hostContract` has `requiresPreflight`: a
        /// feature that predates this operation declares no such tool.
        case preflight
        case shutdown
        /// Asks to stop the request whose `id` this frame carries. The frame has
        /// no answer of its own: that request still gets its one response, or an
        /// error. A feature that predates this operation skips the frame.
        case cancel
    }

    public let id: UUID
    public let operation: Operation
    public let toolName: String?
    public let workingDirectoryPath: String?
    /// Host metadata outside the tool arguments. Absent on legacy frames and one-shot calls.
    public let hostGatedToolName: String?
    /// Whether the host consumes `FeaturePersistentEvent` lines. Host metadata
    /// outside the tool arguments; absent (nil, not encoded) on legacy frames and
    /// on hosts that do not handle events.
    public let hostAcceptsEvents: Bool?
    /// Host-assigned identity shared by the requests of one event stream.
    /// Independent of the request ID and never part of the tool arguments.
    public let eventStreamID: UUID?
    public let inputData: Data?

    public init(
        id: UUID = UUID(),
        operation: Operation,
        toolName: String? = nil,
        workingDirectoryPath: String? = nil,
        inputData: Data? = nil
    ) {
        self.init(
            id: id,
            operation: operation,
            toolName: toolName,
            workingDirectoryPath: workingDirectoryPath,
            inputData: inputData,
            hostGatedToolName: nil,
            hostAcceptsEvents: nil
        )
    }

    public init(
        id: UUID = UUID(),
        operation: Operation,
        toolName: String? = nil,
        workingDirectoryPath: String? = nil,
        inputData: Data? = nil,
        hostGatedToolName: String?
    ) {
        self.init(
            id: id,
            operation: operation,
            toolName: toolName,
            workingDirectoryPath: workingDirectoryPath,
            inputData: inputData,
            hostGatedToolName: hostGatedToolName,
            hostAcceptsEvents: nil
        )
    }

    public init(
        id: UUID = UUID(),
        operation: Operation,
        toolName: String? = nil,
        workingDirectoryPath: String? = nil,
        inputData: Data? = nil,
        hostGatedToolName: String?,
        hostAcceptsEvents: Bool?,
        eventStreamID: UUID? = nil
    ) {
        self.id = id
        self.operation = operation
        self.toolName = toolName
        self.workingDirectoryPath = workingDirectoryPath
        self.inputData = inputData
        self.hostGatedToolName = hostGatedToolName
        self.hostAcceptsEvents = hostAcceptsEvents
        self.eventStreamID = eventStreamID
    }
}

/// One JSON-lines response from an opt-in persistent feature process.
///
/// `responseData` is the exact JSON response payload of the equivalent
/// one-shot feature command, including its newline when present. Keeping it as
/// opaque bytes isolates this private framing from every existing public
/// feature response format.
public struct FeaturePersistentResponse: Codable, Sendable {
    public let id: UUID
    public let responseData: Data?
    public let error: String?

    public init(id: UUID, responseData: Data?, error: String? = nil) {
        self.id = id
        self.responseData = responseData
        self.error = error
    }
}

/// Error emitted by the generic persistent process client. Stderr is retained
/// as a bounded diagnostic tail so an unexpected EOF or child crash remains
/// actionable without allowing an untrusted process to consume unbounded RAM.
public struct FeaturePersistentProcessError: LocalizedError, Sendable {
    public enum Kind: String, Sendable {
        case unavailable
        case closed
        case timedOut
        case malformedResponse
        case remote
    }

    public let kind: Kind
    public let message: String
    public let stderr: String

    public init(kind: Kind, message: String, stderr: String = "") {
        self.kind = kind
        self.message = message
        self.stderr = stderr
    }

    public var errorDescription: String? {
        guard !stderr.isEmpty else {
            return message
        }
        return "\(message)\nstderr:\n\(stderr)"
    }
}
