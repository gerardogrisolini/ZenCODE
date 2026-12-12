//
//  ACPToolCallPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  What a tool call shows the client next to its result: the tool that runs,
//  with its arguments, the delegated agent that runs it, and the files it
//  changed.
//
//  Clients render the standard fields of a call (`title`, `kind`, `content`)
//  and read `rawInput` and `name` for nothing visible, so the tool and its
//  arguments are written where the client shows them: the title names the
//  tool (``ZenCODEACPBridge/toolTitle(for:)``), and the first content block
//  lists the tool, the agent, and every argument. ACP replaces the content of
//  a call with the one of its `tool_call_update`, so the completion repeats
//  that block before the result. A completion that changed files names the
//  tool that changed each one before its diff, so a file edited, created, or
//  deleted always says which tool (and which agent) did it. The `kind` is the
//  one ``ACPToolKind`` gives the call: `edit` only for a call that changes
//  files of the project, with their locations, so the client builds the
//  artifact of the changed file and its diff badge, and `other` for every
//  other row, whose label the client takes from the title.
//

import Foundation
import ToolCore
import ZenCODERuntime

enum ACPToolCallPresentation {
    /// The longest an argument value is shown, in characters: a longer one
    /// (a file's content, a patch, a prompt) is cut, and the cut says how long
    /// the value is. `rawInput` keeps every value whole.
    static let maximumArgumentValueLength = 240

    /// The title of a delegated agent's call: the call's own title after the
    /// agent's name, as the terminal and Telegram name the agent that asks a
    /// permission (`[agent Worker] local.exec swift build`).
    static func delegatedTitle(agentName: String, title: String) -> String {
        "[agent \(agentName)] \(title)"
    }

    /// The readable header of a call's content: the tool, the delegated agent
    /// that runs it (when one does), and the arguments, one per line in key
    /// order, each value on one line and at most
    /// ``maximumArgumentValueLength`` characters long.
    ///
    /// ```
    /// Tool: local.edit
    /// Agent: Worker
    /// Arguments:
    ///   new: let value = 2
    ///   old: let value = 1
    ///   path: Sources/App.swift
    /// ```
    static func argumentsText(for toolCall: DirectAgentToolCall, agentName: String?) -> String {
        var lines = ["Tool: \(toolCall.name)"]
        if let agentName {
            lines.append("Agent: \(agentName)")
        }
        let arguments = arguments(of: toolCall)
        if arguments.isEmpty {
            lines.append("Arguments: none")
        } else {
            lines.append("Arguments:")
            for key in arguments.keys.sorted() {
                lines.append("  \(key): \(valueText(arguments[key] ?? .null))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The text of one argument value: a string as it is, a number or a
    /// boolean as JSON writes it, `null`, and an array or an object as compact
    /// JSON with sorted keys. A value with more than one line, or longer than
    /// ``maximumArgumentValueLength``, shows the start of its first line and
    /// how long it is.
    static func valueText(_ value: JSONValue) -> String {
        switch value {
        case let .string(text):
            return boundedText(text, quotesEmpty: true)
        case .number, .bool:
            return value.flexibleStringValue ?? value.compactString(sortedKeys: true)
        case .null:
            return "null"
        case .array, .object:
            return boundedText(value.compactString(sortedKeys: true), quotesEmpty: false)
        }
    }

    /// The lines that name the tool that changed each file of `artifacts`,
    /// with the change and its line counts, or `nil` when it changed none:
    ///
    /// ```
    /// Files changed by local.write (agent Worker):
    /// - added Sources/New.swift (+12 -0)
    /// ```
    static func fileChangesText(
        _ artifacts: [FileChangeArtifact],
        toolName: String,
        agentName: String?
    ) -> String? {
        guard !artifacts.isEmpty else { return nil }
        let author = agentName.map { "\(toolName) (agent \($0))" } ?? toolName
        var lines = ["Files changed by \(author):"]
        for artifact in artifacts {
            var line = "- \(statusText(artifact.status)) \(artifact.displayPath)"
            if artifact.isBinary {
                line += " (binary)"
            } else if artifact.hasLineCounts {
                line += " (+\(artifact.additions) -\(artifact.deletions))"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private static func statusText(_ status: FileChangeArtifact.Status) -> String {
        switch status {
        case .added: "added"
        case .modified: "modified"
        case .deleted: "deleted"
        case .unknown: "changed"
        }
    }

    /// The call's arguments as they were stored: the canonical JSON of the
    /// call decodes into exact JSON values (an integer stays an integer).
    private static func arguments(of toolCall: DirectAgentToolCall) -> [String: JSONValue] {
        let data = Data(toolCall.argumentsJSON.utf8)
        if case let .object(fields)? = try? JSONDecoder().decode(JSONValue.self, from: data) {
            return fields
        }
        return toolCall.argumentsObject.mapValues { JSONValue(jsonObject: $0) }
    }

    private static func boundedText(_ text: String, quotesEmpty: Bool) -> String {
        if text.isEmpty {
            return quotesEmpty ? "\"\"" : text
        }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let firstLine = String(lines.first ?? "")
        guard lines.count > 1 || firstLine.count > maximumArgumentValueLength else {
            return text
        }
        let shown = String(firstLine.prefix(maximumArgumentValueLength))
        let lineCount = lines.count == 1 ? "1 line" : "\(lines.count) lines"
        return "\(shown)… (\(lineCount), \(text.count) characters)"
    }
}
