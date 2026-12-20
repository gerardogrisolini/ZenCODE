//
//  ChatSessionNoticeText+FileUndo.swift
//  ZenCODE
//

import Foundation

/// The wording of `/undo` with arguments: its usage line, the files a task
/// undo left out, and the terminal-safe form of the paths, IDs and refusals it
/// writes.
///
/// A path, a task ID, or the detail of a refusal comes from the worktree or
/// from the operator's line, so it is written on one line with every control
/// character made visible (``fileUndoSafeText(_:maximumCharacters:)``): it can
/// neither steer the terminal nor forge a line of the text.
extension ChatSessionNoticeText {
    /// The forms `/undo` reads, closing every usage failure.
    static let fileUndoUsageLine =
        "Use /undo, /undo file <path>, /undo turn <n>, or /undo task <id>."

    /// The files an applied task undo left out: changed in the task's turns
    /// without operation evidence, so not attributed to the task and not
    /// touched. One per line, each path terminal-safe.
    static func fileUndoLeftOutText(_ paths: [String]) -> String {
        (["Left out and not touched: changed in the task's turns without operation evidence:"]
            + paths.map { "- \(fileUndoSafeText($0))" })
            .joined(separator: "\n")
    }

    /// A refusal of the undo, one detail per line, each part terminal-safe:
    /// the refusal's own text for safe paths.
    static func fileUndoRefusalText(_ refusal: TurnFileChangeUndoRefusal) -> String {
        ([fileUndoSafeText(refusal.headline)] + refusal.details.map { "- \(fileUndoSafeText($0))" })
            .joined(separator: "\n")
    }

    /// The text of an undo that wrote nothing or stopped partway, each part
    /// terminal-safe: the result's own text for safe paths.
    static func fileUndoResultText(_ result: TurnFileChangeUndoResult) -> String {
        switch result {
        case let .refused(refusal):
            return fileUndoRefusalText(refusal)
        case let .incomplete(revertedPaths, failedPath, reason, keptPaths):
            let paths = { (paths: [String]) in paths.map { fileUndoSafeText($0) }.joined(separator: ", ") }
            var lines = ["Undo stopped at \(fileUndoSafeText(failedPath)): \(fileUndoSafeText(reason))."]
            if !revertedPaths.isEmpty { lines.append("Reverted: \(paths(revertedPaths)).") }
            if !keptPaths.isEmpty { lines.append("Left unchanged: \(paths(keptPaths)).") }
            return lines.joined(separator: "\n")
        case .reverted:
            return fileUndoSafeText(result.description)
        }
    }

    /// `text` on one line: every control, bidirectional, join or format
    /// character and every line or paragraph separator is written as its
    /// `<U+XXXX>` code, and a text longer than `maximumCharacters` is cut with
    /// `…`.
    package static func fileUndoSafeText(_ text: String, maximumCharacters: Int? = nil) -> String {
        var result = ""
        var count = 0
        for character in text {
            if let maximumCharacters, count == maximumCharacters {
                result += "…"
                break
            }
            count += 1
            for scalar in character.unicodeScalars {
                let category = scalar.properties.generalCategory
                if TextSafety.isUnsafe(scalar) || category == .format
                    || category == .lineSeparator || category == .paragraphSeparator {
                    result += String(format: "<U+%04X>", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }
}
