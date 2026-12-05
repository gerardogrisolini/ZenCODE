//
//  TerminalToolLogReader+Records.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 04/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalToolLogReader {
    /// The `event` of a tool-execution record (`ToolExecutionLogEntry`, which is
    /// private to the runtime).
    static let eventName = "tool_execution"

    /// The writer sorts the keys of its message, so it opens with one of these:
    /// the first key of a record cut before its `event`.
    private static let messageSignatures = ["{\"agentID\":", "{\"agentName\":", "{\"arguments\":"]

    /// What the writer logs when it cannot encode a record as JSON.
    private static let fallbackPrefix = "\(eventName) status="

    /// What joins the parts of a record's title.
    static let titleSeparator = " · "

    /// The marker that opens the title of a record whose call completed: a
    /// one-column dot, colored by the panel that draws the list
    /// (`TerminalStyle.Status.toolLogSucceeded`).
    static let succeededMarker = "\u{25CF}"
    /// The marker that opens the title of a record whose call ended in any
    /// other status (`failed`, `permissionDenied`, …): the same dot, which the
    /// panel colors with `TerminalStyle.Status.toolLogFailed`.
    static let failedMarker = "\u{25CF}"

    /// The status the writer logs for a call that completed.
    private static let completedStatus = "completed"

    /// The most scalars of the parameter in a record's title.
    private static let maximumParameterScalars = 120

    private static let maximumMessageBytes = 65_536
    private static let maximumDetailScalars = 8_000
    /// The deepest level ``indentedPartialJSON(_:)`` indents further.
    private static let maximumIndentLevels = 16

    /// Whether `message`, logged under the tag every ZenCODE category shares, is
    /// a tool record: it says `tool_execution` itself, or a cut one opens as the
    /// writer's message does. Anything else is another category.
    static func isToolRecord(_ message: String) -> Bool {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.utf8.count <= maximumMessageBytes, let object = jsonObject(text) {
            return object["event"] == .string(eventName)
        }
        return text.hasPrefix(fallbackPrefix)
            || text.contains("\"event\":\"\(eventName)\"")
            || messageSignatures.contains { text.hasPrefix($0) }
    }

    /// Whether `message` is a complete tool record that certainly belongs to
    /// `sessionID`, the session's effective ID (never redacted or cut here: an ID
    /// the writer changes matches no record).
    ///
    /// Only a complete JSON object within ``maximumMessageBytes`` whose `event`
    /// is `tool_execution` can belong to a session; no attribution is deduced
    /// from a fragment. When the object has a `rootSessionID`, which the writer
    /// sets for a delegated agent (whose own `sessionID` is a private one, so it
    /// never decides), that string must be exactly `sessionID`: a `rootSessionID`
    /// that is not a string is no attribution at all. Without it, the
    /// `sessionID` of a record written by a coordinator, or before the field
    /// existed, must be exactly `sessionID`. A cut or non-JSON message, the
    /// writer's plain-text record, and a record with neither ID are no one's.
    static func isRecord(_ message: String, ownedBySession sessionID: String) -> Bool {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionID.isEmpty,
              text.utf8.count <= maximumMessageBytes,
              let object = jsonObject(text),
              object["event"] == .string(eventName) else {
            return false
        }
        if let root = object["rootSessionID"] {
            return root == .string(sessionID)
        }
        return object["sessionID"] == .string(sessionID)
    }

    /// The record of one log entry's message, with the entry's time and source.
    ///
    /// A complete message gives the title and its JSON, formatted, for the
    /// detail; the record's `summary`, which holds the error description of a
    /// failed call, is part of that JSON. The title opens with the marker of
    /// the outcome (``succeededMarker`` for
    /// `completed`, ``failedMarker`` for any other status; none when the record
    /// has no status), then the time, the tool, the call's main parameter, and
    /// the duration, joined by ``titleSeparator``. The parameter is the compact
    /// target the chat shows for the call
    /// (`ToolCallPresentation.compactTarget(for:)`), found with the
    /// descriptor of the tool in `toolDescriptors` when there is one and from
    /// the call's own arguments otherwise, and kept as the record's
    /// `parameter`; a record without tool, or whose
    /// `arguments` are not an object (the writer cuts long ones to a string),
    /// has none. The status itself is only in the detail, and a record without
    /// one says `unknown status` in its title.
    ///
    /// The writer's plain-text record (`tool_execution status=… tool=…`) keeps
    /// its text as the title, with the marker of its status in front. One the
    /// system logger cut short (Unified Logging keeps about 1 KB) is shown as
    /// its text, marked incomplete, and indented as far as it goes when it
    /// opens as JSON (``indentedPartialJSON(_:)``); it has no marker. The
    /// record carries nothing but the log's own metadata and JSON: the log holds
    /// no tool result.
    static func makeRecord(
        message: String,
        time: String?,
        source: String,
        toolDescriptors: [String: DirectToolDescriptor] = [:]
    ) -> TerminalToolLogRecord {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let time = time.map { oneLine($0, limit: 40) }.flatMap { $0.isEmpty ? nil : $0 }
        var header = ["Source: \(oneLine(source, limit: 300))"]
        if let time {
            header.insert("Time: \(time)", at: 0)
        }
        var titleParts = time.map { [$0] } ?? []
        var marker: String?
        var callCompleted: Bool?
        var tool: String?
        var parameter: String?
        let body: String
        if text.utf8.count <= maximumMessageBytes, let object = jsonObject(text) {
            let named = scalarText(object["tool"]).map { oneLine($0, limit: 120) }
            tool = named.flatMap { $0.isEmpty ? nil : $0 }
            titleParts.append(named ?? "unknown tool")
            if let rawTool = scalarText(object["tool"]) {
                parameter = parameterText(
                    tool: rawTool,
                    toolCallID: scalarText(object["toolCallID"]),
                    arguments: object["arguments"],
                    toolDescriptors: toolDescriptors
                )
                titleParts += parameter.map { [$0] } ?? []
            }
            if let status = scalarText(object["status"]) {
                marker = statusMarker(status)
                callCompleted = status == completedStatus
            } else {
                titleParts.append("unknown status")
            }
            if case let .number(milliseconds)? = object["durationMilliseconds"],
               milliseconds >= 0, let duration = Int(exactly: milliseconds) {
                titleParts.append("\(duration) ms")
            }
            // The writer redacted it: only the controls are made inert.
            body = sanitized(prettyJSON(.object(object)), redacting: false)
        } else {
            if text.hasPrefix(fallbackPrefix) {
                // The writer's own plain-text record: its tool and status are in it.
                if let status = fallbackStatus(of: text) {
                    marker = statusMarker(status)
                    callCompleted = status == completedStatus
                }
                titleParts.append(oneLine(text, limit: 120))
            } else {
                titleParts.append("incomplete record")
                header.append("Note: the system log cut this record short, or it is not in the expected format")
            }
            let safe = sanitized(text, redacting: true)
            // Indenting changes only the whitespace between the tokens of the
            // text already redacted and made inert.
            body = safe.hasPrefix("{") ? indentedPartialJSON(safe) : safe
        }
        return TerminalToolLogRecord(
            title: oneLine(
                (marker.map { $0 + " " } ?? "") + titleParts.joined(separator: titleSeparator),
                limit: 220
            ),
            detail: (header + ["", body]).joined(separator: "\n"),
            time: time,
            tool: tool,
            parameter: parameter,
            callCompleted: callCompleted
        )
    }

    /// The marker of a call that ended in `status`: ``succeededMarker`` for
    /// `completed`, ``failedMarker`` for any other.
    private static func statusMarker(_ status: String) -> String {
        status == completedStatus ? succeededMarker : failedMarker
    }

    /// The status in the writer's plain-text record (`tool_execution
    /// status=<status> tool=<tool>`), or `nil` when it has none.
    private static func fallbackStatus(of text: String) -> String? {
        let status = text.dropFirst(fallbackPrefix.count).prefix { !$0.isWhitespace }
        return status.isEmpty ? nil : String(status)
    }

    /// The parameter of a call for the title: the compact target the chat shows
    /// (`ToolCallPresentation.compactTarget(for:)`) on one line, or `nil` when
    /// the arguments are not an object or the call has no target.
    private static func parameterText(
        tool: String,
        toolCallID: String?,
        arguments: JSONValue?,
        toolDescriptors: [String: DirectToolDescriptor]
    ) -> String? {
        guard case let .object(arguments)? = arguments else { return nil }
        let call = DirectAgentToolCall(
            id: toolCallID ?? "",
            name: tool,
            argumentsObject: arguments.mapValues { $0.jsonObject },
            argumentsJSON: ""
        ).presented(withKnown: toolDescriptors)
        guard let target = ToolCallPresentation.compactTarget(for: call) else { return nil }
        let parameter = oneLine(target, limit: maximumParameterScalars)
        return parameter.isEmpty ? nil : parameter
    }

    /// The JSON object `text` holds, or `nil` when it is not one.
    static func jsonObject(_ text: String) -> [String: JSONValue]? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              case let .object(object) = value else {
            return nil
        }
        return object
    }

    static func prettyJSON(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// `text`, JSON that may be cut short anywhere, laid out as
    /// ``prettyJSON(_:)`` lays out a complete record: one member or element per
    /// line, indented two spaces per level (at most ``maximumIndentLevels``),
    /// with ` : ` between a key and its value, and an empty object or array
    /// kept on its line. Only the whitespace between the tokens changes:
    /// strings, a cut one included, are copied as they are, and so is any text
    /// that is not JSON, its words kept apart by one space. The scalars are
    /// read one by one, so a combining mark never hides a quote.
    static func indentedPartialJSON(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var depth = 0
        var index = 0
        var isInString = false
        var isEscaped = false
        // The line break due before the next token: none at the very end, so
        // a cut text never ends on an indentation of its own.
        var breaksLine = false
        var separatesWords = false

        func breakLine() {
            output.append("\n")
            output.append(contentsOf: String(repeating: "  ", count: min(depth, maximumIndentLevels)).unicodeScalars)
            breaksLine = false
        }
        func beginToken() {
            if breaksLine {
                breakLine()
            } else if separatesWords, let last = output.last, !" ([{".unicodeScalars.contains(last) {
                output.append(" ")
            }
            separatesWords = false
        }

        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if isInString {
                output.append(scalar)
                if isEscaped {
                    isEscaped = false
                } else if scalar == "\\" {
                    isEscaped = true
                } else if scalar == "\"" {
                    isInString = false
                }
                continue
            }
            switch scalar {
            case " ", "\t", "\n", "\r":
                separatesWords = true
            case "{", "[":
                beginToken()
                output.append(scalar)
                var next = index
                while next < scalars.count, [" ", "\t", "\n", "\r"].contains(scalars[next]) {
                    next += 1
                }
                let closing: Unicode.Scalar = scalar == "{" ? "}" : "]"
                if next < scalars.count, scalars[next] == closing {
                    output.append(closing)
                    index = next + 1
                } else {
                    depth += 1
                    breaksLine = true
                }
            case "}", "]":
                depth = max(0, depth - 1)
                breakLine()
                separatesWords = false
                output.append(scalar)
            case ",":
                output.append(scalar)
                breaksLine = true
                separatesWords = false
            case ":":
                output.append(contentsOf: " : ".unicodeScalars)
                separatesWords = false
            default:
                beginToken()
                output.append(scalar)
                if scalar == "\"" {
                    isInString = true
                }
            }
        }
        return String(output)
    }

    private static func scalarText(_ value: JSONValue?) -> String? {
        if case let .string(text)? = value, !text.isEmpty { return text }
        return nil
    }

    // MARK: - Terminal safety

    /// `text` bounded, and with every control made visible and inert (C0 and C1
    /// controls, bidirectional controls, Unicode line separators; the line feed
    /// stays). It reads at most the bound, so a huge value costs no more than a
    /// small one.
    static func sanitized(_ text: String, limit: Int = maximumDetailScalars, redacting: Bool = true) -> String {
        let scalars = text.unicodeScalars
        let kept = String(String.UnicodeScalarView(scalars.prefix(limit)))
        let ellipsis = scalars.dropFirst(limit).isEmpty ? "" : "…"
        let safe = SharedChatMentionParser.terminalSafeText(redacting ? ZenSecretRedactor.redact(kept) : kept)
        return safe + ellipsis
    }

    /// ``sanitized(_:limit:redacting:)`` on one line, for a title or an error.
    static func oneLine(_ text: String, limit: Int = 300) -> String {
        sanitized(text, limit: limit)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
