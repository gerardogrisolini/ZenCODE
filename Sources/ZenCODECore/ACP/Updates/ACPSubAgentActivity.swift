//
//  ACPSubAgentActivity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  What a sub-agent did during one execution, as its row shows it: one list
//  item per tool call, and one paragraph per comment or shared-chat message,
//  in the order they happened.
//
//  - ✓ local.read Sources/App.swift
//  - ✗ local.exec swift build — exit_code: 1
//  - … search.grep foo
//

import Foundation
import ToolCore

/// The bounded activity of one execution of a sub-agent. The oldest entries
/// are dropped first, and the text says how many.
struct ACPSubAgentActivity: Sendable {
    /// How many entries a row shows.
    static let maximumEntries = 100
    /// How many characters of activity a row shows.
    static let maximumLength = 16_000
    /// The longest a comment or a message is shown, in characters.
    static let maximumTextLength = 2_000
    /// The longest a tool's title, or the reason it failed, is shown, in
    /// characters.
    static let maximumToolTextLength = 240

    private struct Entry: Sendable {
        /// The tool call of a list item; `nil` for a paragraph.
        let callID: String?
        /// Whether the call has not completed yet.
        var isRunning: Bool
        var text: String

        /// The characters the entry takes, with the line feeds before it.
        var length: Int { text.count + 2 }
    }

    private var entries: [Entry] = []
    private var droppedEntries = 0
    /// The calls whose entry was dropped while they ran: their completion adds
    /// no entry.
    private var droppedRunningCalls = Set<String>()

    /// Whether `callID` was announced: its completion updates what is there.
    func contains(callID: String) -> Bool {
        droppedRunningCalls.contains(callID) || entries.contains { $0.callID == callID }
    }

    /// Adds a comment or a message as a paragraph. A cut inside a code fence
    /// closes it, so the entries that follow stay outside.
    mutating func addText(_ text: String) {
        var shown = text
        if text.count > Self.maximumTextLength {
            let closingFence = "\n```"
            shown = Self.shortened(text, to: Self.maximumTextLength - closingFence.count)
            if shown.components(separatedBy: "```").count.isMultiple(of: 2) {
                shown += closingFence
            }
        }
        append(Entry(callID: nil, isRunning: false, text: shown))
    }

    /// Adds the running call `callID`, after the comment written before it.
    /// `false` when the call is already there.
    mutating func startTool(callID: String, title: String, commentary: String?) -> Bool {
        guard runningIndex(of: callID) == nil, !droppedRunningCalls.contains(callID) else { return false }
        if let commentary = commentary?.nilIfBlank {
            addText(commentary)
        }
        append(Entry(callID: callID, isRunning: true, text: Self.toolText(mark: "…", title: title)))
        return true
    }

    /// Completes the call `callID` in its own entry, or adds the completed
    /// entry of a call that was never announced. `failure` is the reason of a
    /// call that failed, `nil` for one that succeeded. `false` when nothing
    /// changed: the call was already completed, or its entry was dropped.
    mutating func completeTool(callID: String, title: String, failure: String?) -> Bool {
        guard droppedRunningCalls.remove(callID) == nil else { return false }
        var text = Self.toolText(mark: failure == nil ? "✓" : "✗", title: title)
        if let reason = failure.map(Self.firstLine), !reason.isEmpty {
            text += " — \(reason)"
        }
        if let index = runningIndex(of: callID) {
            entries[index].isRunning = false
            entries[index].text = text
            dropOldestEntries()
            return true
        }
        guard !contains(callID: callID) else { return false }
        append(Entry(callID: callID, isRunning: false, text: text))
        return true
    }

    /// The activity as Markdown, or `nil` when nothing happened yet.
    var text: String? {
        guard !entries.isEmpty else { return nil }
        var text = switch droppedEntries {
        case 0: ""
        case 1: "… 1 earlier entry"
        default: "… \(droppedEntries) earlier entries"
        }
        var followsTool = false
        for entry in entries {
            let isTool = entry.callID != nil
            if !text.isEmpty {
                text += followsTool && isTool ? "\n" : "\n\n"
            }
            text += entry.text
            followsTool = isTool
        }
        return text
    }

    private func runningIndex(of callID: String) -> Int? {
        entries.lastIndex { $0.isRunning && $0.callID == callID }
    }

    private mutating func append(_ entry: Entry) {
        entries.append(entry)
        dropOldestEntries()
    }

    /// Drops the oldest entries beyond the limits; the newest one stays.
    private mutating func dropOldestEntries() {
        var length = entries.reduce(0) { $0 + $1.length }
        var dropped = 0
        while entries.count - dropped > 1,
              entries.count - dropped > Self.maximumEntries || length > Self.maximumLength {
            let entry = entries[dropped]
            length -= entry.length
            dropped += 1
            if entry.isRunning, let callID = entry.callID {
                droppedRunningCalls.insert(callID)
            }
        }
        entries.removeFirst(dropped)
        droppedEntries += dropped
    }

    private static func toolText(mark: String, title: String) -> String {
        "- \(mark) \(firstLine(title))"
    }

    /// The first line of `text` that is not blank, shortened.
    private static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return shortened(line ?? "", to: maximumToolTextLength)
    }

    private static func shortened(_ text: String, to limit: Int) -> String {
        text.count > limit ? "\(text.prefix(limit - 1))…" : text
    }
}
