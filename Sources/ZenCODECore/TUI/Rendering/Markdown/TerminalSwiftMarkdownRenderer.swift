//
//  TerminalSwiftMarkdownRenderer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import Foundation
import Markdown
import ZenCODERuntime

struct TerminalSwiftMarkdownRenderer: MarkupVisitor {
    typealias Result = String

    static let reset = TerminalStyle.reset
    private static let bold = TerminalStyle.Attribute.bold
    private static let italic = TerminalStyle.Attribute.italic
    private static let strikethrough = TerminalStyle.Attribute.strikethrough
    static let dim = TerminalStyle.Markdown.dim
    private static let bullet = TerminalStyle.Markdown.bullet
    private static let link = TerminalStyle.Markdown.link
    private static let quoteBar = TerminalStyle.Markdown.quoteBar
    static let tableBorder = TerminalStyle.Markdown.tableBorder
    static let tableHeader = TerminalStyle.Markdown.tableHeader

    /// Sentinel text placed in every cell of a body row to request an in-table
    /// horizontal separator instead of a normal data row. The renderer detects
    /// rows whose cells contain only this marker and emits a middle border
    /// (`├───┼───┤`), producing a visual divider between row groups without
    /// breaking the single GFM table.
    static let tableSeparatorRowSentinel = "\u{E000}"

    /// Builds a GFM table row whose every cell carries the separator sentinel
    /// so the renderer draws a horizontal divider when the table is rendered.
    static func tableSeparatorRow(columnCount: Int) -> String {
        let cells = Array(repeating: tableSeparatorRowSentinel, count: max(columnCount, 1))
        return "| " + cells.joined(separator: " | ") + " |"
    }

    /// Visible-column bounds used when drawing thematic breaks.
    private static let maxRuleWidth = 80
    private static let defaultRuleWidth = 40
    private static let minRuleWidth = 8

    /// Indentation applied per nested-list level.
    private static let nestedIndent = "  "

    /// True when the host terminal advertises OSC 8 hyperlink support. Most
    /// modern terminals do; fall back to inline `<url>` annotations otherwise.
    let supportsHyperlinks: Bool

    /// Visible width of a checkbox marker (`[x] ` or `[ ] `), including the
    /// trailing space. Used to compute continuation indentation for list items.
    private static let checkboxMarkerWidth = 4

    /// Maximum visible width of a URL in the non-hyperlink fallback before it
    /// is truncated with an ellipsis. Keeps long URLs from disrupting layout.
    private static let maxFallbackURLWidth = 40

    /// An injected width makes tests deterministic. Production leaves this nil
    /// so each render observes terminal resizes through `TerminalWidth`.
    private let fixedRenderWidth: Int?

    /// Shared with the streaming formatter to preserve Markdown semantics.
    private let palette: TerminalMarkdownPalette

    /// Whether code surfaces reach the right edge with `ESC[K` instead of
    /// padding spaces (see `TerminalCodeBlockRenderer.renderBackgroundRow`).
    private let codeBlocksUseEraseToEndOfLine: Bool

    /// Whether the text of the source keeps its SGR sequences: only for Markdown
    /// that ZenCODE itself colored, such as the task section.
    var preservesSGR = false

    /// Visible width used for rules, tables, and code surfaces. The shared
    /// lookup is short-lived and has no terminal input/output interaction.
    var renderWidth: Int {
        fixedRenderWidth ?? TerminalWidth.current(
            descriptors: [1, 2, 0],
            fallback: 0
        )
    }

    private static let nestedListLinePrefix = "\u{E000}"

    private var listDepth = 0

    /// A block that prefixes the lines of its content once they are laid out:
    /// a list item (its marker, then the continuation indent), a nested list
    /// (its indent), or a quote (its bar).
    private enum EnclosingBlock {
        case listItem(contentIndent: Int)
        case nestedList
        case blockQuote
    }

    /// The blocks enclosing the one being rendered, outermost first.
    private var enclosingBlocks: [EnclosingBlock] = []

    init(
        supportsHyperlinks: Bool = false,
        renderWidth: Int = 0,
        palette: TerminalMarkdownPalette? = nil,
        codeBlocksUseEraseToEndOfLine: Bool = false
    ) {
        self.supportsHyperlinks = supportsHyperlinks
        self.fixedRenderWidth = renderWidth > 0 ? renderWidth : nil
        self.palette = palette ?? .detected
        self.codeBlocksUseEraseToEndOfLine = codeBlocksUseEraseToEndOfLine
    }

    mutating func defaultVisit(_ markup: Markup) -> String {
        renderChildren(of: markup)
    }

    mutating func visitDocument(_ document: Document) -> String {
        listDepth = 0
        defer { listDepth = 0 }
        let rendered = renderChildren(of: document, separator: "\n\n")
        // Safety fallback: strip any nested-list line markers that leaked
        // through due to an unexpected control-flow path. The marker uses a
        // Private Use Area character that would render as an invisible glyph
        // if it reached the terminal.
        if rendered.contains(Self.nestedListLinePrefix) {
            return rendered.replacingOccurrences(of: Self.nestedListLinePrefix, with: "")
        }
        return rendered
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> String {
        guard let counts = artifactMetadataCounts(in: paragraph) else {
            return renderChildren(of: paragraph)
        }
        return paragraph.children.enumerated().map { index, child in
            index == 1 ? counts : visit(child)
        }.joined()
    }

    /// Artifact metadata stays ordinary Markdown at the transport boundary.
    /// Recognize only its canonical first line, leaving other prose and code alone.
    private func artifactMetadataCounts(in paragraph: Paragraph) -> String? {
        guard paragraph.parent is Document else { return nil }
        let children = Array(paragraph.children)
        guard children.count >= 2,
              let metadata = children[0] as? Strong,
              let text = children[1] as? Text,
              children.count == 2 || children[2] is SoftBreak || children[2] is LineBreak,
              Self.isArtifactMetadataLabel(metadata) else {
            return nil
        }
        let tokens = text.string.split(separator: " ")
        guard tokens.count == 2 || (tokens.count == 3 && tokens[2] == "(binary)"),
              tokens[0].first == "+", tokens[1].first == "-",
              tokens.prefix(2).allSatisfy({ token in
                  !token.dropFirst().isEmpty && token.dropFirst().utf8.allSatisfy { (48...57).contains($0) }
              }) else {
            return nil
        }
        let suffix = tokens.count == 3 ? " (binary)" : ""
        guard text.string == "  \(tokens[0]) \(tokens[1])\(suffix)" else { return nil }
        return "  \(palette.diffAddition)\(tokens[0])\(Self.reset) "
            + "\(palette.diffRemoval)\(tokens[1])\(Self.reset)\(suffix)"
    }

    /// The `**<status> `path`**` label that opens a canonical artifact
    /// metadata line. Shared with the stream formatter, which must not split
    /// such a label from its counts by an early inline emission.
    static func isArtifactMetadataLabel(_ metadata: Strong) -> Bool {
        let label = Array(metadata.children)
        guard label.count == 2, label[1] is InlineCode,
              let status = label[0] as? Text else {
            return false
        }
        return ["added ", "modified ", "deleted ", "unknown "].contains(status.string)
    }

    mutating func visitHeading(_ heading: Heading) -> String {
        let level = max(1, min(heading.level, palette.headingStyles.count))
        let style = palette.headingStyles[level - 1]
        let body = renderChildren(of: heading)
        return applyStyle(style, to: body)
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> String {
        enclosingBlocks.append(.blockQuote)
        let body = renderChildren(of: blockQuote, separator: "\n")
        enclosingBlocks.removeLast()
        // Each line gets a quote bar prefix. Continuation lines from nested
        // blocks (lists, code blocks) are indented to align with the text
        // column after the bar, keeping the quote visually coherent.
        let prefix = "\(Self.quoteBar)▌\(Self.reset) "
        let indent = String(repeating: " ", count: 2)
        let quoted = body
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if line.isEmpty {
                    return "\(Self.quoteBar)▌\(Self.reset)"
                }
                // Lines already indented from nested content get aligned
                // under the quote text column.
                if line.first == " " || line.first == "\t" {
                    return "\(prefix)\(applyStyle(Self.dim, to: "\(indent)\(line)"))"
                }
                return "\(prefix)\(applyStyle(Self.dim, to: String(line)))"
            }
            .joined(separator: "\n")
        return quoted
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) -> String {
        listDepth += 1
        defer { listDepth -= 1 }
        let glyphs = MarkdownPresentation.bulletGlyphs
        let glyph = glyphs[(listDepth - 1) % glyphs.count]
        var renderedItems: [String] = []
        enterNestedList()
        for item in unorderedList.listItems {
            renderedItems.append(renderListItem(item, marker: glyph))
        }
        exitNestedList()
        let rendered = indentNestedList(renderedItems.joined(separator: "\n"))
        return listDepth > 1 ? markNestedListLines(rendered) : rendered
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) -> String {
        listDepth += 1
        defer { listDepth -= 1 }
        var number = Int(orderedList.startIndex)
        var renderedItems: [String] = []
        enterNestedList()
        for item in orderedList.listItems {
            renderedItems.append(renderListItem(item, marker: "\(number)."))
            number += 1
        }
        exitNestedList()
        let rendered = indentNestedList(renderedItems.joined(separator: "\n"))
        return listDepth > 1 ? markNestedListLines(rendered) : rendered
    }

    mutating func visitListItem(_ listItem: ListItem) -> String {
        renderChildren(of: listItem, separator: "\n")
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> String {
        let trimmedCode = codeBlock.code.hasSuffix("\n")
        ? String(codeBlock.code.dropLast())
        : codeBlock.code
        return TerminalCodeBlockRenderer.renderBlock(
            trimmedCode,
            language: codeBlock.language,
            width: renderWidth,
            palette: palette,
            usesEraseToEndOfLine: codeBlocksUseEraseToEndOfLine
        )
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> String {
        let width = renderWidth > 0 ? min(renderWidth, Self.maxRuleWidth) : Self.defaultRuleWidth
        return "\(Self.dim)\(String(repeating: "─", count: max(Self.minRuleWidth, width)))\(Self.reset)"
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> String {
        "\(palette.inlineCodeBackground)\(palette.inlineCodeForeground)\(inlineCode.code)\(Self.reset)"
    }

    mutating func visitStrong(_ strong: Strong) -> String {
        applyStyle(Self.bold, to: renderChildren(of: strong))
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> String {
        applyStyle(Self.italic, to: renderChildren(of: emphasis))
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) -> String {
        applyStyle(Self.strikethrough, to: renderChildren(of: strikethrough))
    }

    mutating func visitLink(_ link: Link) -> String {
        let label = renderChildren(of: link)
        guard let destination = link.destination.map(Self.safeDestination),
            !destination.isEmpty,
            TerminalANSIText.stripANSI(label) != destination else {
            return label
        }
        if supportsHyperlinks {
            // Only web links become clickable, never `file:` or an app scheme.
            let scheme = destination.lowercased()
            guard scheme.hasPrefix("http://") || scheme.hasPrefix("https://") else {
                return label
            }
            let open = "\u{1B}]8;;\(destination)\u{1B}\u{5C}"
            let close = "\u{1B}]8;;\u{1B}\u{5C}"
            return "\(open)\(applyStyle(Self.link, to: label))\(close)"
        }
        let displayURL: String
        if destination.count > Self.maxFallbackURLWidth {
            displayURL = String(destination.prefix(Self.maxFallbackURLWidth - 1)) + "…"
        } else {
            displayURL = destination
        }
        return "\(applyStyle(Self.link, to: label)) \(Self.dim)<\(displayURL)>\(Self.reset)"
    }

    mutating func visitImage(_ image: Image) -> String {
        let label = renderChildren(of: image)
        let alt = label.isEmpty ? "image" : label
        guard let source = image.source.map(Self.safeDestination), !source.isEmpty else {
            return "\(Self.dim)🖼 \(alt)\(Self.reset)"
        }
        return "\(Self.dim)🖼 \(alt) <\(source)>\(Self.reset)"
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> String {
        guard !Self.isHTMLComment(inlineHTML.rawHTML) else {
            return ""
        }
        return "\(palette.inlineCodeBackground)\(palette.inlineCodeForeground)\(inlineHTML.rawHTML)\(Self.reset)"
    }

    mutating func visitHTMLBlock(_ htmlBlock: HTMLBlock) -> String {
        if let trailingMarkdown = MarkdownPresentation.contentAfterLeadingHTMLComment(htmlBlock.rawHTML) {
            guard !trailingMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ""
            }
            return visit(Document(parsing: trailingMarkdown))
        }
        return "\(Self.dim)\(htmlBlock.rawHTML)\(Self.reset)"
    }

    private static func isHTMLComment(_ rawHTML: String) -> Bool {
        rawHTML.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<!--")
    }

    mutating func visitTable(_ table: Table) -> String {
        renderTable(table)
    }

    /// Soft breaks (single newline in source) are rendered as a newline in the
    /// terminal. Unlike HTML, where a soft break may collapse to a space, the
    /// TUI benefits from preserving the line break for readability.
    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> String {
        "\n"
    }

    /// Hard breaks (two trailing spaces or a backslash) are also rendered as a
    /// newline, matching the visual intent of the author.
    mutating func visitLineBreak(_ lineBreak: LineBreak) -> String {
        "\n"
    }

    /// The source was made safe, but an entity of the text decodes to a control
    /// character only here, in the parsed text. The joiners that the source of
    /// the main chat kept stay.
    mutating func visitText(_ text: Text) -> String {
        TerminalTranscriptRendering.panelSafeText(
            text.string, preservingTabs: true, preservingSGR: preservesSGR, preservingJoiners: true
        )
    }

    /// A link or image destination, where entities decode too, on one line and
    /// without control characters.
    private static func safeDestination(_ destination: String) -> String {
        TerminalTranscriptRendering.panelSafeText(destination)
            .replacingOccurrences(of: "\n", with: " ")
    }

    mutating func renderChildren(
        of markup: Markup,
        separator: String = ""
    ) -> String {
        var rendered: [String] = []
        for child in markup.children {
            rendered.append(visit(child))
        }
        return rendered.joined(separator: separator)
    }

    func applyStyle(_ style: String, to content: String) -> String {
        let restyled = content.replacingOccurrences(
            of: Self.reset,
            with: "\(Self.reset)\(style)"
        )
        return "\(style)\(restyled)\(Self.reset)"
    }

    /// Records the indent `indentNestedList` will give the items of the list
    /// being rendered, when it is nested. Balanced by `exitNestedList`.
    private mutating func enterNestedList() {
        if listDepth > 1 {
            enclosingBlocks.append(.nestedList)
        }
    }

    private mutating func exitNestedList() {
        if listDepth > 1 {
            enclosingBlocks.removeLast()
        }
    }

    /// Visible columns that the enclosing blocks prepend to a line of the block
    /// being rendered. It replays, from the innermost block outward, the
    /// prefixes of `renderListItem`, `indentNestedList`, and `visitBlockQuote`:
    /// a list item does not indent the lines of a nested list, which carry
    /// their own indent, and a quote aligns an indented line two columns
    /// further. A first item line takes a marker as wide as the continuation
    /// indent, so the result holds for every line of the block.
    var enclosingIndentWidth: Int {
        var width = 0
        var startsWithWhitespace = false
        var isNestedListLine = false
        for block in enclosingBlocks.reversed() {
            switch block {
            case let .listItem(contentIndent):
                if isNestedListLine {
                    isNestedListLine = false
                } else {
                    width += contentIndent
                    startsWithWhitespace = true
                }
            case .nestedList:
                width += Self.nestedIndent.count
                startsWithWhitespace = true
                isNestedListLine = true
            case .blockQuote:
                width += startsWithWhitespace && !isNestedListLine ? 4 : 2
                startsWithWhitespace = false
                isNestedListLine = false
            }
        }
        return width
    }

    /// Indents the rendered content of a nested list one level deeper than its
    /// parent so the hierarchy is visible. Top-level lists stay flush left.
    private func indentNestedList(_ content: String) -> String {
        guard listDepth > 1 else {
            return content
        }
        return content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { Self.nestedIndent + $0 }
            .joined(separator: "\n")
    }

    /// Marks lines that came from a nested list so the parent list item can avoid
    /// applying paragraph continuation indentation to them. The marker is private
    /// to this renderer and is stripped before output is returned.
    private func markNestedListLines(_ content: String) -> String {
        content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { Self.nestedListLinePrefix + $0 }
            .joined(separator: "\n")
    }

    private func unmarkNestedListLine(_ line: String) -> (line: String, isNestedListLine: Bool) {
        guard line.hasPrefix(Self.nestedListLinePrefix) else {
            return (line, false)
        }
        return (String(line.dropFirst(Self.nestedListLinePrefix.count)), true)
    }

    private mutating func renderListItem(
        _ listItem: ListItem,
        marker: String
    ) -> String {
        let checkbox = listItem.checkbox.map {
            switch $0 {
            case .checked:
                return "\(palette.inlineCodeForeground)[x]\(Self.reset) "
            case .unchecked:
                return "\(Self.bullet)[ ]\(Self.reset) "
            }
        } ?? ""
        let checkboxWidth = listItem.checkbox == nil ? 0 : Self.checkboxMarkerWidth
        enclosingBlocks.append(.listItem(contentIndent: marker.count + checkboxWidth + 1))
        let content = renderChildren(of: listItem, separator: "\n")
        enclosingBlocks.removeLast()
        let lines = content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        let renderedMarker = "\(Self.bullet)\(marker)\(Self.reset)"
        guard let firstRawLine = lines.first else {
            return "\(renderedMarker) \(checkbox)"
        }

        let firstLine = unmarkNestedListLine(firstRawLine).line
        let continuationIndent = String(repeating: " ", count: marker.count + checkboxWidth + 1)
        let first = "\(renderedMarker) \(checkbox)\(firstLine)"
        let rest = lines.dropFirst()
            .map { rawLine -> String in
                let line = unmarkNestedListLine(rawLine)
                if line.isNestedListLine {
                    return "\n\(line.line)"
                }
                return "\n\(continuationIndent)\(line.line)"
            }
            .joined()
        return first + rest
    }
}
