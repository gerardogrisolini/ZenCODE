//
//  ZenToolCallFormatting.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Pure helpers of the tool-call views: lifecycle status, compact title and
//  target, line diff, and parameter rows. They mirror the
//  terminal UI's compact tool line (`TerminalChat+ToolRendering`).
//

import Foundation
import ToolCore
import ZenCODECore

/// The lifecycle state of a tool call, as its compact line shows it.
public enum ZenToolCallStatus: Sendable, Equatable, CaseIterable {
    /// No result yet.
    case running
    case completed
    /// The result failed, or `local.exec` exited with a non-zero code.
    case failed
    /// The operator or the policy refused the call.
    case permissionDenied

    /// The status of `call` given its `result` (`nil` while it runs).
    public init(call: DirectAgentToolCall, result: DirectAgentToolResult?) {
        guard let result else {
            self = .running
            return
        }
        if result.isPermissionDenied {
            self = .permissionDenied
        } else if ToolRenderingPolicy.toolResultIsFailure(for: call, result: result) {
            self = .failed
        } else {
            self = .completed
        }
    }

    /// The glyph of the status: `●` running, `✓` completed, `✗` failed,
    /// `⊘` permission denied.
    public var glyph: String {
        switch self {
        case .running: "●"
        case .completed: "✓"
        case .failed: "✗"
        case .permissionDenied: "⊘"
        }
    }

    /// The color role of the status.
    public var role: ZenStatusRole {
        switch self {
        case .running: .active
        case .completed: .success
        case .failed, .permissionDenied: .failure
        }
    }
}

/// The compact line of a tool call: the exact tool name and its display target.
public struct ZenToolCompactLine: Sendable, Equatable {
    /// The tool name, the title of the terminal's compact block.
    public let title: String
    /// The target of the call on one line (the command of `local.exec`, a
    /// path, a query), or `nil` when the call has none.
    public let target: String?

    public init(title: String, target: String?) {
        self.title = title
        self.target = target
    }
}

/// One row of a line diff: its kind, its old and new line numbers, and the
/// line without its terminator.
public typealias ZenTranscriptDiffRow = FileChangeDiffRow

/// One key/value row of a `.parameters` element.
public struct ZenToolParameterRow: Sendable, Equatable {
    public let key: String
    /// The value as display text, bounded.
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// Pure presentation helpers of tool calls.
public enum ZenToolCallFormatting {
    /// Output lines a completed call shows before "Show more".
    public static let outputPreviewLineLimit = 40
    /// Output lines a call shows after "Show more".
    public static let outputExpandedLineLimit = 2_000
    /// Lines a code or diff element shows before "Show more".
    public static let codePreviewLineLimit = 200
    /// Lines compared by a line diff; longer inputs are cut first.
    public static let diffLineLimit = 4_000

    /// The compact line of `call`: the tool name and the target the tool's
    /// presentation declares (for `local.exec` the command, collapsed to one
    /// line), or the safe argument the shared presentation falls back to for a
    /// call without a presentation.
    public static func compactLine(for call: DirectAgentToolCall) -> ZenToolCompactLine {
        let title = ZenTranscriptText.inline(call.name) ?? "tool"
        let rawTarget: String?
        if call.presentation != nil {
            rawTarget = ToolCallPresentation.displayToolTarget(for: call)
        } else {
            // `toolTitle(for:)` is the exact name followed by the fallback
            // argument target, when there is one.
            let toolTitle = ToolCallPresentation.toolTitle(for: call)
            let prefix = call.name + " "
            rawTarget = toolTitle.hasPrefix(prefix) ? String(toolTitle.dropFirst(prefix.count)) : nil
        }
        return ZenToolCompactLine(
            title: title,
            target: rawTarget.flatMap { ZenTranscriptText.inline($0) }
        )
    }

    // MARK: - Line diff

    /// The lines of `text` without their terminators. CRLF and CR are line
    /// breaks; a final line break does not add an empty last line.
    public static func lines(of text: String) -> [String] {
        FileChangeLineDiff.lines(of: text)
    }

    /// The line diff that turns `old` into `new`, computed with
    /// `CollectionDifference` over the lines: unchanged lines as context,
    /// removed lines before the inserted lines that replace them. The final
    /// line break does not take part in the comparison.
    public static func lineDiff(old: String, new: String) -> [ZenTranscriptDiffRow] {
        FileChangeLineDiff.rows(old: old, new: new, comparesFinalLineBreak: false, lineLimit: diffLineLimit)
    }

    /// The hunks of a diff: the changed rows with up to `context` unchanged
    /// rows around them (``FileChangeArtifactDiff/defaultContextLines`` by
    /// default, as the artifacts' diffs keep them), overlapping ranges merged.
    /// An unchanged diff has none.
    public static func contextHunks(
        _ rows: [ZenTranscriptDiffRow],
        context: Int = FileChangeArtifactDiff.defaultContextLines
    ) -> [[ZenTranscriptDiffRow]] {
        FileChangeLineDiff.hunkRanges(of: rows, context: context).map { Array(rows[$0]) }
    }

    // MARK: - Parameters and lists

    /// The rows of a `.parameters` value: one row per key of an object, in
    /// key order, or a single `label` row for any other value.
    public static func parameterRows(for value: JSONValue, label: String? = nil) -> [ZenToolParameterRow] {
        if case let .object(object) = value {
            return object.keys.sorted().map { key in
                ZenToolParameterRow(key: key, value: displayText(for: object[key] ?? .null))
            }
        }
        return [ZenToolParameterRow(key: ZenTranscriptText.nonBlank(label) ?? "value", value: displayText(for: value))]
    }

    /// A JSON value as bounded display text: strings as they are, scalars in
    /// their plain form, objects and arrays as compact JSON.
    public static func displayText(for value: JSONValue, limit: Int = 2_000) -> String {
        let text: String
        switch value {
        case let .string(string):
            text = string
        case .number, .bool:
            text = value.flexibleStringValue ?? value.compactString(sortedKeys: true)
        case .null:
            text = "null"
        case .object, .array:
            text = value.compactString(sortedKeys: true)
        @unknown default:
            text = value.compactString(sortedKeys: true)
        }
        return ZenTranscriptText.bounded(text, limit: limit)
    }
}
