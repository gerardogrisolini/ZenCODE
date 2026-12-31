//
//  ZenCODEHeadlessJSONLProtocol.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The stable machine-readable protocol for one headless JSONL run.
///
/// Every record contains `schema_version`, `type`, and the opaque `run_id`.
/// The protocol deliberately exposes only lifecycle and tool identity: prompts,
/// arguments, thinking, diagnostics, tool output, summaries, and attachments
/// never cross this boundary.
public enum ZenCODEHeadlessJSONLProtocol {
    public static let schemaVersion = 1

    /// The closed set of public error categories. Machine consumers match on
    /// these stable identifiers; the raw error is never exposed verbatim.
    public enum ErrorCategory: String, Sendable, CaseIterable {
        case configuration
        case provider
        case runtime
    }

    public struct PublicError: Error, Sendable, CustomStringConvertible {
        let category: ErrorCategory
        let publicMessage: String

        init(category: ErrorCategory, publicMessage: String) {
            self.category = category
            self.publicMessage = publicMessage
        }

        public var description: String {
            publicMessage
        }
    }

    /// The stable wording for each public error condition. Values derived from
    /// a failing error (descriptions, diagnostics, URLs, file paths) are never
    /// serialized: they are classified into one of these categories first.
    public enum PublicErrorMessages {
        public static let invalidArguments = "Invalid command-line arguments."
        public static let noPrompt = "No prompt provided. Pass text after -p/--prompt."
        public static let noResponse = "The backend produced no assistant text."
        /// Deliberately generic: it never carries the prompt file path.
        public static let invalidPromptFile = "The prompt file is missing, unreadable, empty, or not UTF-8 text."
        public static let cancelled = "The headless run was cancelled."
        public static let turnFailed = "The headless run failed."
        public static let teardownFailed = "The session could not be finalized cleanly."
        public static let unknownError = "An unexpected error interrupted the run."
        /// The startup gate stopped the run: ZenCODE has no usable
        /// configuration yet (``ZenCODESetupRequirement/NotConfiguredError``).
        public static let notConfigured = ZenCODESetupRequirement.notConfiguredMessage

        /// ZenCODE is configured, but the secret store of the system does not give
        /// it the API keys and sign-ins now, or not to this program
        /// (`AgentSettingsSecretsError.unavailable` and `.notSaved`).
        public static let secretsUnavailable =
            "The saved API keys and sign-ins cannot be read. Open `zen` once in a terminal to allow it, or run `zen --doctor`."

        /// The secret store cannot give them back (`.unreadable` and
        /// `.undecryptable`): only the setup goes on from there.
        public static let secretsUnreadable =
            "The saved API keys and sign-ins can no longer be read from the secret store. Run `zen --setup` to recover or replace them."

        /// macOS: cron started the run, and the user has no login session where it
        /// could run (`ZenCronSessionError`).
        public static let sessionUnavailable =
            "Log in to the Mac: what cron starts needs your session. This run did not start."

        /// The backend-facing equivalent of `invalidArguments`, preserving the
        /// legacy distinction between a syntactic and a semantic configuration
        /// failure at this boundary.
        public static let invalidConfiguration = "The ZenCODE configuration is invalid or incomplete."
    }

    public static func runStarted(runID: String) -> JSONValue {
        record(type: "run.started", runID: runID)
    }

    public static func toolStarted(
        runID: String,
        toolCall: DirectAgentToolCall
    ) -> JSONValue {
        record(
            type: "tool.started",
            runID: runID,
            values: [
                "id": .string(toolCall.id),
                "name": .string(toolCall.name)
            ]
        )
    }

    public static func toolCompleted(
        runID: String,
        toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult
    ) -> JSONValue {
        record(
            type: "tool.completed",
            runID: runID,
            values: [
                "id": .string(toolCall.id),
                "name": .string(toolCall.name),
                "status": .string(result.status.rawValue)
            ]
        )
    }

    public static func messageCompleted(
        runID: String,
        text: String
    ) -> JSONValue {
        record(
            type: "message.completed",
            runID: runID,
            values: ["text": .string(text)]
        )
    }

    public static func runCompleted(runID: String) -> JSONValue {
        record(
            type: "run.completed",
            runID: runID,
            values: ["status": .string("completed")]
        )
    }

    static func error(
        runID: String,
        category: ErrorCategory,
        message: String
    ) -> JSONValue {
        record(
            type: "error",
            runID: runID,
            values: [
                "category": .string(category.rawValue),
                "message": .string(message)
            ]
        )
    }

    /// Maps a failing error to the public, redacted error record. The error's
    /// own description is never serialized: only the stable public wording for
    /// its closed category is emitted.
    public static func error(runID: String, _ error: Error) -> JSONValue {
        let classified = classify(error)
        return Self.error(
            runID: runID,
            category: classified.category,
            message: classified.publicMessage
        )
    }

    /// The public, redacted error for a failing error. Use this instead of
    /// reading `localizedDescription` at the CLI boundary.
    public static func publicError(for error: Error) -> PublicError {
        if let error = error as? PublicError {
            return error
        }
        if let runnerError = error as? ZenCODEHeadlessRunnerError {
            switch runnerError {
            case .noPrompt:
                return PublicError(
                    category: .configuration,
                    publicMessage: PublicErrorMessages.noPrompt
                )
            case .noResponse:
                return PublicError(
                    category: .runtime,
                    publicMessage: PublicErrorMessages.noResponse
                )
            }
        }
        if error is ZenCODEPromptFileError {
            return PublicError(
                category: .configuration,
                publicMessage: PublicErrorMessages.invalidPromptFile
            )
        }
        if error is ZenCODESetupRequirement.NotConfiguredError {
            return PublicError(
                category: .configuration,
                publicMessage: PublicErrorMessages.notConfigured
            )
        }
        if let error = error as? AgentConfigurationError {
            return PublicError(
                category: .configuration,
                publicMessage: Self.publicMessage(forConfigurationError: error)
            )
        }
        if let error = error as? AgentSettingsSecretsError {
            let message = switch error {
            case .unreadable, .undecryptable: PublicErrorMessages.secretsUnreadable
            case .unavailable, .notSaved: PublicErrorMessages.secretsUnavailable
            }
            return PublicError(category: .configuration, publicMessage: message)
        }
        #if os(macOS)
        if let error = error as? ZenCronSessionError, error == .noSession {
            return PublicError(
                category: .runtime,
                publicMessage: PublicErrorMessages.sessionUnavailable
            )
        }
        #endif
        if error is AgentProfileStoreError || error is AgentSettingsManifestStoreError {
            return PublicError(
                category: .configuration,
                publicMessage: PublicErrorMessages.invalidConfiguration
            )
        }
        if error is CancellationError {
            return PublicError(
                category: .runtime,
                publicMessage: PublicErrorMessages.cancelled
            )
        }
        if error is ZenCODEHeadlessTeardownError {
            return PublicError(
                category: .runtime,
                publicMessage: PublicErrorMessages.teardownFailed
            )
        }
        if error is URLError || error is RemoteTransportError {
            return PublicError(
                category: .provider,
                publicMessage: PublicErrorMessages.unknownError
            )
        }
        return PublicError(
            category: .runtime,
            publicMessage: PublicErrorMessages.unknownError
        )
    }

    private static func publicMessage(forConfigurationError error: AgentConfigurationError) -> String {
        switch error {
        case let .missingValue(option) where option == "--prompt" || option == "-p":
            return PublicErrorMessages.noPrompt
        case .missingValue:
            return PublicErrorMessages.invalidArguments
        case .conflictingOptions, .invalidValue, .unknownArgument:
            return PublicErrorMessages.invalidArguments
        case .unknownAgent:
            return PublicErrorMessages.invalidConfiguration
        }
    }

    private static func classify(_ error: Error) -> PublicError {
        publicError(for: error)
    }

    /// Writes one framed record (payload and terminating LF) as a single
    /// serialized write. It is used at CLI boundaries before a live writer
    /// exists; stdout receives a complete JSON Lines record, never a payload
    /// and framing byte in separate writes.
    public static func writeFramedRecord(
        _ record: JSONValue,
        to output: FileHandle = AgentOutput.standardOutput
    ) {
        guard let data = framedRecordData(record) else {
            return
        }
        output.write(data)
    }

    /// Convenience overload that redacts and frames a failing error as the
    /// terminal record of a run without a live writer.
    public static func writeFramedError(
        _ error: Error,
        runID: String = UUID().uuidString,
        to output: FileHandle = AgentOutput.standardOutput
    ) {
        writeFramedRecord(Self.error(runID: runID, error), to: output)
    }

    /// The exact bytes `writeFramedRecord(_:to:)` writes, for a caller that
    /// captures the output instead of printing it (mail delivery of a
    /// scheduled run). Nil when the record cannot be encoded, in which case
    /// nothing is written either.
    static func framedRecordData(_ record: JSONValue) -> Data? {
        guard var data = try? encoded(record) else {
            return nil
        }
        data.append(0x0A)
        return data
    }

    /// The exact bytes `writeFramedError(_:runID:to:)` writes.
    static func framedErrorData(_ error: Error) -> Data? {
        framedRecordData(Self.error(runID: UUID().uuidString, error))
    }

    /// Converts a protocol object to compact UTF-8. The writer adds the LF
    /// framing byte after this payload.
    public static func encoded(_ value: JSONValue) throws -> Data {
        try value.jsonData(outputFormatting: [.withoutEscapingSlashes])
    }

    /// Maps only protocol-approved runtime events. All other internal events
    /// intentionally return `nil` and are ignored by the writer.
    public static func record(
        for event: DirectAgentEvent,
        runID: String
    ) -> JSONValue? {
        switch event {
        case let .toolCallStarted(toolCall):
            return toolStarted(runID: runID, toolCall: toolCall)
        case let .toolCallCompleted(toolCall, result):
            return toolCompleted(runID: runID, toolCall: toolCall, result: result)
        case .status, .engineStarting, .diagnostic, .thought, .modelLoaded, .metrics,
             .contextWindow, .contextCompacted, .subscriptionUsage, .content,
             .toolCallPreview, .sessionSnapshot:
            return nil
        case .turnEnded:
            // A successful turn is emitted by `runCompleted(runID:)` only after
            // the runner has supplied and validated its non-empty final text.
            // Failed/cancelled turn outcomes are converted by the writer to a
            // terminal error record.
            return nil
        }
    }

    private static func record(
        type: String,
        runID: String,
        values: [String: JSONValue] = [:]
    ) -> JSONValue {
        var object = values
        object["schema_version"] = .number(Double(schemaVersion))
        object["type"] = .string(type)
        object["run_id"] = .string(runID)
        return .object(object)
    }
}

/// Actor-isolated, ordered writer for headless JSON Lines records.
///
/// A sink receives one complete compact JSON record including its trailing LF.
/// Consequently every sink invocation corresponds exactly to the single write
/// performed in production and tests can assert framing without a special path.
public actor ZenCODEHeadlessJSONLWriter {
    public typealias Sink = @Sendable (Data) -> Void

    public let runID: String
    private let sink: Sink
    private var isClosed = false
    private var startedRecordWritten = false
    private var terminalRecordWritten = false
    private var pendingTurnFailure: (
        category: ZenCODEHeadlessJSONLProtocol.ErrorCategory,
        message: String
    )?

    public init(runID: String = UUID().uuidString, sink: Sink? = nil) {
        self.runID = runID
        self.sink = sink ?? { data in
            AgentOutput.standardOutput.write(data)
        }
    }

    public func start() {
        guard !isClosed, !terminalRecordWritten, !startedRecordWritten else { return }
        startedRecordWritten = true
        write(record: ZenCODEHeadlessJSONLProtocol.runStarted(runID: runID))
    }

    public func write(event: DirectAgentEvent) {
        guard !isClosed, !terminalRecordWritten else { return }
        if let record = ZenCODEHeadlessJSONLProtocol.record(for: event, runID: runID) {
            write(record: record)
            return
        }
        guard case let .turnEnded(outcome) = event else {
            // Keep status, content, thinking, diagnostics, metrics, context,
            // usage, model-load, snapshots and all future internal events off
            // the public JSONL wire until explicitly approved by the protocol
            // mapper.
            return
        }

        // A failed/cancelled `sendPrompt` is followed by a thrown underlying
        // error. Defer the terminal record so the catch path can preserve its
        // provider/runtime category.
        switch outcome.status {
        case .completed:
            // The terminal marker is emitted by `write(result:)` only after the
            // runner has supplied and validated its non-empty final text.
            break
        case .cancelled:
            pendingTurnFailure = (
                category: .runtime,
                message: ZenCODEHeadlessJSONLProtocol.PublicErrorMessages.cancelled
            )
        case .failed:
            pendingTurnFailure = (
                category: .runtime,
                message: ZenCODEHeadlessJSONLProtocol.PublicErrorMessages.turnFailed
            )
        }
    }

    /// Emits the final text and successful completion marker. The runner calls
    /// this only after checking that the response text is not empty.
    public func write(result response: DirectAgentResponse) {
        guard !isClosed, !terminalRecordWritten, pendingTurnFailure == nil else { return }
        guard !response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        write(record: ZenCODEHeadlessJSONLProtocol.messageCompleted(
            runID: runID,
            text: response.text
        ))
        write(record: ZenCODEHeadlessJSONLProtocol.runCompleted(runID: runID))
        terminalRecordWritten = true
    }

    public func write(error: Error) {
        guard !isClosed, !terminalRecordWritten else { return }
        let classified = ZenCODEHeadlessJSONLProtocol.publicError(for: error)
        pendingTurnFailure = nil
        writeTerminalError(
            category: classified.category,
            message: classified.publicMessage
        )
    }

    public func close() {
        if !terminalRecordWritten, let pendingTurnFailure {
            writeTerminalError(
                category: pendingTurnFailure.category,
                message: pendingTurnFailure.message
            )
            self.pendingTurnFailure = nil
        }
        isClosed = true
    }

    private func writeTerminalError(
        category: ZenCODEHeadlessJSONLProtocol.ErrorCategory,
        message: String
    ) {
        guard !isClosed, !terminalRecordWritten else { return }
        write(record: ZenCODEHeadlessJSONLProtocol.error(
            runID: runID,
            category: category,
            message: message
        ))
        terminalRecordWritten = true
    }

    private func write(record: JSONValue) {
        guard !isClosed,
              var data = try? ZenCODEHeadlessJSONLProtocol.encoded(record) else {
            return
        }
        data.append(0x0A)
        sink(data)
    }
}
