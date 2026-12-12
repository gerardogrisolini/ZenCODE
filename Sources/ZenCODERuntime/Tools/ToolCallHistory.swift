//
//  ToolCallHistory.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The recent tool calls of each session, kept in memory for the terminal's
//  `/tools logs` viewer.
//

import Foundation
import Synchronization
import ToolCore

/// The typed metadata of the error a tool call threw, redacted and bounded
/// (``ToolCallHistory``): its type, domain, code, descriptions, and the tree
/// of its underlying errors, at most
/// ``ToolCallHistory/maximumUnderlyingErrorDepth`` levels deep and
/// ``ToolCallHistory/maximumUnderlyingErrorsPerError`` wide.
struct ToolExecutionErrorMetadata: Encodable, Sendable, Equatable {
    let type: String
    let domain: String
    let code: Int
    let message: String
    let debugDescription: String
    let failureReason: String?
    let recoverySuggestion: String?
    let underlyingErrors: [ToolExecutionErrorMetadata]
}

/// One tool call of a ``ToolCallHistory``, as the executor ran it.
///
/// Every text is redacted (``ZenSecretRedactor``, and sensitive argument keys
/// replaced whole) and bounded when the entry is made; nothing of the output
/// of a call that succeeded is kept. The entry carries no terminal styling:
/// a viewer still treats its text as untrusted.
///
/// Only what the terminal's viewer reads is `package`: the time, the tool, its
/// arguments, the duration, and the status. The rest is `internal`, and
/// reaches a viewer through the encoded entry.
package struct ToolCallHistoryEntry: Encodable, Sendable, Equatable {
    /// When the call ended.
    package let date: Date
    package let tool: String
    package let toolCallID: String
    /// The arguments of the call, sensitive keys and secrets redacted; a
    /// string, cut at 4,096 characters, when they take more than 4,096 bytes
    /// once encoded.
    package let arguments: JSONValue
    let agentID: String?
    let agentName: String?
    let isSubAgent: Bool
    let model: String
    /// The session that ran the call: for a delegated agent its own private
    /// session (`<agent id>_session`), never the one the operator reads.
    let sessionID: String?
    /// The root session that owns the call, kept only when it differs from
    /// ``sessionID``: a delegated agent, nested ones included.
    let rootSessionID: String?
    let workingDirectory: String
    package let status: DirectAgentToolResult.Status
    package let durationMilliseconds: Int64?
    /// The summary of the result, redacted and cut at 2,048 characters.
    let summary: String
    /// For a failed call only
    /// (``ToolRenderingPolicy/toolResultIsFailure(for:result:)``): the
    /// description of its error, which is the output of the call without its
    /// leading and trailing whitespace, or the summary when the output is
    /// empty, redacted and cut at
    /// ``ToolCallHistory/maximumErrorDescriptionCharacters``. A result summary
    /// keeps only the first line of an output (`exit_code: 1` for a failed
    /// `local.exec`, `Tool error:` for an MCP error), so the description is
    /// what says why the call failed.
    let errorDescription: String?
    /// The metadata of the error the call threw, when it threw one.
    let error: ToolExecutionErrorMetadata?

    private enum CodingKeys: String, CodingKey {
        case tool, toolCallID, arguments, agentID, agentName, isSubAgent, model
        case sessionID, rootSessionID, workingDirectory, status, durationMilliseconds
        case summary, errorDescription, error
    }

    /// The entry as a JSON object, without its ``date``: an absent value has
    /// no key, and ``status`` is its raw value.
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tool, forKey: .tool)
        try container.encode(toolCallID, forKey: .toolCallID)
        try container.encode(arguments, forKey: .arguments)
        try container.encodeIfPresent(agentID, forKey: .agentID)
        try container.encodeIfPresent(agentName, forKey: .agentName)
        try container.encode(isSubAgent, forKey: .isSubAgent)
        try container.encode(model, forKey: .model)
        try container.encodeIfPresent(sessionID, forKey: .sessionID)
        try container.encodeIfPresent(rootSessionID, forKey: .rootSessionID)
        try container.encode(workingDirectory, forKey: .workingDirectory)
        try container.encode(status.rawValue, forKey: .status)
        try container.encodeIfPresent(durationMilliseconds, forKey: .durationMilliseconds)
        try container.encode(summary, forKey: .summary)
        try container.encodeIfPresent(errorDescription, forKey: .errorDescription)
        try container.encodeIfPresent(error, forKey: .error)
    }
}

/// The recent tool calls of each session of a process, in memory only.
///
/// `DirectToolExecutor` records every call it runs here, so the terminal's
/// `/tools logs` can show the calls of the session it displays. Nothing is
/// written to disk, to the system log, or to any other process: the history
/// lasts as long as its owner. Only the terminal's `AgentCoreSessionRunner`
/// owns one (the only reader of it): it keeps it for its whole life, so it
/// survives the backend rebuilt for a model, agent, or working-directory
/// change; the coordinator's executor and every executor of its delegated
/// agents, nested ones included, record in it (it travels with the
/// ``AgentRuntimeConfiguration`` of their backend), so the calls of an agent
/// stay after the agent closed. An executor without one records nothing.
///
/// A call belongs to one session (``owner(sessionID:rootSessionID:)``): the
/// root session of its executor when it differs from the session that ran it
/// (a delegated agent runs in a private session of its own), otherwise that
/// session. A call without a non-blank session ID is not kept.
///
/// Memory is bounded twice: each session keeps its latest
/// ``maximumEntriesPerSession`` calls, and the history keeps the sessions
/// written most recently, ``maximumSessions`` at most (a long-running process
/// may serve many sessions). That is 3,200 calls at most, each bounded in
/// size. Every limit counts Swift `Character`s, not bytes, and a text cut at
/// its limit ends with `…`: arguments of 4,096 characters (a JSON value of at
/// most 4,096 bytes once encoded, otherwise a string cut at 4,096 characters),
/// an error description of 8,192, a summary of 2,048, a working directory of
/// 4,096, a model of 1,024, and the other identity fields (tool, call ID,
/// agent ID and name, session IDs) of 512, plus the metadata of a thrown
/// error: its type and domain of 1,024, its message and debug description of
/// 4,096, its failure reason and recovery suggestion of 2,048, and its tree of
/// underlying errors, ``maximumUnderlyingErrorDepth`` levels deep and
/// ``maximumUnderlyingErrorsPerError`` wide at most.
///
/// Recording is cheap and never blocks on anything but a short lock: no
/// process, no I/O.
final class ToolCallHistory: Sendable {
    /// The most calls kept per session; a new call drops the oldest one.
    static let maximumEntriesPerSession = 100
    /// The most sessions kept; a call of a new session drops the session
    /// written least recently, with its calls.
    static let maximumSessions = 32
    /// The longest error description an entry keeps, in characters.
    static let maximumErrorDescriptionCharacters = 8_192
    /// The most levels of underlying errors an entry keeps below a thrown
    /// error.
    static let maximumUnderlyingErrorDepth = 4
    /// The most underlying errors an entry keeps of one error: the first ones
    /// of `NSUnderlyingErrorKey`, then of `NSMultipleUnderlyingErrors`.
    static let maximumUnderlyingErrorsPerError = 4
    /// The most Unicode scalars of an error description that are redacted.
    /// ``ZenSecretRedactor`` replaces a text of more than 64 KiB wholesale
    /// with its placeholder, so a longer output is cut first: 4 bytes per
    /// scalar keep this bound within that limit.
    private static let maximumRedactedDescriptionScalars = 16_384
    /// The longest session ID an entry shows, in characters.
    private static let maximumSessionIDCharacters = 512

    private struct Session {
        var entries: [ToolCallHistoryEntry] = []
        /// The ``State/writes`` count of the last call recorded.
        var lastWrite: UInt64 = 0

        /// Appends `entry`, written at `write`, dropping the oldest call past
        /// ``maximumEntriesPerSession``.
        mutating func append(_ entry: ToolCallHistoryEntry, write: UInt64) {
            entries.append(entry)
            if entries.count > ToolCallHistory.maximumEntriesPerSession {
                entries.removeFirst(entries.count - ToolCallHistory.maximumEntriesPerSession)
            }
            lastWrite = write
        }
    }

    private struct State {
        var sessions: [String: Session] = [:]
        /// The calls recorded so far, which orders the sessions by their last
        /// write.
        var writes: UInt64 = 0
    }

    private let state = Mutex(State())

    init() {}

    /// The calls of `sessionID`, the oldest first, at most
    /// ``maximumEntriesPerSession``: its own and those of its delegated
    /// agents, never another session's. None for a blank ID.
    func entries(sessionID: String) -> [ToolCallHistoryEntry] {
        guard let key = sessionID.nilIfBlank else { return [] }
        return state.withLock { $0.sessions[key]?.entries ?? [] }
    }

    /// The session that owns a call run in `sessionID` by an executor whose
    /// root session is `rootSessionID` (the executor's
    /// `sharedChatRootSessionID`): the root when it is not blank and differs
    /// from `sessionID`, which is the case of a delegated agent (nested or
    /// closed alike); otherwise `sessionID`. `nil` when neither is a non-blank
    /// ID, and the call is not kept.
    static func owner(sessionID: String?, rootSessionID: String?) -> String? {
        let session = sessionID?.nilIfBlank
        if let root = rootSessionID?.nilIfBlank, root != session {
            return root
        }
        return session
    }

    /// Records one call run by an executor with `context` in `sessionID`,
    /// under its owner (``owner(sessionID:rootSessionID:)``); does nothing
    /// when the call has none.
    func record(
        context: ToolExecutionContext,
        sessionID: String?,
        rootSessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        result: DirectAgentToolResult,
        duration: Duration?,
        error: Error?,
        date: Date = Date()
    ) {
        guard let owner = Self.owner(sessionID: sessionID, rootSessionID: rootSessionID) else {
            return
        }
        append(
            Self.makeEntry(
                context: context,
                sessionID: sessionID,
                rootSessionID: rootSessionID,
                toolCall: toolCall,
                workingDirectory: workingDirectory,
                result: result,
                duration: duration,
                error: error,
                date: date
            ),
            owner: owner
        )
    }

    /// Appends `entry` to the calls of `owner`, dropping its oldest call past
    /// ``maximumEntriesPerSession`` and, for a session not kept yet, the
    /// session written least recently past ``maximumSessions``. The session
    /// dropped leaves the lock before it is released, so a call never frees up
    /// to 100 entries while it holds it.
    func append(_ entry: ToolCallHistoryEntry, owner: String) {
        guard let key = owner.nilIfBlank else { return }
        let dropped: Session? = state.withLock { state in
            state.writes &+= 1
            let write = state.writes
            var dropped: Session?
            if state.sessions[key] == nil,
               state.sessions.count >= Self.maximumSessions,
               let oldest = state.sessions.min(by: { $0.value.lastWrite < $1.value.lastWrite })?.key {
                dropped = state.sessions.removeValue(forKey: oldest)
            }
            state.sessions[key, default: Session()].append(entry, write: write)
            return dropped
        }
        withExtendedLifetime(dropped) {}
    }

    /// The entry of one call, redacted and bounded.
    ///
    /// The identity fields are redacted and cut (512 characters, 1,024 for the
    /// model, 4,096 for the working directory), the summary at 2,048. A call
    /// that failed, as ``ToolRenderingPolicy/toolResultIsFailure(for:result:)``
    /// decides it (a status other than completed, a `Tool error:` output, or a
    /// `local.exec` that ended with a non-zero exit code), also keeps the
    /// description of its error (``ToolCallHistoryEntry/errorDescription``).
    /// `rootSessionID` is kept only when it differs from `sessionID`.
    static func makeEntry(
        context: ToolExecutionContext,
        sessionID: String?,
        rootSessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        result: DirectAgentToolResult,
        duration: Duration?,
        error: Error?,
        date: Date = Date()
    ) -> ToolCallHistoryEntry {
        let shownSession = shownSessionID(sessionID)
        let isFailure = ToolRenderingPolicy.toolResultIsFailure(for: toolCall, result: result)
        return ToolCallHistoryEntry(
            date: date,
            tool: limitedRedactedText(toolCall.name, maximumCharacters: 512),
            toolCallID: limitedRedactedText(toolCall.id, maximumCharacters: 512),
            arguments: redactedArguments(of: toolCall),
            agentID: context.agentID.map { limitedRedactedText($0, maximumCharacters: 512) },
            agentName: context.agentName.map { limitedRedactedText($0, maximumCharacters: 512) },
            isSubAgent: context.isSubAgent,
            model: limitedRedactedText(context.modelID ?? "unknown", maximumCharacters: 1_024),
            sessionID: shownSession,
            rootSessionID: shownSessionID(rootSessionID).flatMap { $0 == shownSession ? nil : $0 },
            workingDirectory: limitedRedactedText(
                workingDirectory.standardizedFileURL.path,
                maximumCharacters: 4_096
            ),
            status: result.status,
            durationMilliseconds: duration.map(milliseconds(from:)),
            summary: limitedRedactedText(result.summary, maximumCharacters: 2_048),
            errorDescription: isFailure ? errorDescription(of: result) : nil,
            error: error.map { errorMetadata(for: $0) }
        )
    }

    /// `sessionID` as an entry shows it: redacted and limited, `nil` when it
    /// is blank. Only for display: the owner of a call is keyed by its ID,
    /// never redacted or cut (``owner(sessionID:rootSessionID:)``).
    private static func shownSessionID(_ sessionID: String?) -> String? {
        sessionID?.nilIfBlank.map {
            limitedRedactedText($0, maximumCharacters: maximumSessionIDCharacters)
        }
    }

    /// The description of the error of a failed `result`: its output without
    /// the leading and trailing whitespace, or its summary when the output is
    /// empty, redacted, then cut at ``maximumErrorDescriptionCharacters``
    /// with `…`. It is redacted before that cut, so that a secret is never
    /// left half-cut and therefore unrecognizable.
    private static func errorDescription(of result: DirectAgentToolResult) -> String {
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = output.isEmpty ? result.summary : output
        let scalars = source.unicodeScalars
        let head = String(String.UnicodeScalarView(scalars.prefix(maximumRedactedDescriptionScalars)))
        let redacted = ZenSecretRedactor.redact(head)
        let wasCut = scalars.count > maximumRedactedDescriptionScalars
        guard wasCut || redacted.count > maximumErrorDescriptionCharacters else {
            return redacted
        }
        return String(redacted.prefix(maximumErrorDescriptionCharacters)) + "…"
    }

    /// The arguments of `toolCall`, redacted: a JSON value, or, when it takes
    /// more than 4,096 bytes once encoded, the string of its encoding cut at
    /// 4,096 characters. The value is rebuilt from the call's arguments
    /// object, whose non-finite numbers `JSONValue(jsonObject:)` makes `null`,
    /// so it always encodes.
    private static func redactedArguments(of toolCall: DirectAgentToolCall) -> JSONValue {
        let arguments = JSONValue.object(toolCall.argumentsObject.mapValues { JSONValue(jsonObject: $0) })
        let redactedValue = redactJSON(arguments, key: nil)
        guard let redactedData = try? JSONEncoder().encode(redactedValue),
              redactedData.count > 4_096 else {
            return redactedValue
        }
        return .string(
            limitedText(
                String(decoding: redactedData, as: UTF8.self),
                maximumCharacters: 4_096
            )
        )
    }

    private static func redactJSON(_ value: JSONValue, key: String?) -> JSONValue {
        if let key, isSensitiveKey(key) {
            return .string(ZenSecretRedactor.placeholder)
        }
        switch value {
        case let .object(dictionary):
            var redacted: [String: JSONValue] = [:]
            for (nestedKey, nestedValue) in dictionary {
                redacted[nestedKey] = redactJSON(nestedValue, key: nestedKey)
            }
            return .object(redacted)
        case let .array(array):
            return .array(array.map { redactJSON($0, key: nil) })
        case let .string(string):
            return .string(ZenSecretRedactor.redact(string))
        case .number, .bool, .null:
            return value
        }
    }

    private static func isSensitiveKey(_ key: String) -> Bool {
        let normalized = key.lowercased().filter(\.isLetter)
        return [
            "authorization", "cookie", "password", "passwd", "passphrase",
            "secret", "token", "apikey", "credential", "privatekey", "sessionid"
        ].contains { normalized.contains($0) }
    }

    private static func limitedRedactedText(
        _ text: String,
        maximumCharacters: Int
    ) -> String {
        limitedText(ZenSecretRedactor.redact(text), maximumCharacters: maximumCharacters)
    }

    private static func limitedText(
        _ text: String,
        maximumCharacters: Int
    ) -> String {
        guard text.count > maximumCharacters else { return text }
        return String(text.prefix(maximumCharacters)) + "…"
    }

    private static func milliseconds(from duration: Duration) -> Int64 {
        let components = duration.components
        let milliseconds = components.seconds * 1_000
            + components.attoseconds / 1_000_000_000_000_000
        return max(0, milliseconds)
    }

    /// The metadata of `error`, redacted and bounded: its underlying errors
    /// (the one of `NSUnderlyingErrorKey`, then those of
    /// `NSMultipleUnderlyingErrors`) are kept up to
    /// ``maximumUnderlyingErrorsPerError`` of them for each error and
    /// `remainingDepth` levels down.
    private static func errorMetadata(
        for error: Error,
        remainingDepth: Int = ToolCallHistory.maximumUnderlyingErrorDepth
    ) -> ToolExecutionErrorMetadata {
        let nsError = error as NSError
        let underlying: [Error]
        if remainingDepth > 0 {
            var candidates: [Error] = []
            if let single = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
                candidates.append(single)
            }
            if let multiple = nsError.userInfo["NSMultipleUnderlyingErrors"] as? [Error] {
                candidates.append(contentsOf: multiple)
            }
            underlying = Array(candidates.prefix(maximumUnderlyingErrorsPerError))
        } else {
            underlying = []
        }
        return ToolExecutionErrorMetadata(
            type: limitedRedactedText(
                String(reflecting: type(of: error)),
                maximumCharacters: 1_024
            ),
            domain: limitedRedactedText(nsError.domain, maximumCharacters: 1_024),
            code: nsError.code,
            message: limitedRedactedText(error.localizedDescription, maximumCharacters: 4_096),
            debugDescription: limitedRedactedText(
                String(reflecting: error),
                maximumCharacters: 4_096
            ),
            failureReason: nsError.localizedFailureReason.map {
                limitedRedactedText($0, maximumCharacters: 2_048)
            },
            recoverySuggestion: nsError.localizedRecoverySuggestion.map {
                limitedRedactedText($0, maximumCharacters: 2_048)
            },
            underlyingErrors: underlying.map {
                errorMetadata(for: $0, remainingDepth: remainingDepth - 1)
            }
        )
    }
}
