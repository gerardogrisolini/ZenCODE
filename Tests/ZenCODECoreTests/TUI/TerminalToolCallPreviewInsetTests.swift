//
//  TerminalToolCallPreviewInsetTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The chat margin of the rows the preview of a tool call draws. The writer
/// places it before the first visible cell of every row; an empty row of an
/// edit, which the preview writes only as its tinted copy, keeps its marker in
/// the column of the other rows.
@Suite
struct TerminalToolCallPreviewInsetTests {
    private static let inset = TerminalChatTextFormatting.chatLineInsetPrefix

    /// What reaches the terminal for `previews`: the text of each fragment
    /// passes through the margin of the chat writer, as the render coordinator
    /// writes it.
    private static func written(_ previews: [DirectAgentToolCallPreview]) -> String {
        var formatter = TerminalToolCallPreviewFormatter(
            isInteractive: true,
            lineInset: inset,
            palette: .dark
        )
        var state = TerminalChatTextFormatting.ChatLineInsetState()
        return (previews + [.ended]).map { preview in
            TerminalChatTextFormatting.chatLineInsetApplied(
                to: formatter.consume(preview, columns: { 200 }),
                prefix: inset,
                state: &state
            )
        }.joined()
    }

    /// The rows a terminal shows for `text`: escape sequences take no cell, and
    /// a carriage return goes back to the first cell of the row, so the text
    /// after it overwrites the cells already written.
    private static func screenRows(_ text: String) -> [String] {
        TerminalANSIText.stripANSI(text)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                var cells: [Character] = []
                for segment in line.split(separator: "\r", omittingEmptySubsequences: false) {
                    for (column, character) in segment.enumerated() {
                        if column < cells.count {
                            cells[column] = character
                        } else {
                            cells.append(character)
                        }
                    }
                }
                return String(cells)
            }
    }

    @Test(arguments: ["old", "new"])
    func anEmptyRowOfAnEditKeepsItsMarkerInTheColumnOfTheOthers(argument: String) {
        let marker = argument == "old" ? "-" : "+"
        let rows = Self.screenRows(Self.written([
            .toolStarted(name: "local.edit"),
            .parameterStarted(name: "path"), .parameterText("a.swift"), .parameterEnded,
            .parameterStarted(name: argument), .parameterText("}\n\nlet x = 1\n"), .parameterEnded
        ]))

        // The header row comes first.
        #expect(Array(rows.dropFirst().filter { !$0.isEmpty }) == [
            "\(Self.inset)\(marker) }",
            "\(Self.inset)\(marker) ",
            "\(Self.inset)\(marker) let x = 1"
        ])
    }
}
