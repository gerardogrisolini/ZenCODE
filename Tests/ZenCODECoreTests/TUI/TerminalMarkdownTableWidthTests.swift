//
//  TerminalMarkdownTableWidthTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//

import Markdown
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// A Markdown table keeps every row within the width it is given, including
/// the columns that enclosing lists and quotes prepend to its lines, so the
/// terminal never folds a row and breaks the borders.
@Suite
struct TerminalMarkdownTableWidthTests {
    private static let wideTable = """
    | Area | Problema | Soluzione proposta |
    |------|----------|--------------------|
    | Rendering | La tabella markdown non tiene conto della larghezza del terminale | Calcolare la larghezza disponibile |
    """

    private static func indented(_ text: String, by prefix: String) -> String {
        text.split(separator: "\n").map { prefix + $0 }.joined(separator: "\n")
    }

    private static func rendered(_ markdown: String, width: Int) -> [String] {
        var renderer = TerminalSwiftMarkdownRenderer(renderWidth: width, palette: .dark)
        return renderer.visit(Document(parsing: markdown))
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private static func visibleRows(_ lines: [String]) -> [String] {
        lines.map(TerminalANSIText.stripANSI)
    }

    private static func tableRows(_ lines: [String]) -> [String] {
        visibleRows(lines).filter { row in ["┌", "│", "├", "└"].contains { row.contains($0) } }
    }

    @Test(arguments: [
        ("10. Decimo\n\n", "    ", "    "),
        ("- Esterno\n  1. Interno\n\n", "     ", "     "),
        ("> - Voce\n>\n", ">   ", "▌     "),
    ])
    func tableInsideEnclosingBlocksFitsTheWidth(
        opening: String,
        sourcePrefix: String,
        renderedPrefix: String
    ) {
        let markdown = opening + Self.indented(Self.wideTable, by: sourcePrefix)
        let rows = Self.tableRows(Self.rendered(markdown, width: 50))

        #expect(rows.count == 5)
        #expect(rows.allSatisfy { row in
            ["┌", "│", "├", "└"].contains { row.hasPrefix(renderedPrefix + $0) }
        })
        #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) == 50 })
    }

    @Test
    func manyColumnsShrinkBelowThreeColumnsWhenTheyOtherwiseOverflow() {
        let markdown = """
        | A | B | C | D | E | F | G | H |
        |---|---|---|---|---|---|---|---|
        | alpha | beta | gamma | delta | epsilon | zeta | eta | theta |
        """
        let rows = Self.visibleRows(Self.rendered(markdown, width: 40))

        #expect(rows.count == 5)
        #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) <= 40 })
        #expect(Set(rows.map(TerminalANSIText.visibleWidth)).count == 1)
    }

    @Test(arguments: [40, 24, 16, 6])
    func evenTheMinimumGridCanBeTooWide(width: Int) {
        let headers = "ABCDEFGHIJ".map(String.init)
        let table = [headers, Array(repeating: "---", count: 10), Array(repeating: "data", count: 10)]
            .map { "> |" + $0.joined(separator: "|") + "|" }.joined(separator: "\n")
        let rows = Self.visibleRows(Self.rendered(table, width: width))
        #expect(headers.allSatisfy { rows.joined().contains($0) })
        #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) <= width })
    }

    @Test
    func streamedQuoteKeepsTheTableTogether() {
        let table = Self.indented(Self.wideTable, by: "> ")
        var formatter = TerminalMarkdownStreamFormatter(
            isEnabled: true, renderWidth: 41, supportsHyperlinks: false, palette: .dark
        )
        var output = ""
        for line in (table + "\n> after").split(separator: "\n") {
            output += formatter.consume(String(line) + "\n")
        }
        output += formatter.finish()
        let lines = output.split(separator: "\n").map(String.init)
        #expect(Self.tableRows(lines) == Self.tableRows(Self.rendered(table, width: 40)))
        #expect(Self.visibleRows(lines).last == "▌ after")
    }

    @Test
    func shrinkingKeepsCellsThatAlreadyFitTheirColumn() {
        let markdown = """
        | # | Descrizione molto lunga che deve essere troncata | X |
        |---|---|---|
        | 1 | Questa riga contiene un testo davvero lungo per forzare il troncamento | ✓ |
        | 2 | Breve | |
        """
        let rows = Self.visibleRows(Self.rendered(markdown, width: 40))

        #expect(rows.count == 6)
        #expect(rows[1].hasPrefix("│ # │ Descrizione"))
        #expect(rows[1].hasSuffix("│ X │"))
        #expect(rows[3].hasPrefix("│ 1 │ Questa"))
        #expect(rows[3].hasSuffix("│ ✓ │"))
        #expect(rows[4].hasPrefix("│ 2 │ Breve "))
        #expect(rows[4].hasSuffix("│   │"))
        #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) == 40 })
    }
}
