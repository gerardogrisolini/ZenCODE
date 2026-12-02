//
//  TerminalToolCallPreviewFormatterTests.swift
//  ZenCODE
//
//  The live preview of a file change drawn while the model streams its tool
//  call: the rows of an addition and a removal carry the whole-row tint the
//  file artifacts that follow the call show.
//

import Foundation
@testable import ZenCODECore
import Testing
import ZenCODERuntime

@Suite("Terminal tool-call preview")
struct TerminalToolCallPreviewFormatterTests {
    private let palette = TerminalMarkdownPalette.dark
    private let reset = TerminalStyle.reset
    private let eraseToEndOfLine = "\u{1B}[K"

    /// The text the formatter writes for `previews`, streamed in order with a
    /// terminal wide enough to repaint every row.
    private func drawn(
        _ previews: [DirectAgentToolCallPreview],
        isInteractive: Bool = true,
        columns: Int = 80
    ) -> String {
        var formatter = TerminalToolCallPreviewFormatter(
            isInteractive: isInteractive,
            lineInset: "  ",
            palette: palette
        )
        var output = ""
        for preview in previews {
            output += formatter.consume(preview, columns: { columns })
        }
        return output
    }

    /// The rows of an edit's old and new text: the reprint of a row opens with
    /// the tint of its marker and reaches the right edge with `ESC[K`.
    @Test
    func anEditRowCarriesTheTintOfItsMarkerToTheRightEdge() {
        let text = drawn([
            .toolStarted(name: "local.edit"),
            .parameterStarted(name: "path"),
            .parameterText("/work/notes.txt"),
            .parameterStarted(name: "old"),
            .parameterText("alpha beta\n"),
            .parameterStarted(name: "new"),
            .parameterText("gamma delta\n")
        ])

        let removal = "\r  " + palette.diffRemovalBackground
            + palette.diffRemoval + "- " + reset
            + palette.diffRemovalBackground + "alpha beta"
            + eraseToEndOfLine + reset
        let addition = "\r  " + palette.diffAdditionBackground
            + palette.diffAddition + "+ " + reset
            + palette.diffAdditionBackground + "gamma delta"
            + eraseToEndOfLine + reset
        #expect(text.contains(removal))
        #expect(text.contains(addition))
    }

    /// An empty row of an edit still carries its marker and the tint of the
    /// whole row, from the marker to the right edge.
    @Test
    func anEmptyEditRowCarriesTheTintOfItsMarker() {
        let text = drawn([
            .toolStarted(name: "local.edit"),
            .parameterStarted(name: "path"),
            .parameterText("/work/notes.txt"),
            .parameterStarted(name: "old"),
            .parameterText("alpha\n\n"),
            .parameterStarted(name: "new"),
            .parameterText("beta\n\n")
        ])

        let emptyRemoval = "\r  " + palette.diffRemovalBackground
            + palette.diffRemoval + "- " + reset
            + palette.diffRemovalBackground
            + eraseToEndOfLine + reset
        let emptyAddition = "\r  " + palette.diffAdditionBackground
            + palette.diffAddition + "+ " + reset
            + palette.diffAdditionBackground
            + eraseToEndOfLine + reset
        #expect(text.contains(emptyRemoval))
        #expect(text.contains(emptyAddition))
    }

    /// The rows of a patch: the signs are part of the model's text, and the
    /// rows they start carry the tints of the same artifact rows.
    @Test
    func aPatchRowCarriesTheTintOfItsSign() {
        let text = drawn([
            .toolStarted(name: "local.applyPatch"),
            .parameterStarted(name: "patch"),
            .parameterText("""
            --- a/File.swift
            +++ b/File.swift
            @@ -1,1 +1,1 @@
            -old
            +new
            """),
            .parameterEnded,
            .ended
        ])

        let removal = "\r  " + palette.diffRemovalBackground
            + palette.diffRemoval + "-" + reset
            + palette.diffRemovalBackground + "old"
            + eraseToEndOfLine + reset
        let addition = "\r  " + palette.diffAdditionBackground
            + palette.diffAddition + "+" + reset
            + palette.diffAdditionBackground + "new"
            + eraseToEndOfLine + reset
        #expect(text.contains(removal))
        #expect(text.contains(addition))
    }

    /// A row that holds no sign keeps the transcript's own background: the
    /// hunk header of a patch is repainted with its color alone.
    @Test
    func aRowWithoutASignKeepsTheTranscriptBackground() {
        let text = drawn([
            .toolStarted(name: "local.applyPatch"),
            .parameterStarted(name: "patch"),
            .parameterText("""
            --- a/File.swift
            +++ b/File.swift
            @@ -1,1 +1,1 @@
             context
            """)
        ])

        #expect(text.contains(palette.diffHunk))
        #expect(!text.contains(palette.diffAdditionBackground))
        #expect(!text.contains(palette.diffRemovalBackground))
    }

    /// A written file draws its content without a sign, so it carries no tint.
    @Test
    func contentWithoutAMarkerCarriesNoTint() {
        let text = drawn([
            .toolStarted(name: "local.write"),
            .parameterStarted(name: "path"),
            .parameterText("/work/notes.txt"),
            .parameterStarted(name: "content"),
            .parameterText("alpha beta\n")
        ])

        #expect(text.contains("alpha beta"))
        #expect(!text.contains(palette.diffAdditionBackground))
        #expect(!text.contains(palette.diffRemovalBackground))
    }

    /// A channel that is not an interactive terminal receives the plain text
    /// of the call and no repaint at all.
    @Test
    func aNonInteractiveChannelIsNeverRepainted() {
        let text = drawn([
            .toolStarted(name: "local.applyPatch"),
            .parameterStarted(name: "patch"),
            .parameterText("""
            --- a/File.swift
            +++ b/File.swift
            @@ -1,1 +1,1 @@
            -old
            +new
            """)
        ], isInteractive: false)

        #expect(!text.contains("\u{1B}"))
        #expect(text.contains("-old"))
        #expect(text.contains("+new"))
    }

    /// A row that does not fit the terminal is left as it was written: the
    /// repaint never covers cells it cannot rewrite.
    @Test
    func aRowWiderThanTheTerminalKeepsItsPlainText() {
        let text = drawn(
            [
                .toolStarted(name: "local.applyPatch"),
                .parameterStarted(name: "patch"),
                .parameterText("""
                --- a/File.swift
                +++ b/File.swift
                @@ -1,1 +1,1 @@
                -old
                """)
            ],
            columns: 8
        )

        #expect(!text.contains(palette.diffRemovalBackground))
    }
}
