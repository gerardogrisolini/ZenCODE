//
//  TerminalToolLogRecord.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 04/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// One tool call of the session's in-memory history (`ToolCallHistoryEntry`,
/// read with `AgentCoreSessionRunner.toolCallHistory(sessionID:)`), ready for
/// a terminal list.
///
/// Every text it shows is redacted and safe to print: no terminal control,
/// bidirectional control, or Unicode line separator survives in its text
/// fields. The record is only what the history holds: no output of a call
/// that succeeded, and for a failed call the description of its error, the
/// entry's `errorDescription`.
struct TerminalToolLogRecord: Sendable, Equatable {
    /// One line: the marker of how the call ended (``succeededMarker`` or
    /// ``failedMarker``), when, which tool, the main parameter of the call, and
    /// how long it took, the parts joined by ``titleSeparator``. The status
    /// itself is only in the ``detail``.
    let title: String
    /// The metadata as `Label: value` lines, a blank line, then the entry as
    /// the history redacted it, as indented JSON.
    let detail: String
    /// The timestamp as it appears in the title.
    let time: String
    /// The tool the title names, spelled as the title spells it; `nil` when
    /// the call names none.
    let tool: String?
    /// The main parameter of the call the title names after ``tool``, spelled
    /// as the title spells it (unless the title is cut inside it); `nil` when
    /// the title names none.
    let parameter: String?
    /// Whether the call completed: `true` for `completed`, `false` for any
    /// other status. The panel colors the marker of the title with it.
    let callCompleted: Bool

    init(
        title: String,
        detail: String,
        time: String,
        tool: String? = nil,
        parameter: String? = nil,
        callCompleted: Bool
    ) {
        self.title = title
        self.detail = detail
        self.time = time
        self.tool = tool
        self.parameter = parameter
        self.callCompleted = callCompleted
    }
}

extension TerminalToolLogRecord {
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

    /// Where a record comes from, as the `Source:` line of its detail says.
    static let source = "in-memory tool call history of this process"

    /// The most scalars of the parameter in a record's title.
    private static let maximumParameterScalars = 120
    /// The most scalars of one line of a record's JSON in its detail: the
    /// most the terminal sanitizer (`SharedChatMentionParser.terminalSafeText`)
    /// takes. The history bounds every entry, so the detail is bounded too.
    private static let maximumDetailLineScalars = 12_000

    /// The records of `entries`, in their order, their titles completed with
    /// `toolDescriptors` (see ``init(entry:toolDescriptors:timeZone:)``).
    static func records(
        _ entries: [ToolCallHistoryEntry],
        toolDescriptors: [String: DirectToolDescriptor] = [:],
        timeZone: TimeZone = .current
    ) -> [TerminalToolLogRecord] {
        let formatter = timeFormatter(timeZone: timeZone)
        return entries.map {
            TerminalToolLogRecord(entry: $0, toolDescriptors: toolDescriptors, formatter: formatter)
        }
    }

    /// The record of one call of the history.
    ///
    /// The title opens with the marker of the outcome (``succeededMarker`` for
    /// `completed`, ``failedMarker`` for any other status), then the time of
    /// the call in `timeZone`, the tool, the call's main parameter, and the
    /// duration, joined by ``titleSeparator``. The parameter is the compact
    /// target the chat shows for the call
    /// (`ToolCallPresentation.compactTarget(for:)`), found with the
    /// descriptor of the tool in `toolDescriptors` when there is one and from
    /// the call's own arguments otherwise, and kept as the record's
    /// `parameter`; a call without tool, or whose arguments are not an object
    /// (the history keeps long ones as a cut string), has none. The status
    /// itself is only in the detail: its `Time:` and `Source:` lines, then the
    /// entry as indented JSON.
    init(
        entry: ToolCallHistoryEntry,
        toolDescriptors: [String: DirectToolDescriptor] = [:],
        timeZone: TimeZone = .current
    ) {
        self.init(entry: entry, toolDescriptors: toolDescriptors, formatter: Self.timeFormatter(timeZone: timeZone))
    }

    private init(
        entry: ToolCallHistoryEntry,
        toolDescriptors: [String: DirectToolDescriptor],
        formatter: DateFormatter
    ) {
        let time = formatter.string(from: entry.date)
        var titleParts = [time]
        let named = Self.oneLine(entry.tool, limit: 120)
        titleParts.append(named.isEmpty ? "unknown tool" : named)
        var parameter: String?
        if !entry.tool.isEmpty {
            parameter = Self.parameterText(
                tool: entry.tool,
                toolCallID: entry.toolCallID,
                arguments: entry.arguments,
                toolDescriptors: toolDescriptors
            )
            titleParts += parameter.map { [$0] } ?? []
        }
        if let duration = entry.durationMilliseconds {
            titleParts.append("\(duration) ms")
        }
        let completed = entry.status == .completed
        let marker = completed ? Self.succeededMarker : Self.failedMarker
        let header = ["Time: \(time)", "Source: \(Self.source)"]
        // The history redacted it: only the controls are made inert, line by
        // line (an encoded string never spans lines).
        let body = Self.prettyJSON(entry)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { Self.sanitized(String($0), limit: Self.maximumDetailLineScalars, redacting: false) }
            .joined(separator: "\n")
        self.init(
            title: Self.oneLine(marker + " " + titleParts.joined(separator: Self.titleSeparator), limit: 220),
            detail: (header + ["", body]).joined(separator: "\n"),
            time: time,
            tool: named.isEmpty ? nil : named,
            parameter: parameter,
            callCompleted: completed
        )
    }

    /// The time of a call as its title and its detail show it.
    private static func timeFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    /// The parameter of a call for the title: the compact target the chat shows
    /// (`ToolCallPresentation.compactTarget(for:)`) on one line, or `nil` when
    /// the arguments are not an object or the call has no target.
    private static func parameterText(
        tool: String,
        toolCallID: String,
        arguments: JSONValue,
        toolDescriptors: [String: DirectToolDescriptor]
    ) -> String? {
        guard case let .object(arguments) = arguments else { return nil }
        let call = DirectAgentToolCall(
            id: toolCallID,
            name: tool,
            argumentsObject: arguments.mapValues { $0.jsonObject },
            argumentsJSON: ""
        ).presented(withKnown: toolDescriptors)
        guard let target = ToolCallPresentation.compactTarget(for: call) else { return nil }
        let parameter = oneLine(target, limit: maximumParameterScalars)
        return parameter.isEmpty ? nil : parameter
    }

    /// `entry` as indented JSON with sorted keys.
    private static func prettyJSON(_ entry: ToolCallHistoryEntry) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(entry)).map { String(decoding: $0, as: UTF8.self) }
            ?? "The record could not be encoded."
    }

    // MARK: - Terminal safety

    /// `text` bounded, and with every control made visible and inert (C0 and C1
    /// controls, bidirectional controls, Unicode line separators; the line feed
    /// stays). It reads at most the bound, so a huge value costs no more than a
    /// small one.
    static func sanitized(_ text: String, limit: Int, redacting: Bool = true) -> String {
        let scalars = text.unicodeScalars
        let kept = String(String.UnicodeScalarView(scalars.prefix(limit)))
        let ellipsis = scalars.dropFirst(limit).isEmpty ? "" : "…"
        let safe = SharedChatMentionParser.terminalSafeText(redacting ? ZenSecretRedactor.redact(kept) : kept)
        return safe + ellipsis
    }

    /// ``sanitized(_:limit:redacting:)`` on one line, for a title.
    static func oneLine(_ text: String, limit: Int = 300) -> String {
        sanitized(text, limit: limit)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
