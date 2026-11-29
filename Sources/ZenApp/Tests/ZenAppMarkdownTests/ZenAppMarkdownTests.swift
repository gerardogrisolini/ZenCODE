import Foundation
import SwiftUI
import Testing
import ZenAppTheme

@testable import ZenAppMarkdown

// MARK: - Helpers

private func plain(_ inline: ZenMarkdownInline) -> String {
    String(inline.characters)
}

/// The attributes of the run whose text is exactly `text`.
private func run(
    _ text: String,
    in inline: ZenMarkdownInline
) -> AttributedString.Runs.Run? {
    inline.runs.first { String(inline[$0.range].characters) == text }
}

private func paragraph(_ markdown: String) -> ZenMarkdownInline? {
    guard case let .paragraph(content)? = ZenMarkdownParser.blocks(from: markdown).first else {
        return nil
    }
    return content
}

private func kind(of text: String, in tokens: [ZenSyntaxToken]) -> ZenSyntaxTokenKind? {
    tokens.first { $0.text == text }?.kind
}

// MARK: - Parser

@Suite("ZenMarkdownParser")
struct ZenMarkdownParserTests {
    @Test("headings keep their level and inline text")
    func headings() {
        let blocks = ZenMarkdownParser.blocks(from: "# Title\n\n## Sub *title*\n\n###### Six")
        #expect(blocks.count == 3)
        guard case let .heading(level1, title) = blocks[0],
              case let .heading(level2, sub) = blocks[1],
              case let .heading(level6, six) = blocks[2] else {
            Issue.record("expected three headings, got \(blocks)")
            return
        }
        #expect(level1 == 1 && plain(title) == "Title")
        #expect(level2 == 2 && plain(sub) == "Sub title")
        #expect(run("title", in: sub)?.inlinePresentationIntent == .emphasized)
        #expect(level6 == 6 && plain(six) == "Six")
    }


    @Test("links, autolinks and images carry their destination")
    func links() throws {
        let content = try #require(paragraph(
            "See [the docs](https://example.com/docs), <https://zen.dev> and ![logo](https://example.com/logo.png)."
        ))
        #expect(plain(content) == "See the docs, https://zen.dev and logo.")
        #expect(run("the docs", in: content)?.link == URL(string: "https://example.com/docs"))
        #expect(run("https://zen.dev", in: content)?.link == URL(string: "https://zen.dev"))
        #expect(run("logo", in: content)?.link == URL(string: "https://example.com/logo.png"))
        #expect(run("See ", in: content)?.link == nil)
    }


    @Test("nested lists and task items")
    func nestedListsAndTasks() {
        let markdown = """
        - first
          - nested
            1. deep
        - [x] done
        - [ ] todo
        """
        let blocks = ZenMarkdownParser.blocks(from: markdown)
        guard case let .list(ordered, start, items)? = blocks.first, blocks.count == 1 else {
            Issue.record("expected one list, got \(blocks)")
            return
        }
        #expect(!ordered)
        #expect(start == 1)
        #expect(items.count == 3)
        #expect(items[0].checkbox == nil)
        #expect(items[1].checkbox == .checked)
        #expect(items[2].checkbox == .unchecked)
        guard items[0].blocks.count == 2,
              case let .paragraph(first) = items[0].blocks[0],
              case let .list(false, _, nested) = items[0].blocks[1],
              case let .list(true, deepStart, deep)? = nested.first?.blocks.last else {
            Issue.record("unexpected nesting: \(items[0].blocks)")
            return
        }
        #expect(plain(first) == "first")
        #expect(nested.count == 1)
        #expect(deepStart == 1 && deep.count == 1)
        guard case let .paragraph(done)? = items[1].blocks.first else {
            Issue.record("task item without paragraph")
            return
        }
        #expect(plain(done) == "done")
    }



    @Test("tables keep header, alignments and rows")
    func tables() {
        let markdown = """
        | Name | Count | Price |
        |:-----|:-----:|------:|
        | **a** | 1 | `2` |
        | b | 3 | 4 |
        """
        guard case let .table(header, alignments, rows)? = ZenMarkdownParser.blocks(from: markdown).first else {
            Issue.record("expected a table")
            return
        }
        #expect(header.map(plain) == ["Name", "Count", "Price"])
        #expect(alignments == [.left, .center, .right])
        #expect(rows.count == 2)
        #expect(rows.map { $0.map(plain) } == [["a", "1", "2"], ["b", "3", "4"]])
        #expect(run("a", in: rows[0][0])?.inlinePresentationIntent == .stronglyEmphasized)
        #expect(run("2", in: rows[0][2])?.inlinePresentationIntent == .code)

        guard case let .table(_, unaligned, _)? = ZenMarkdownParser.blocks(from: "| a | b |\n|---|---|\n| 1 | 2 |").first else {
            Issue.record("expected a table")
            return
        }
        #expect(unaligned == [.none, .none])
    }

    @Test("fenced code keeps its language and drops the trailing newline")
    func fencedCode() {
        let blocks = ZenMarkdownParser.blocks(from: "```swift\nlet x = 1\nprint(x)\n```\n\n```\nplain\n```")
        #expect(blocks == [
            .code(language: "swift", code: "let x = 1\nprint(x)"),
            .code(language: nil, code: "plain")
        ])
    }





}

// MARK: - Inline style

@Suite("ZenMarkdownInlineStyle")
struct ZenMarkdownInlineStyleTests {
}

// MARK: - Syntax highlighting

@Suite("ZenSyntaxHighlighter")
struct ZenSyntaxHighlighterTests {





}

// MARK: - Diff

@Suite("ZenDiff")
struct ZenDiffTests {

}

// MARK: - View

@Suite("ZenMarkdownView")
@MainActor
struct ZenMarkdownViewTests {
}
