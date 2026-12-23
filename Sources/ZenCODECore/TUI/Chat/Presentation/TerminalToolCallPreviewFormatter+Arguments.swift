//
//  TerminalToolCallPreviewFormatter+Arguments.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/11/26.
//

import Foundation
import ZenCODERuntime

extension TerminalToolCallPreviewFormatter {
    // MARK: - Arguments

    mutating func beginParameter(
        named name: String,
        columns: () -> Int
    ) -> String {
        guard let tool else {
            return ""
        }
        // An argument left open ends where the next one starts.
        var output = endParameter(columns: columns)
        parameter = tool.parameters[name]
        switch parameter {
        case .path:
            path = ""
        case .code, .editList:
            output += closeHeader()
            // Content that arrives before any path is highlighted with the
            // generic profile, like an unknown extension.
            language = path.isEmpty ? nil : ToolLanguageHint.hint(forPath: path)
            resetRow()
            // An edit list is read from the first scalar of its JSON.
            editList = EditListDecoder()
        case .patch:
            output += closeHeader()
            resetRow()
            // A patch names its files itself: until its first file header
            // only the diff colors apply.
            language = nil
            diffState = TerminalCodeBlockRenderer.DiffState()
            patchLine = ""
            patchLineIsSplit = false
            patchArgument = name
            patchTexts[name] = ""
        case nil:
            break
        }
        return output
    }

    mutating func appendParameterText(
        _ text: String,
        columns: () -> Int
    ) -> String {
        guard tool != nil, let parameter, !text.isEmpty else {
            return ""
        }
        var output = isSuspended && draws(text) ? reopen() : ""
        switch parameter {
        case .path:
            output += appendPath(text)
        case let .code(marker):
            for scalar in text.unicodeScalars {
                output += appendCode(scalar, marker: marker, columns: columns)
            }
        case .editList:
            for scalar in text.unicodeScalars {
                output += appendEdit(scalar, columns: columns)
            }
        case .patch:
            patchTexts[patchArgument, default: ""] += text
            for scalar in text.unicodeScalars {
                output += appendPatch(scalar, columns: columns)
            }
        }
        // A call that stays suspended took only line breaks that complete
        // the row its interruption ended: they write nothing.
        return isSuspended ? "" : output
    }

    /// Whether `text` of the open argument writes anything. A path is never
    /// drawn, so its text writes nothing; in source text only the line breaks
    /// that complete a row already ended on screen write nothing. The text of
    /// an edit list is decoded first, on a copy of the reading, and only the
    /// source text it decodes to counts: the JSON around it, and the end of a
    /// string, write nothing.
    func draws(_ text: String) -> Bool {
        switch parameter {
        case .code, .patch:
            break
        case .editList:
            return drawsEdit(text)
        case .path, nil:
            return false
        }
        var scalars = text.unicodeScalars[...]
        if rowWasEndedByInterruption, let first = scalars.first, first == "\n" || first == "\r" {
            scalars = scalars.dropFirst()
            if first == "\r", scalars.first == "\n" {
                scalars = scalars.dropFirst()
            }
        } else if swallowsLineFeed, scalars.first == "\n" {
            scalars = scalars.dropFirst()
        }
        return !scalars.isEmpty
    }

    /// ``draws(_:)`` for an edit list: the decoded scalars go through the
    /// same line-break rules as ``appendEdit(_:columns:)``, on copies of the
    /// state they change.
    private func drawsEdit(_ text: String) -> Bool {
        var decoder = editList
        var rowWasEnded = rowWasEndedByInterruption
        var pairsLineFeed = swallowsLineFeed
        for scalar in text.unicodeScalars {
            for event in decoder.consume(scalar) {
                switch event {
                case let .scalar(decoded, _):
                    if !Self.absorbsLineBreak(
                        decoded,
                        rowWasEnded: &rowWasEnded,
                        pairsLineFeed: &pairsLineFeed
                    ) {
                        return true
                    }
                case .stringEnded:
                    // The end of a string closes its row and its line-break state.
                    rowWasEnded = false
                    pairsLineFeed = false
                }
            }
        }
        return false
    }

    mutating func endParameter(columns: () -> Int) -> String {
        let output = closeRow(columns: columns)
        parameter = nil
        swallowsLineFeed = false
        syntaxState = TerminalCodeBlockRenderer.SyntaxState()
        return output
    }

    /// Repaints and ends the current source row, if there is one, with the
    /// marker of the argument open now: the one of its text, or the one of the
    /// string of an edit list that is open. The line of a patch ends with it.
    mutating func closeRow(columns: () -> Int) -> String {
        switch parameter {
        case let .code(marker):
            return closeRow(marker: marker, columns: columns)
        case .editList:
            return closeRow(marker: editList.openMarker, columns: columns)
        case .patch:
            return closePatchRow(columns: columns)
        case .path, nil:
            resetRow()
            return ""
        }
    }

    mutating func closeRow(marker: CodeMarker?, columns: () -> Int) -> String {
        guard !row.isEmpty else {
            resetRow()
            return ""
        }
        let output = repaintSourceRow(
            marker: marker,
            background: rowBackground(marker),
            columns: columns
        ) + "\n"
        resetRow()
        return output
    }
}
