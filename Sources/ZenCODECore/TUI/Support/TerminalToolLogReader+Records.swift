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

    private static let maximumMessageBytes = 65_536
    private static let maximumDetailScalars = 8_000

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

    /// The record of one log entry's message, with the entry's time and source.
    ///
    /// A complete message gives the tool and its outcome for the title and its
    /// JSON, formatted, for the detail. One the system logger cut short (Unified
    /// Logging keeps about 1 KB) is shown as its raw text, marked incomplete.
    static func makeRecord(message: String, time: String?, source: String) -> TerminalToolLogRecord {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let time = time.map { oneLine($0, limit: 40) }.flatMap { $0.isEmpty ? nil : $0 }
        var header = ["Source: \(oneLine(source, limit: 300))"]
        if let time {
            header.insert("Time: \(time)", at: 0)
        }
        var titleParts = time.map { [$0] } ?? []
        let body: String
        if text.utf8.count <= maximumMessageBytes, let object = jsonObject(text) {
            titleParts.append(oneLine(scalarText(object["tool"]) ?? "unknown tool", limit: 120))
            titleParts.append(oneLine(scalarText(object["status"]) ?? "unknown status", limit: 60))
            if case let .number(milliseconds)? = object["durationMilliseconds"],
               milliseconds >= 0, let duration = Int(exactly: milliseconds) {
                titleParts.append("\(duration) ms")
            }
            // The writer redacted it: only the controls are made inert.
            body = sanitized(prettyJSON(.object(object)), redacting: false)
        } else {
            if text.hasPrefix(fallbackPrefix) {
                // The writer's own plain-text record: its tool and status are in it.
                titleParts.append(oneLine(text, limit: 120))
            } else {
                titleParts.append("incomplete record")
                header.append("Note: the system log cut this record short, or it is not in the expected format")
            }
            body = sanitized(text, redacting: true)
        }
        return TerminalToolLogRecord(
            title: oneLine(titleParts.joined(separator: " · "), limit: 220),
            detail: (header + ["", body]).joined(separator: "\n")
        )
    }

    /// The JSON object `text` holds, or `nil` when it is not one.
    static func jsonObject(_ text: String) -> [String: JSONValue]? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              case let .object(object) = value else {
            return nil
        }
        return object
    }

    private static func prettyJSON(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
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
