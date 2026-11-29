//
//  TerminalMarkdownStreamFormatterTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/05/26.
//

import Foundation
import Testing
@testable import ZenCODECore

/// Coverage for the incremental prose-streaming feature in
/// `TerminalMarkdownStreamFormatter`. Simple prose should appear immediately
/// (before the newline arrives) while markdown constructs (headings, lists,
/// tables, code fences) and inline markers are never emitted raw. When a line
/// is partially emitted (prefix streamed, tail buffered because of a marker),
/// completing the line must render the tail through the inline markdown
/// renderer so formatting is preserved.
@Suite
struct TerminalMarkdownStreamFormatterTests {

    private func makeFormatter() -> TerminalMarkdownStreamFormatter {
        TerminalMarkdownStreamFormatter(
            isEnabled: true,
            renderWidth: 80,
            supportsHyperlinks: false
        )
    }

    // MARK: (b) Inline markdown remains formatted across deltas

    @Test
    func boldMarkerSplitAcrossDeltas() {
        var formatter = makeFormatter()

        // The first '*' halts incremental emission (it is a streamingStopChar).
        // The second delta completes the bold span. The tail must render bold.
        let first = formatter.consume("Value is *")
        #expect(first == "Value is ")

        let rest = formatter.consume("*bold**.\n")
        let rendered = first + rest

        #expect(rendered.contains("\u{1B}[1mbold\u{1B}[0m"))
        #expect(!rendered.contains("**bold**"))
    }

    @Test
    func finishDoesNotDuplicatePartiallyEmittedContent() {
        var formatter = makeFormatter()

        let streamed = formatter.consume("Hello World")
        #expect(streamed == "Hello World")

        let rest = formatter.finish()
        #expect(rest.isEmpty)
    }

    // MARK: (f) Unicode boundaries across deltas

    @Test
    func zwjGraphemeSplitAcrossDeltasIsPreservedBeforeInlineTail() {
        var formatter = makeFormatter()

        let rendered = formatter.consume("Pair 👨")
            + formatter.consume("\u{200D}👩 `code`\n")

        #expect(TerminalANSIText.stripANSI(rendered).contains("Pair 👨\u{200D}👩 code"))
        #expect(rendered.contains("\u{1B}[38;5;180mcode\u{1B}[0m"))
    }

    @Test
    func tableHeaderIsNotEmittedRaw() {
        var formatter = makeFormatter()
        // A line with pipes could be a GFM table header; it must buffer.
        let partial = formatter.consume("| A | B |")
        #expect(partial.isEmpty)
    }
}
