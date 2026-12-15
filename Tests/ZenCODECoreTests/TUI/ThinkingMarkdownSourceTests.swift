//
//  ThinkingMarkdownSourceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Testing
import ZenCODECore

@Suite
struct ThinkingMarkdownSourceTests {
    @Test
    func gluedTitlesSeparateBeforeTheSecondTitleCloses() {
        let deltas = ["**Prima", "**", "*", "*", "Sec", "onda", "*", "*", "**Terza"]
        let expected = [
            "Prima", "**Prima**", "**Prima**", "**Prima**", "**Prima**  \nSec",
            "**Prima**  \nSeconda", "**Prima**  \nSeconda", "**Prima**  \n**Seconda**",
            "**Prima**  \n**Seconda**  \nTerza",
        ]
        var source = ""
        for (index, delta) in deltas.enumerated() {
            source += delta
            #expect(ThinkingMarkdownSource.normalized(source) == expected[index])
            #expect(ThinkingMarkdownSource.hasBalancedStrongMarkers(in: source) == (index == 1 || index == 7))
        }
    }

    @Test
    func completeGluedTitlesKeepTheirBoldDelimiters() {
        let source = "**Preparing in-memory smoke test****Checking context-menu disabling**"
        let expected = "**Preparing in-memory smoke test**  \n**Checking context-menu disabling**"
        #expect(ThinkingMarkdownSource.normalized(source) == expected)
        #expect(ThinkingMarkdownSource.hasBalancedStrongMarkers(in: source))
    }

    @Test(arguments: ["**Preparing the smoke", "Preparing the smoke**", "**Preparing the smoke*"])
    func strayStrongDelimitersDoNotHideText(_ source: String) {
        #expect(ThinkingMarkdownSource.normalized(source) == "Preparing the smoke")
        #expect(!ThinkingMarkdownSource.hasBalancedStrongMarkers(in: source))
    }

    @Test(arguments: [
        "Checking the **tests** first, then *one* more.",
        "**Checking *one*** and ***two***.",
        "**Checking *one***",
        "2 * 3 and a literal *",
        "Escaped \\**asterisks and a literal *",
        "2**10, 3**-2, 2**(3), base**exp, 2 ** 10, 2 **10 and 2** 10",
        "Search src/**/*.swift, **/*.md, assets/**, assets/file** and **.json",
        "Run `**not bold**` and ``a ` ** b`` now.",
        "On two lines: ``a **\nand ** b``.",
    ])
    func sourceWithoutStrayStrongDelimitersIsPreserved(_ source: String) {
        #expect(ThinkingMarkdownSource.normalized(source) == source)
        #expect(ThinkingMarkdownSource.hasBalancedStrongMarkers(in: source))
    }

    @Test
    func hidingAStrongOpenerKeepsLiteralSingleAsterisks() {
        let text = "Checking a literal * and src/file*"
        #expect(ThinkingMarkdownSource.normalized("**" + text) == text)
        #expect(!ThinkingMarkdownSource.hasBalancedStrongMarkers(in: "**" + text))
    }

    @Test
    func unmatchedBacktickDoesNotHideTheRestOfTheParagraph() {
        let source = "A lone ` backtick and **unfinished"
        #expect(ThinkingMarkdownSource.normalized(source) == "A lone ` backtick and unfinished")
        #expect(!ThinkingMarkdownSource.hasBalancedStrongMarkers(in: source))
    }

    @Test(arguments: ["~~~", "```"])
    func fencedCodeIsPreservedWhileOpenAndAfterClosing(_ delimiter: String) {
        let opening = delimiter + String(delimiter.prefix(1))
        let fence = "  \(opening)text\r\n**literal* and `\r\n\(delimiter)\r\n\(opening) not a closer\r\n**still code\r\n"
        #expect(ThinkingMarkdownSource.normalized(fence) == fence)
        #expect(ThinkingMarkdownSource.hasBalancedStrongMarkers(in: fence))

        let closed = fence + "   \(delimiter)\(delimiter) \t\r\n"
        #expect(ThinkingMarkdownSource.normalized(closed + "**Outside****Next") == closed + "**Outside**  \nNext")
        #expect(!ThinkingMarkdownSource.hasBalancedStrongMarkers(in: closed + "**Outside****Next"))
    }
}
