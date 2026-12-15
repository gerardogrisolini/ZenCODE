//
//  TerminalMarkdownStreamFormatter+Thinking.swift
//  ZenCODE
//

import Markdown
import ZenCODERuntime

extension TerminalMarkdownStreamFormatter {
    func thinkingTitleDocument(_ tail: String) -> Document {
        let source = "**" + Self.inlineParsingSentinel + tail
        return Document(parsing: sanitizedMarkdownSource(source))
    }

    /// A trailing `**` inside code or nested emphasis need not close the
    /// title. Commit only when the parser confirms a complete strong span.
    func closedThinkingTitleTail(_ tail: Substring) -> String? {
        guard !tail.hasSuffix("****") else { return nil }
        let document = thinkingTitleDocument(String(tail))
        guard document.childCount == 1, let paragraph = document.child(at: 0) as? Paragraph,
              paragraph.child(at: 0) is Strong else { return nil }
        // A literal underscore in an identifier inside an already closed
        // strong span cannot pair with one in the next title.
        let delimiters = Self.closedPrefixDelimiterScalars.subtracting(["_"])
        for child in paragraph.children where !(child is LineBreak) {
            // swift-markdown may leave an empty Text before a hard break.
            if let text = child as? Text, text.string.isEmpty { continue }
            guard child is Strong, Self.inlineChildrenAreClosed(child, rejecting: delimiters) else { return nil }
        }
        return renderParsedInlineFragment(document)
    }

    /// A reasoning summary can be an entire line of adjacent `**titles**`.
    /// Unlike ordinary inline prose it may never get the whitespace boundary
    /// required by `InlineSpanBoundaryScanner`. Stream the plain title text,
    /// leaving any ambiguous delimiter or richer Markdown to the formatter.
    enum ThinkingTitleStream {
        case start, open, closed

        var isActive: Bool { self != .start }

        mutating func consume(_ source: String) -> (output: String, end: String.Index) {
            var tail = source[...]
            var output = ""
            while !tail.isEmpty {
                if self != .open {
                    // A marker can arrive a star at a time. Do not start a
                    // new row until there is text to put on it.
                    if tail == "*" || tail == "**" { break }
                    guard tail.hasPrefix("**"), let first = tail.dropFirst(2).first,
                          !["*", "/", "."].contains(first), !first.isWhitespace else {
                        self = .start
                        break
                    }
                    if self == .closed { output += "\n" }
                    tail = tail.dropFirst(2)
                    self = .open
                }

                var plain = tail.prefix { character in
                    !TerminalMarkdownStreamFormatter.streamingStopChars.contains(character)
                        && !["\\", "&", "\"", "'"].contains(character)
                }
                // Keep one space for flanking: a following `**` could be an
                // operator rather than the closer of this title.
                if plain.last?.isWhitespace == true { plain = plain.dropLast() }
                if !plain.isEmpty {
                    output += TerminalStyle.Attribute.bold + plain + TerminalStyle.reset
                    tail = tail[plain.endIndex...]
                }
                guard tail.hasPrefix("**") else { break }
                tail = tail.dropFirst(2)
                self = .closed
            }
            return (output, tail.startIndex)
        }
    }
}
