//
//  TerminalTranscriptRendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
import ZenCODERuntime

/// Where the rows of a transcript are drawn. A block looks the same on every
/// surface (``TerminalTranscriptRendering``); a surface changes only what it
/// cannot carry.
enum TerminalTranscriptSurface: Sendable, Equatable {
    /// The transcript of the main chat in the terminal scrollback
    /// (``TerminalChatRenderCoordinator``): the Markdown of a response follows
    /// the width of the terminal, links become OSC 8 hyperlinks where the
    /// terminal supports them, and the code surfaces of a response reach the
    /// right edge with `ESC[K`.
    case scrollback
    /// A framed panel whose interior is `width` columns wide (the `/subagent`
    /// detail): the Markdown of a response is laid out at that width, code
    /// surfaces are padded with spaces, since an erase would paint over the
    /// frame, and only the renderer's own SGR reaches the rows, never an OSC
    /// sequence or a control character of the text.
    case panel(width: Int)
}

/// The one rendering of the blocks of a transcript, shared by the main chat
/// (``TerminalChatRenderCoordinator``, live and when it replays a restored
/// session) and the `/subagent` detail
/// (``TerminalChat/renderSubAgentTranscriptRows(_:toolDurations:width:standardErrorIsTerminal:)``),
/// so that the two cannot drift: how a block is marked and how its text is
/// formatted is decided only here and in ``TerminalTranscriptTextBlock``. Tool
/// calls share ``TerminalChat/toolPresentationRows(for:result:statusDetail:contentInsetWidth:columnWidth:includesSourceChanges:previewMerge:)``.
/// The surfaces differ only in what they do with the rendered text: the main
/// chat streams it into the scrollback, the detail cuts it into rows of its
/// width.
enum TerminalTranscriptRendering {
    /// The mark that opens a response of the assistant.
    static let assistantMark = "💬 "

    /// The title of a reasoning block
    /// (``TerminalSubAgentOverviewLayout/thinkingPlaceholder``).
    static let thinkingTitle = TerminalSubAgentOverviewLayout.thinkingPlaceholder

    /// ``thinkingTitle`` in the thinking title style, one shade lighter than
    /// the dimmed body so the label stands apart from the reasoning, reset
    /// after it.
    static let styledThinkingTitle = "\(TerminalStyle.Thinking.title)\(thinkingTitle)\(TerminalStyle.reset)"

    /// The indentation of the lines of a prompt after the first, and of the
    /// rows a prompt line wraps onto.
    static let promptContinuationIndent = "  "

    /// The lines of a submitted prompt: `> ` before its first line,
    /// ``promptContinuationIndent`` before the next ones.
    static func promptLines(_ prompt: String) -> [String] {
        prompt
            .split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
            .map { index, line in
                "\(index == 0 ? "> " : promptContinuationIndent)\(line)"
            }
    }

    /// One row of the prompt band: `row`, then `fill` (what extends the band
    /// past the text: `ESC[K`, padding spaces, or nothing), on the band
    /// background, reset after it.
    static func promptBandRow(_ row: String, fill: String = "") -> String {
        "\(TerminalStyle.Prompt.background)\(row)\(fill)\(TerminalStyle.reset)"
    }

    /// The rule between two submitted turns, `width` columns wide (at least
    /// one), in the turn separator style when `isStyled`.
    static func turnRule(width: Int, isStyled: Bool) -> String {
        let rule = String(repeating: "─", count: max(1, width))
        return isStyled ? "\(TerminalStyle.Prompt.turnSeparator)\(rule)\(TerminalStyle.reset)" : rule
    }

    /// `source` safe for a panel: every control character but the line feed
    /// (and the tab with `preservingTabs`), and every bidirectional or join
    /// control, becomes a space, and with `preservingSGR` the SGR sequences
    /// (`ESC[…m`) are kept. A CRLF counts as a line feed.
    ///
    /// The text of a block keeps its tabs before Markdown, so the parser and
    /// the code renderer own indentation and tab stops; the rendered text keeps
    /// only the renderer's SGR, since Markdown entities can decode to controls.
    static func panelSafeText(
        _ source: String,
        preservingTabs: Bool = false,
        preservingSGR: Bool = false
    ) -> String {
        let source = source.replacingOccurrences(of: "\r\n", with: "\n")
        var sanitized = ""
        sanitized.reserveCapacity(source.count)
        var cursor = source.startIndex
        while cursor < source.endIndex {
            if preservingSGR, source[cursor...].hasPrefix("\u{1B}[") {
                var end = source.index(cursor, offsetBy: 2)
                while end < source.endIndex, "0123456789;".contains(source[end]) {
                    end = source.index(after: end)
                }
                if end < source.endIndex, source[end] == "m" {
                    sanitized += source[cursor...end]
                    cursor = source.index(after: end)
                    continue
                }
            }
            let character = source[cursor]
            let isStructuralWhitespace = character == "\n" || (preservingTabs && character == "\t")
            let isControl = !isStructuralWhitespace && character.unicodeScalars.contains { scalar in
                CharacterSet.controlCharacters.contains(scalar)
                    || scalar.properties.isBidiControl
                    || scalar.properties.isJoinControl
            }
            sanitized.append(isControl ? " " : character)
            cursor = source.index(after: cursor)
        }
        return sanitized
    }
}

/// One text block of a transcript, a response of the assistant or its
/// reasoning, rendered as it streams. The main chat feeds it the deltas of
/// the model (``TerminalChatRenderCoordinator``, also when it replays a
/// restored session); the `/subagent` detail renders a whole block of the
/// agent's transcript at once (``rendered(_:kind:isTerminal:surface:)``).
/// Both therefore render a block the same way:
///
/// - a bold span glued to the end of a sentence starts a new paragraph
///   (``TerminalChatTextFormatting/normalizedBoldSectionBreak(_:state:)``);
/// - the Markdown formatter of the block's kind, set up for the surface
///   (``TerminalTranscriptSurface``);
/// - a response opens with ``TerminalTranscriptRendering/assistantMark``,
///   prepended to its first rendered output; a reasoning block is drawn in
///   the thinking style (``TerminalChatTextFormatting/renderThoughtMarkdown(_:standardErrorIsTerminal:)``).
///   The title of a reasoning block (``TerminalTranscriptRendering/thinkingTitle``)
///   is placed by the caller: the main chat writes it as soon as the
///   reasoning begins, before its Markdown has any output.
struct TerminalTranscriptTextBlock {
    enum Kind: Sendable, Equatable {
        /// A response of the assistant.
        case assistant
        /// The reasoning of the assistant.
        case thought
    }

    let kind: Kind
    /// Whether the block began and did not finish yet. The caller decides
    /// when a block begins; ``finish()`` ends it.
    var isStreaming = false
    /// Whether the mark of a response is still to be emitted: it is again
    /// after ``finish()``, so every response gets exactly one.
    private var isMarkPending = true
    private var boldBreakState = TerminalChatBoldBreakState()
    private var markdownFormatter: TerminalMarkdownStreamFormatter
    private let isTerminal: Bool
    private let isPanel: Bool

    /// A block of `kind` for `surface`. Without `isTerminal` the Markdown is
    /// left as it is and the thinking style is not applied.
    init(_ kind: Kind, isTerminal: Bool, surface: TerminalTranscriptSurface) {
        self.kind = kind
        self.isTerminal = isTerminal
        // A reasoning block keeps the stray `**` of a partial paragraph out
        // and lays out its structured content without a width: the terminal,
        // or the panel's wrap, folds it. A response lays it out at the width.
        let removesUnbalancedStrongMarkers = kind == .thought
        let usesWidthForStructuredContent = kind == .assistant
        switch surface {
        case .scrollback:
            isPanel = false
            markdownFormatter = TerminalMarkdownStreamFormatter(
                isEnabled: isTerminal,
                removesUnbalancedStrongMarkers: removesUnbalancedStrongMarkers,
                usesTerminalWidthForStructuredContent: usesWidthForStructuredContent,
                codeBlocksUseEraseToEndOfLine: kind == .assistant
            )
        case let .panel(width):
            isPanel = true
            markdownFormatter = TerminalMarkdownStreamFormatter(
                isEnabled: isTerminal,
                renderWidth: max(1, width),
                // Only renderer-owned SGR may reach a panel, never OSC.
                supportsHyperlinks: false,
                removesUnbalancedStrongMarkers: removesUnbalancedStrongMarkers,
                usesTerminalWidthForStructuredContent: usesWidthForStructuredContent
            )
        }
    }

    /// Whether a single `*` of the last delta is held back until the next one
    /// tells whether it opens a `**`.
    var holdsAsterisk: Bool {
        boldBreakState.pendingAsterisk
    }

    /// `delta` with a paragraph break before a bold span glued to the end of
    /// a sentence. Streaming-safe: the `.` and the two `*` may arrive in
    /// separate deltas, so a single `*` is held back (``holdsAsterisk``). On
    /// a panel the control characters of `delta` become spaces first.
    mutating func normalized(_ delta: String) -> String {
        let source = isPanel ? TerminalTranscriptRendering.panelSafeText(delta, preservingTabs: true) : delta
        return TerminalChatTextFormatting.normalizedBoldSectionBreak(source, state: &boldBreakState)
    }

    /// The rendering of `normalized`, text that ``normalized(_:)`` returned:
    /// its Markdown, decorated for the block's kind. Empty while the Markdown
    /// holds the text back.
    mutating func render(_ normalized: String) -> String {
        decorated(markdownFormatter.consume(normalized))
    }

    /// Ends the block: the `*` still held back and the Markdown still pending,
    /// rendered and decorated; `nil` when the block had not begun. The next
    /// response is opened by the mark again.
    mutating func finish() -> String? {
        guard isStreaming else {
            boldBreakState = TerminalChatBoldBreakState()
            return nil
        }
        let flushed = TerminalChatTextFormatting.flushBoldSectionBreak(state: &boldBreakState)
        var rendered = ""
        if !flushed.isEmpty {
            rendered += markdownFormatter.consume(flushed)
        }
        rendered += markdownFormatter.finish()
        isStreaming = false
        let output = decorated(rendered)
        isMarkPending = true
        return output
    }

    /// The whole block `text`, rendered at once as the main chat renders it
    /// streamed: begun, fed `text`, and finished.
    static func rendered(
        _ text: String,
        kind: Kind,
        isTerminal: Bool,
        surface: TerminalTranscriptSurface
    ) -> String {
        var block = TerminalTranscriptTextBlock(kind, isTerminal: isTerminal, surface: surface)
        block.isStreaming = true
        let normalized = block.normalized(text)
        let head = normalized.isEmpty ? "" : block.render(normalized)
        return head + (block.finish() ?? "")
    }

    /// `rendered` on the block's surface and in its style: on a panel only
    /// the renderer's SGR is kept, a reasoning block takes the thinking style,
    /// and the first output of a response takes the mark.
    private mutating func decorated(_ rendered: String) -> String {
        guard !rendered.isEmpty else {
            return rendered
        }
        let output = isPanel
            ? TerminalTranscriptRendering.panelSafeText(rendered, preservingSGR: true)
            : rendered
        switch kind {
        case .assistant:
            guard isMarkPending else {
                return output
            }
            isMarkPending = false
            return TerminalTranscriptRendering.assistantMark + output
        case .thought:
            return TerminalChatTextFormatting.renderThoughtMarkdown(
                output,
                standardErrorIsTerminal: isTerminal
            )
        }
    }
}
