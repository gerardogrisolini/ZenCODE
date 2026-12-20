//
//  ChatSessionNoticeText+FileUndo.swift
//  ZenCODE
//

import Foundation

/// The wording of `/undo` with arguments: the preview of a selective undo,
/// its usage line, and the terminal-safe form of the paths, IDs and refusals
/// it writes.
///
/// A path, a task ID, or the detail of a refusal comes from the worktree or
/// from the operator's line, so it is written on one line with every control
/// character made visible (``fileUndoSafeText(_:maximumCharacters:)``): it can
/// neither steer the terminal nor forge a line of the preview.
extension ChatSessionNoticeText {
    /// The forms `/undo` reads, closing every usage failure.
    static let fileUndoUsageLine =
        "Use /undo, /undo file <path>, /undo turn <n>, /undo task <id>, or /undo confirm <token>."

    /// The line the terminal writes above the tracked diffs of a preview.
    package static let fileUndoTrackedChangesHeading =
        "Tracked changes this undo reverts, newest first, shown as they were applied (not inverted):"

    /// The preview without its closing line: the selection, the files with
    /// their action and turns, and the files left out. Nothing of it changes
    /// a file.
    package static func fileUndoPreviewBody(_ preview: ChatFileUndoPreviewPresentation) -> String {
        var lines = ["Undo preview for \(fileUndoSafeText(preview.selection)): nothing has changed yet."]
        let count = preview.files.count
        let noun = count == 1 ? "file" : "files"
        if preview.confirmationToken == nil {
            lines.append(
                "\(count) \(noun) would change: more than "
                    + "\(ChatFileUndoPreviewPresentation.maximumConfirmableFiles) cannot be listed "
                    + "reliably, so this undo cannot be confirmed."
            )
        } else {
            lines.append("\(count) \(noun) would go back to the content before the tracked changes:")
            lines += preview.files.map(fileUndoPreviewLine)
        }
        if !preview.excludedPaths.isEmpty {
            lines.append("Left out and not touched: changed in the task's turns without operation evidence:")
            let shown = preview.excludedPaths.prefix(ChatFileUndoPreviewPresentation.maximumConfirmableFiles)
            lines += shown.map { "- \(fileUndoSafeText($0))" }
            let hidden = preview.excludedPaths.count - shown.count
            if hidden > 0 {
                lines.append("- … and \(hidden) more")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The closing line of a preview: how to apply it, or, for one that
    /// cannot be confirmed, how to narrow it.
    package static func fileUndoPreviewClosing(_ preview: ChatFileUndoPreviewPresentation) -> String {
        guard let token = preview.confirmationToken else {
            return "Narrow the selection with /undo file <path> or /undo turn <n>.\n"
        }
        return "Apply it with /undo confirm \(fileUndoSafeText(token)). "
            + "A new turn, another undo or preview, or a session change cancels this preview.\n"
    }

    /// `- <action> <path> (<turns>[, <why>])`.
    private static func fileUndoPreviewLine(_ file: ChatFileUndoPreviewPresentation.File) -> String {
        let action: String
        var note: String?
        switch file.action {
        case .restore:
            action = "restore"
        case .remove:
            action = "delete"
            note = "created by the changes"
        case .recreate:
            action = "recreate"
            note = "deleted by the changes"
        case .none:
            action = "leave absent"
            note = "created and deleted by the changes"
        }
        let turns: String = switch file.turnNumbers.count {
        case 0: "an unnumbered turn"
        case 1: "turn \(file.turnNumbers[0])"
        default: "turns " + file.turnNumbers.map(String.init).joined(separator: ", ")
        }
        let details = [turns, note].compactMap { $0 }.joined(separator: ", ")
        return "- \(action) \(fileUndoSafeText(file.path)) (\(details))"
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
