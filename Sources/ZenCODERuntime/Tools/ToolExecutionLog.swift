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

    public init(
        agentID: String? = nil,
        agentName: String? = nil,
        profileID: String? = nil,
        profileName: String? = nil,
        profileRole: AgentProfileRole? = nil,
        modelID: String? = nil,
        isSubAgent: Bool = false,
        delegatingSessionID: String? = nil,
        inheritsFeatureExposures: Bool = false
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
            inheritsFeatureExposures: inheritsFeatureExposures
        )
    }
}

struct ToolExecutionErrorMetadata: Codable, Sendable, Equatable {
    let type: String
    let domain: String
    let code: Int
    let message: String
    let debugDescription: String
    let failureReason: String?
    let recoverySuggestion: String?
    let underlyingErrors: [ToolExecutionErrorMetadata]
}

/// Codable payload written as the public message of a platform system-log entry.
/// Timestamps and process metadata are supplied by the system logger itself.
struct ToolExecutionLogEntry: Codable, Sendable, Equatable {
    let event: String
    let tool: String
    let toolCallID: String
    let arguments: JSONValue
    let agentID: String?
    let agentName: String?
    let model: String
    let isSubAgent: Bool
    let sessionID: String?
    let workingDirectory: String
    let durationMilliseconds: Int64?
    let status: String
    let summary: String
    let error: ToolExecutionErrorMetadata?

    /// The same record with another `summary`.
    func replacingSummary(_ summary: String) -> ToolExecutionLogEntry {
        ToolExecutionLogEntry(
            event: event,
            tool: tool,
            toolCallID: toolCallID,
            arguments: arguments,
            agentID: agentID,
            agentName: agentName,
            model: model,
            isSubAgent: isSubAgent,
            sessionID: sessionID,
            workingDirectory: workingDirectory,
            durationMilliseconds: durationMilliseconds,
            status: status,
            summary: summary,
            error: error
        )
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

    /// The most UTF-8 bytes the message of a record may take for its summary to
    /// carry the description of an error: `encodedMessage(for:).utf8.count` of
    /// a failed call does not exceed it.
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

    /// The most Unicode scalars of an error description that are redacted. The
    /// message takes at most ``maximumMessageBytes`` of them, so a longer
    /// output is cut first: ``ZenSecretRedactor`` replaces a text of more than
    /// 64 KiB wholesale with its placeholder, and 4 bytes per scalar keep this
    /// bound within that limit.
    private static let maximumDescriptionScalars = 16_384

    static func record(
        context: ToolExecutionContext,
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        result: DirectAgentToolResult,
        duration: Duration?,
        error: Error? = nil
    ) {
        let entry = makeEntry(
            context: context,
            sessionID: sessionID,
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
    /// with `…`, that keeps `encodedMessage(for:)` within
    /// ``maximumMessageBytes``.
    ///
    /// A record that exceeds that budget already with today's summary, because
    /// of long arguments or of the `error`, keeps today's summary: nothing in
    /// it could make room for the description. Nothing changes for a call that
    /// succeeded, nor in the format of the record.
    static func makeEntry(
        context: ToolExecutionContext,
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        status: DirectAgentToolResult.Status,
        summary: String,
        output: String = "",
        duration: Duration?,
        error: Error?
    ) -> ToolExecutionLogEntry {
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
            sessionID: sessionID?.nilIfBlank.map {
                limitedRedactedText($0, maximumCharacters: 512)
            },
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

    static func encodedMessage(for entry: ToolExecutionLogEntry) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(entry) else {
            return "tool_execution status=\(entry.status) tool=\(entry.tool)"
        }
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
            encodedMessage(for: candidate).utf8.count <= maximumMessageBytes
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
