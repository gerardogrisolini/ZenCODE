//
//  ToolExecutionLog.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

/// Immutable identity attached to every tool execution log record.
///
/// A child backend receives its own context when it is created, so tools run by
/// delegated agents are attributed to the child rather than to the coordinator.
public struct ToolExecutionContext: Sendable, Equatable {
    public let agentID: String?
    public let agentName: String?
    public let profileID: String?
    public let profileName: String?
    /// Role of the executing agent's profile. Selects the memory graph the
    /// agent's tools address; `nil` when the agent has no profile.
    public let profileRole: AgentProfileRole?
    public let modelID: String?
    public let isSubAgent: Bool
    /// ID of the session that delegated this sub-agent with `agent.create`:
    /// the session that executed it; `nil` for a coordinator. A Builder
    /// sub-agent exposes the features it builds to that session.
    public let delegatingSessionID: String?
    /// Whether this sub-agent reads the feature exposures of
    /// `delegatingSessionID` as its own: true only for a child created with
    /// the coordinator's own profile under a restricted grant, which inherits
    /// that grant. Set by the runtime when the sub-agent is created.
    public let inheritsFeatureExposures: Bool
    /// Whether this sub-agent is the delegated coordinator of its root session
    /// (`coordinator: true` of `agent.create`): its executor keeps the `agent.*`
    /// and `tasks.*` tools of its grant, which an ordinary sub-agent's executor
    /// hides and refuses. Set by the runtime when the sub-agent is created.
    public let isDelegatedCoordinator: Bool

    public init(
        agentID: String? = nil,
        agentName: String? = nil,
        profileID: String? = nil,
        profileName: String? = nil,
        profileRole: AgentProfileRole? = nil,
        modelID: String? = nil,
        isSubAgent: Bool = false,
        delegatingSessionID: String? = nil,
        inheritsFeatureExposures: Bool = false,
        isDelegatedCoordinator: Bool = false
    ) {
        self.agentID = agentID?.nilIfBlank
        self.agentName = agentName?.nilIfBlank
        self.profileID = profileID?.nilIfBlank
        self.profileName = profileName?.nilIfBlank
        self.profileRole = profileRole
        self.modelID = modelID?.nilIfBlank
        self.isSubAgent = isSubAgent
        self.delegatingSessionID = delegatingSessionID?.nilIfBlank
        self.inheritsFeatureExposures = inheritsFeatureExposures
        self.isDelegatedCoordinator = isDelegatedCoordinator
    }

    func resolved(fallbackAgentID: String?) -> ToolExecutionContext {
        let fallbackAgentID = fallbackAgentID?.nilIfBlank
        let isSubAgent = isSubAgent || fallbackAgentID != nil
        return ToolExecutionContext(
            agentID: agentID ?? fallbackAgentID ?? (isSubAgent ? nil : "coordinator"),
            agentName: agentName ?? (isSubAgent ? nil : "coordinator"),
            profileID: self.profileID,
            profileName: self.profileName,
            profileRole: profileRole,
            modelID: modelID,
            isSubAgent: isSubAgent,
            delegatingSessionID: delegatingSessionID,
            inheritsFeatureExposures: inheritsFeatureExposures,
            isDelegatedCoordinator: isDelegatedCoordinator
        )
    }
}

struct ToolExecutionErrorMetadata: Codable, Sendable, Equatable {
    var type: String
    var domain: String
    let code: Int
    var message: String
    var debugDescription: String
    var failureReason: String?
    var recoverySuggestion: String?
    var underlyingErrors: [ToolExecutionErrorMetadata]
}

/// Codable payload written as the public message of a platform system-log entry.
/// Timestamps and process metadata are supplied by the system logger itself.
struct ToolExecutionLogEntry: Codable, Sendable, Equatable {
    let event: String
    var tool: String
    var toolCallID: String
    var arguments: JSONValue
    var agentID: String?
    var agentName: String?
    var model: String
    let isSubAgent: Bool
    /// The session that ran the call: for a delegated agent its own private
    /// session (`<agent id>_session`), never the one the operator reads.
    var sessionID: String?
    /// The root session that owns the call, written only when it differs from
    /// ``sessionID``: a delegated agent, nested ones included, even after it
    /// ended. A coordinator's record has none, and a record written before this
    /// field existed has none either; then ``sessionID`` is the owner. Optional
    /// and additive: the key is absent from every record that does not need it.
    var rootSessionID: String?
    var workingDirectory: String
    let durationMilliseconds: Int64?
    let status: String
    var summary: String
    var error: ToolExecutionErrorMetadata?

    /// The same record with another `summary`.
    func replacingSummary(_ summary: String) -> ToolExecutionLogEntry {
        var candidate = self
        candidate.summary = summary
        return candidate
    }
}

/// Emits tool execution records through the shared platform system logger.
///
/// On Apple platforms this uses Swift's ``Logger`` and Unified Logging directly
/// through ``SystemLogEmitter``; no application-owned log file, retention
/// policy, or parser is involved. The open-source Swift toolchain does not ship
/// `OSLog`, so Linux/WSL bridges to the operating system's `logger(1)` command
/// and therefore still targets syslog or the systemd journal instead of an
/// application file.
package enum ToolExecutionLog {
    package static let subsystem = SystemLogEmitter.subsystem
    package static let category = "tool-execution"

    /// Maximum UTF-8 size of the encoded message emitted to the system log.
    ///
    /// The system logger cuts a longer message, and a cut record is not valid
    /// JSON: it loses `status`, `tool` and `toolCallID` with the tail. Unified
    /// Logging keeps 1020 bytes of a public message: measured on 2026-12-04
    /// over the real records of one day, 327 of 2478 were cut at exactly 1020
    /// bytes, the longest complete record took 1014 bytes, the median 541 and
    /// the 90th percentile 687. `logger(1)` of util-linux, which Linux uses,
    /// has a default limit of 1 KiB, syslog header included. 900 bytes stays
    /// under both and leaves the margin that header needs.
    static let maximumMessageBytes = 900

    /// The longest session ID a record keeps, in characters.
    private static let maximumSessionIDCharacters = 512

    /// `sessionID` as a record spells its `sessionID` and `rootSessionID`:
    /// redacted and limited, `nil` when it is blank. The reader of the records
    /// never uses it to look a session up: it compares the session's effective
    /// ID with what a record holds, so an ID that this changes matches no
    /// record and shows none instead of widening the scope.
    private static func loggedSessionID(_ sessionID: String?) -> String? {
        sessionID?.nilIfBlank.map {
            limitedRedactedText($0, maximumCharacters: maximumSessionIDCharacters)
        }
    }

    /// The most Unicode scalars of an error description that are redacted. The
    /// message takes at most ``maximumMessageBytes`` of them, so a longer
    /// output is cut first: ``ZenSecretRedactor`` replaces a text of more than
    /// 64 KiB wholesale with its placeholder, and 4 bytes per scalar keep this
    /// bound within that limit.
    private static let maximumDescriptionScalars = 16_384

    static func record(
        context: ToolExecutionContext,
        sessionID: String?,
        rootSessionID: String? = nil,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        result: DirectAgentToolResult,
        duration: Duration?,
        error: Error? = nil
    ) {
        let entry = makeEntry(
            context: context,
            sessionID: sessionID,
            rootSessionID: rootSessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory,
            status: result.status,
            summary: result.summary,
            output: result.output,
            duration: duration,
            error: error
        )
        emit(entry)
    }

    /// The record of one tool call.
    ///
    /// `summary` is `summary` redacted and limited to 2048 characters, except
    /// for a failed call, as ``ToolRenderingPolicy/toolResultIsFailure(for:result:)``
    /// decides it (a status other than completed, a `Tool error:` output, or a
    /// `local.exec` that ended with a non-zero exit code). The first line of an
    /// output is all a result summary keeps, so for `local.exec` it would be
    /// only `exit_code: 1` and for an MCP error only `Tool error:`: a failed
    /// call logs the description of its error instead, which is `output`
    /// without its leading and trailing whitespace, or `summary` when the
    /// output is empty. It is redacted and cut to the longest prefix, ended
    /// with `…`, that keeps the uncompressed encoded entry within
    /// ``maximumMessageBytes``. The writer also compacts oversized entries at
    /// emission time, including records that were already over that budget.
    ///
    /// `rootSessionID` is the root session the call belongs to, as the executor
    /// knows it (for a delegated agent, the session that started the delegation,
    /// however deeply it is nested). The record keeps it only when it differs
    /// from `sessionID`, so a coordinator's record is unchanged.
    ///
    /// A record that exceeds that budget already with today's summary, because
    /// of long arguments or of the `error`, keeps today's summary: nothing in
    /// it could make room for the description. Nothing changes for a call that
    /// succeeded, nor in the format of the record beyond that optional key.
    static func makeEntry(
        context: ToolExecutionContext,
        sessionID: String?,
        rootSessionID: String? = nil,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        status: DirectAgentToolResult.Status,
        summary: String,
        output: String = "",
        duration: Duration?,
        error: Error?
    ) -> ToolExecutionLogEntry {
        let loggedSession = loggedSessionID(sessionID)
        let entry = ToolExecutionLogEntry(
            event: "tool_execution",
            tool: limitedRedactedText(toolCall.name, maximumCharacters: 512),
            toolCallID: limitedRedactedText(toolCall.id, maximumCharacters: 512),
            arguments: redactedArguments(toolCall.argumentsJSON),
            agentID: context.agentID.map {
                limitedRedactedText($0, maximumCharacters: 512)
            },
            agentName: context.agentName.map {
                limitedRedactedText($0, maximumCharacters: 512)
            },
            model: limitedRedactedText(
                context.modelID ?? "unknown",
                maximumCharacters: 1_024
            ),
            isSubAgent: context.isSubAgent,
            sessionID: loggedSession,
            rootSessionID: loggedSessionID(rootSessionID).flatMap { $0 == loggedSession ? nil : $0 },
            workingDirectory: limitedRedactedText(
                workingDirectory.standardizedFileURL.path,
                maximumCharacters: 4_096
            ),
            durationMilliseconds: duration.map(milliseconds(from:)),
            status: status.rawValue,
            summary: limitedRedactedText(summary, maximumCharacters: 2_048),
            error: error.map { errorMetadata(for: $0) }
        )
        let result = DirectAgentToolResult(output: output, summary: summary, status: status)
        guard ToolRenderingPolicy.toolResultIsFailure(for: toolCall, result: result) else {
            return entry
        }
        return describingError(of: result, in: entry)
    }

    /// Encodes the actual message, compacting already-redacted fields only when needed.
    static func encodedMessage(for entry: ToolExecutionLogEntry) -> String {
        var candidate = entry
        func encoded() -> String? { unrestrictedMessage(for: candidate) }
        func fits() -> Bool { encoded().map { $0.utf8.count <= maximumMessageBytes } ?? false }
        if let message = encoded(), message.utf8.count <= maximumMessageBytes { return message }

        // The only non-text payload is the arguments. If they cannot be
        // encoded, keep the rest of the record and mark the arguments omitted.
        if encoded() == nil { candidate.arguments = .string("…") }

        // Find the longest prefix that fits, accounting for JSON escaping as well
        // as UTF-8. If this field alone is insufficient, keep its cut marker and
        // continue with the next, more important field.
        func reduce(_ get: (ToolExecutionLogEntry) -> String?, _ set: (inout ToolExecutionLogEntry, String) -> Void) {
            guard !fits(), let original = get(candidate), !original.isEmpty else { return }
            set(&candidate, "…")
            guard fits() else { return }
            var low = 0
            var high = min(original.count, maximumMessageBytes)
            while low < high {
                let middle = (low + high + 1) / 2
                set(&candidate, String(original.prefix(middle)) + "…")
                if fits() { low = middle } else { high = middle - 1 }
            }
            set(&candidate, String(original.prefix(low)) + "…")
        }
        func reduceEntry(_ key: WritableKeyPath<ToolExecutionLogEntry, String>) {
            reduce({ $0[keyPath: key] }, { $0[keyPath: key] = $1 })
        }
        func reduceError(_ key: WritableKeyPath<ToolExecutionErrorMetadata, String>) {
            reduce({ $0.error?[keyPath: key] }, { $0.error?[keyPath: key] = $1 })
        }
        func reduceOptionalError(_ key: WritableKeyPath<ToolExecutionErrorMetadata, String?>) {
            reduce({ $0.error?[keyPath: key] }, { $0.error?[keyPath: key] = $1 })
        }

        reduceError(\.debugDescription)
        if !fits() { candidate.error?.underlyingErrors = [] }
        reduceOptionalError(\.recoverySuggestion)
        reduceOptionalError(\.failureReason)

        if !fits() {
            candidate.arguments = compactArguments(candidate.arguments, stringLimit: 128, collectionLimit: 16)
        }
        reduceError(\.message)
        reduceEntry(\.summary)
        reduceEntry(\.workingDirectory)
        reduceEntry(\.model)
        reduceError(\.type)
        reduceError(\.domain)
        if !fits() {
            candidate.arguments = compactArguments(candidate.arguments, stringLimit: 0, collectionLimit: 0)
        }
        reduce({ $0.agentName }, { $0.agentName = $1 })
        reduce({ $0.agentID }, { $0.agentID = $1 })
        // The owner of the record is what lets a reader show it at all, so it
        // is cut last: the private `sessionID` of a delegated agent goes first,
        // as its `rootSessionID` is the owner, and the owner after everything
        // else, `tool` included.
        if candidate.rootSessionID != nil {
            reduce({ $0.sessionID }, { $0.sessionID = $1 })
        }
        reduceEntry(\.toolCallID)
        reduceEntry(\.tool)
        reduce({ $0.sessionID }, { $0.sessionID = $1 })
        reduce({ $0.rootSessionID }, { $0.rootSessionID = $1 })
        return encoded().flatMap { $0.utf8.count <= maximumMessageBytes ? $0 : nil }
            ?? #"{"event":"tool_execution","summary":"Log metadata could not be encoded."}"#
    }

    private static func compactArguments(_ value: JSONValue, stringLimit: Int, collectionLimit: Int) -> JSONValue {
        switch value {
        case let .string(text):
            return .string(text.count > stringLimit ? String(text.prefix(stringLimit)) + "…" : text)
        case let .array(values):
            return .array(values.prefix(collectionLimit).map {
                compactArguments($0, stringLimit: stringLimit, collectionLimit: collectionLimit)
            })
        case let .object(values):
            // Common targets survive ahead of less useful fields when a large
            // object must be shortened. Keys themselves are never rewritten.
            let priority = ["path", "url", "target", "command"]
            let keys = values.keys.sorted {
                let left = priority.firstIndex(of: $0) ?? priority.count
                let right = priority.firstIndex(of: $1) ?? priority.count
                return left == right ? $0 < $1 : left < right
            }
            var result: [String: JSONValue] = [:]
            for key in keys.prefix(collectionLimit) {
                if let value = values[key] {
                    result[key] = compactArguments(value, stringLimit: stringLimit, collectionLimit: collectionLimit)
                }
            }
            return .object(result)
        case .number, .bool, .null:
            return value
        }
    }

    private static func unrestrictedMessage(for entry: ToolExecutionLogEntry) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(entry) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// `entry` with the description of the error of `result` as its summary,
    /// or `entry` itself when it takes more than ``maximumMessageBytes`` already
    /// or when not even the ellipsis fits next to the rest of the record.
    private static func describingError(
        of result: DirectAgentToolResult,
        in entry: ToolExecutionLogEntry
    ) -> ToolExecutionLogEntry {
        func fits(_ candidate: ToolExecutionLogEntry) -> Bool {
            unrestrictedMessage(for: candidate).map { $0.utf8.count <= maximumMessageBytes } ?? false
        }
        guard fits(entry) else { return entry }

        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = output.isEmpty ? result.summary : output
        // Redact before cutting, so that a secret is never left half-cut and
        // therefore unrecognizable.
        let description = ZenSecretRedactor.redact(
            String(source.unicodeScalars.prefix(maximumDescriptionScalars))
        )
        let complete = entry.replacingSummary(description)
        if fits(complete) { return complete }

        // The JSON escape changes the bytes of a character (`"`, `\`, a newline
        // or a control character take two or six), so the longest prefix that
        // fits is searched by bisection on the number of characters: a longer
        // prefix never takes fewer bytes. Each character takes at least one.
        func truncated(to count: Int) -> ToolExecutionLogEntry {
            entry.replacingSummary(String(description.prefix(count)) + "…")
        }
        guard fits(truncated(to: 0)) else { return entry }
        var low = 0
        var high = max(0, min(description.count - 1, maximumMessageBytes))
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(truncated(to: middle)) {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return truncated(to: low)
    }

    private static func emit(_ entry: ToolExecutionLogEntry) {
        let message = encodedMessage(for: entry)
        SystemLogEmitter.emit(
            SystemLogRecord(
                category: category,
                severity: entry.status == DirectAgentToolResult.Status.completed.rawValue
                    ? .notice
                    : .error,
                message: message
            )
        )
    }

    private static func redactedArguments(_ json: String) -> JSONValue {
        guard let data = json.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return .string(limitedRedactedText(json, maximumCharacters: 4_096))
        }
        let redactedValue = redactJSON(value, key: nil)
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

    private static func errorMetadata(
        for error: Error,
        remainingDepth: Int = 4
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
            underlying = candidates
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
