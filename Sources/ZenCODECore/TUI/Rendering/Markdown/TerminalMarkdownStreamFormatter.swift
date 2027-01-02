//
//  TerminalMarkdownStreamFormatter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/05/26.
//

import Foundation
import Markdown
import ZenCODERuntime

public struct TerminalMarkdownStreamFormatter {
    static let reset = TerminalStyle.reset
    static let dim = TerminalStyle.Markdown.dim
    private static let maxBufferedLineLength = 240
    private static let maxMarkdownBufferedLineLength = 2_000
    // Soft cap driving incremental streaming; only constructs still open (a list
    // item with many children) are affected, as lists/quotes flush per item/line.
    static let maxBufferedBlockLineCount = 16
    static let maxBufferedBlockCharacterCount = 2_000
    // Last-resort cap: the soft cap never truncates a block mid-structure, so a
    // single deeply-nested item keeps buffering until this force-flush bound.
    static let hardBufferedBlockLineCount = 80
    static let hardBufferedBlockCharacterCount = 12_000
    // Dedicated cap for GFM tables, which need the whole block for column widths
    // and are therefore exempt from the soft cap. Exceeding it degrades
    // explicitly (see `flushTruncatedTable`).
    static let maxBufferedTableLineCount = 64
    static let maxBufferedTableCharacterCount = 8_000
    static let tableTruncationMarker = "… table truncated"
    /// Characters that halt incremental streaming of a prose line: they could
    /// begin an inline element or a table cell separator, so everything from
    /// the first one stays buffered. Markers split across deltas are covered
    /// because their first character already halts emission.
    static let streamingStopChars: Set<Character> = [
        "`", "*", "_", "~", "[", "<", "|", "\r"
    ]
    /// A non-whitespace, non-punctuation prefix used only while parsing an
    /// inline tail. It prevents the tail from being reinterpreted as a new block
    /// when its logical line has already streamed prose before it. A private-use
    /// character, which the renderer's control sanitizing leaves in place (a
    /// zero-width space is a format character and would become a space).
    static let inlineParsingSentinel = "\u{E001}"
    /// Keep the whitespace definition used by `trimmingCharacters(in:)` while
    /// incrementally classifying a line start for safe prose streaming.
    static let blockMarkerWhitespace = CharacterSet.whitespaces

    private let isEnabled: Bool
    private let fixedRenderWidth: Int?
    let supportsHyperlinks: Bool
    let removesUnbalancedStrongMarkers: Bool
    /// Visible columns occupied by presentation added after Markdown rendering,
    /// such as nested sub-agent response indentation.
    let presentationPrefixWidth: Int
    let palette: TerminalMarkdownPalette
    /// Whether fenced code and its header reach the right edge with `ESC[K`
    /// instead of padding spaces. Only for surfaces whose rows end up in the
    /// terminal scrollback, where padding spaces would be wrapped on a resize.
    let codeBlocksUseEraseToEndOfLine: Bool
    /// See ``TerminalSwiftMarkdownRenderer/preservesSGR``.
    var preservesSGR = false

    /// Visible terminal width used for structured Markdown reflow. When no fixed
    /// width was injected (production), this is re-read on each access so output
    /// adapts to live terminal resizes instead of being frozen at startup. A
    /// fixed zero disables width-based reflow while preserving Markdown styling.
    var renderWidth: Int {
        fixedRenderWidth ?? Self.detectTerminalWidth()
    }
    /// Columns left free at the right of structured Markdown: one for the chat
    /// inset when the width is the terminal's, none when the caller injected
    /// the exact width of its content, as the detail panels do.
    var reservedInsetWidth: Int {
        fixedRenderWidth == nil ? 1 : 0
    }
    var pendingLine = ""
    var activeCodeFence: CodeFence?
    var blockLines: [String] = []
    var blockKind: BlockKind?
    // Streaming ordered-list state. While flushing an ordered list item-by-item,
    // `streamingOrderedStart` holds the list's original start number and
    // `nextOrderedNumber` the number to assign to the next flushed top-level
    // item. This keeps ascending numbers (1./2./3.) even when the source uses
    // the common lazy "1./1./1." convention, which would otherwise render as
    // 1./1./1. because each item is parsed as a standalone document.
    var streamingOrderedStart: Int?
    var nextOrderedNumber = 0
    // Set once the active table block has hit its cap and emitted its
    // truncation marker. While true the table (quoted or not) stays open
    // so further table rows are routed here and discarded instead of being
    // flushed as new prose, keeping buffering bounded. A following non-table
    // line ends the block normally and resets this flag (see `flushBlock`).
    var tableTruncated = false
    /// Scalar length of the un-emitted pending tail. Scalar counts do not change
    /// when a subsequent delta completes a grapheme cluster, unlike
    /// `String.count`; that makes the buffering limit stable across combining,
    /// ZWJ, and regional-indicator boundaries.
    private var pendingLineScalarCount = 0
    /// Whether part of the current logical line was already written. The
    /// emitted text is removed from `pendingLine` immediately, so no
    /// `String.Index` survives an append mutation of that string.
    private var hasEmittedPendingPrefix = false
    /// Cached, incremental block-marker classification for the current line.
    /// It is reset only when that line is completed or force-flushed.
    var pendingLineStartState: PendingLineStartState = .leadingWhitespace
    /// Whether the current line emitted a validated closed inline prefix. Such
    /// a line never returns to the raw prose path: its remaining text is
    /// emitted in validated pieces at whitespace boundaries and always parsed,
    /// so smart punctuation, entities and flanking match the complete line.
    var isInlineCommitted = false
    /// Incremental pre-scan proposing the boundary of the latest closed inline
    /// prefix of the pending tail; see `InlineSpanBoundaryScanner`.
    private var inlineSpanScanner = InlineSpanBoundaryScanner()
    var thinkingTitle = ThinkingTitleStream.start

    public init(
        isEnabled: Bool,
        removesUnbalancedStrongMarkers: Bool = false,
        usesTerminalWidthForStructuredContent: Bool = true,
        presentationPrefixWidth: Int = 0,
        codeBlocksUseEraseToEndOfLine: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.fixedRenderWidth = usesTerminalWidthForStructuredContent ? nil : 0
        self.supportsHyperlinks = Self.detectHyperlinkSupport()
        self.removesUnbalancedStrongMarkers = removesUnbalancedStrongMarkers
        self.presentationPrefixWidth = max(0, presentationPrefixWidth)
        self.palette = .detected
        self.codeBlocksUseEraseToEndOfLine = codeBlocksUseEraseToEndOfLine
    }

    init(
        isEnabled: Bool,
        renderWidth: Int,
        removesUnbalancedStrongMarkers: Bool = false,
        usesTerminalWidthForStructuredContent: Bool = true,
        palette: TerminalMarkdownPalette? = nil
    ) {
        self.isEnabled = isEnabled
        self.fixedRenderWidth = usesTerminalWidthForStructuredContent ? renderWidth : 0
        self.supportsHyperlinks = false
        self.removesUnbalancedStrongMarkers = removesUnbalancedStrongMarkers
        self.presentationPrefixWidth = 0
        self.palette = palette ?? .detected
        self.codeBlocksUseEraseToEndOfLine = false
    }

    public mutating func consume(_ text: String) -> String {
        guard isEnabled else {
            return text
        }

        var rendered = ""

        // Search only the newly received text for line boundaries. Looking for
        // a newline in the whole accumulated pending line on every micro-delta
        // makes a long no-newline prose response quadratic.
        var segmentStart = text.startIndex
        while let newlineIndex = text[segmentStart...].firstIndex(of: "\n") {
            rendered += appendToPendingLine(text[segmentStart..<newlineIndex], endsLine: true)
            rendered += completePendingLine()
            segmentStart = text.index(after: newlineIndex)
        }
        rendered += appendToPendingLine(text[segmentStart...], endsLine: false)

        // Incremental streaming: emit the safe prefix of the pending prose
        // line as soon as it arrives, without waiting for the newline. Only
        // active outside code fences and buffered blocks (lists, blockquotes,
        // tables), which have their own streaming/buffering strategies.
        if !thinkingTitle.isActive {
            rendered += streamPendingLineIfSafe()
            // A tail halted by a marker can still stream once the markers before a
            // later space or tab form closed constructs (`code`, **bold**, links).
            rendered += streamClosedInlinePrefixIfSafe()
        }

        if pendingLineScalarCount > Self.maxBufferedLineLength {
            if !thinkingTitle.isActive, shouldFlushPendingLineForStreaming(pendingLine) {
                rendered += flushBlock()
                // The normal prose tail has not been parsed as a block and can
                // be emitted directly. Preserve the fact that this logical line
                // already has output, so the next delta is never reclassified as
                // a fresh heading/list/quote marker.
                rendered += pendingLine
                clearPendingTailPreservingLineContext()
            } else if pendingLineScalarCount > Self.maxMarkdownBufferedLineLength {
                rendered += flushBlock()
                rendered += hasEmittedPendingPrefix
                    ? completePartiallyEmittedLine(pendingLine, appendsNewline: false, forcesMarkdownParsing: isInlineCommitted)
                    : renderCompleteLine(pendingLine, appendsNewline: false)
                clearPendingTailPreservingLineContext()
            }
        }

        return rendered
    }

    public mutating func finish() -> String {
        guard isEnabled else {
            return ""
        }
        defer {
            activeCodeFence = nil
            resetPendingLineState()
        }
        var rendered = ""
        if !pendingLine.isEmpty {
            rendered += hasEmittedPendingPrefix
                ? completePartiallyEmittedLine(
                    pendingLine,
                    appendsNewline: false,
                    forcesMarkdownParsing: isInlineCommitted
                )
                : handleCompleteLine(pendingLine, appendsNewline: false)
        }
        return rendered + flushBlock()
    }

    /// Appends a no-newline input segment and updates all state whose cost must
    /// be proportional to that segment, never to the complete pending line.
    /// Returns any plain thinking title text that can be emitted immediately.
    private mutating func appendToPendingLine(_ segment: Substring, endsLine: Bool) -> String {
        guard !segment.isEmpty else { return "" }
        pendingLine.append(contentsOf: segment)
        pendingLineScalarCount += segment.unicodeScalars.count
        updatePendingLineStartState(with: segment)

        // Leave complete lines and potential table headers to block parsing.
        guard removesUnbalancedStrongMarkers, activeCodeFence == nil, blockKind == nil,
              thinkingTitle.isActive || (!hasEmittedPendingPrefix && !endsLine
                  && pendingLine.hasPrefix("**") && !segment.contains("|")) else { return "" }
        var progress = thinkingTitle.consume(pendingLine)
        if thinkingTitle == .open, pendingLine.hasSuffix("**"),
           let tail = closedThinkingTitleTail(pendingLine[progress.end...]) {
            progress.output += tail
            progress.end = pendingLine.endIndex
            thinkingTitle = .closed
        }
        guard progress.end > pendingLine.startIndex else { return "" }
        pendingLineScalarCount -= pendingLine.unicodeScalars[..<progress.end].count
        pendingLine.removeSubrange(..<progress.end)
        hasEmittedPendingPrefix = true
        isInlineCommitted = true
        inlineSpanScanner = InlineSpanBoundaryScanner()
        return progress.output
    }

    /// Renders the pending line at a known newline boundary, then clears every
    /// line-local cache. This keeps consecutive newlines and multiple complete
    /// lines in one input delta equivalent to the former buffered path.
    private mutating func completePendingLine() -> String {
        // A CR immediately before the observed LF belongs to the same line
        // ending. Keeping CR buffered (it is a streaming stop character) makes
        // this normalization work even when the pair spans two deltas.
        let completedLine = pendingLine.hasSuffix("\r")
            ? String(pendingLine.dropLast())
            : pendingLine
        let rendered = hasEmittedPendingPrefix
            ? completePartiallyEmittedLine(completedLine, forcesMarkdownParsing: isInlineCommitted)
            : handleCompleteLine(completedLine)
        resetPendingLineState()
        return rendered
    }

    /// Emits only the newly safe prose range. The emitted source is removed
    /// immediately, so a later append sees only the un-emitted tail and cannot
    /// invalidate a stored index into `pendingLine`.
    private mutating func streamPendingLineIfSafe() -> String {
        guard activeCodeFence == nil,
              blockKind == nil,
              !isInlineCommitted,
              !pendingLine.isEmpty else {
            return ""
        }

        let safeEnd = safeStreamingEmitEnd(in: pendingLine)
        guard safeEnd > pendingLine.startIndex else {
            return ""
        }

        let fragment = String(pendingLine[..<safeEnd])
        pendingLine.removeSubrange(pendingLine.startIndex..<safeEnd)
        pendingLineScalarCount = max(
            0,
            pendingLineScalarCount - fragment.unicodeScalars.count
        )
        hasEmittedPendingPrefix = true
        // The inline pre-scan always describes `pendingLine` from its start;
        // only its own emission rebases it, any other removal restarts it.
        inlineSpanScanner = InlineSpanBoundaryScanner()
        return fragment
    }

    /// Emits the prefix of the pending tail up to the end of its latest fully
    /// closed inline construct, when that prefix renders exactly as it would
    /// inside the complete line. The boundary is always a space or tab that has
    /// already arrived, so the flanking of the final delimiter run cannot change.
    /// Work per call is one incremental scan of the new scalars plus at most
    /// two Markdown parses of the proposed prefix; a rejected proposal poisons
    /// the scanner, so the tail is never re-parsed until the line resets.
    private mutating func streamClosedInlinePrefixIfSafe() -> String {
        guard activeCodeFence == nil,
              blockKind == nil,
              !pendingLine.isEmpty,
              case .resolved = pendingLineStartState else {
            return ""
        }
        let atLineStart = !hasEmittedPendingPrefix
        if !isInlineCommitted {
            // Only a tail halted by a marker; plain prose streams raw.
            guard let first = pendingLine.first,
                  Self.streamingStopChars.contains(first),
                  !atLineStart || lineStartAllowsInlineCommit(pendingLine) else {
                return ""
            }
        }
        inlineSpanScanner.scan(pendingLine)
        guard let boundaryOffset = inlineSpanScanner.candidateUTF8End else {
            return ""
        }
        let boundary = pendingLine.utf8.index(pendingLine.utf8.startIndex, offsetBy: boundaryOffset)
        guard boundary.samePosition(in: pendingLine) != nil,
              let rendered = validatedClosedInlinePrefix(
                String(pendingLine[..<boundary]),
                atLineStart: atLineStart,
                isCommittedContinuation: isInlineCommitted
              ) else {
            inlineSpanScanner.poison()
            return ""
        }
        let emittedScalarCount = pendingLine.unicodeScalars[..<boundary].count
        pendingLine.removeSubrange(pendingLine.startIndex..<boundary)
        pendingLineScalarCount = max(0, pendingLineScalarCount - emittedScalarCount)
        inlineSpanScanner.consumePrefix(utf8Count: boundaryOffset)
        hasEmittedPendingPrefix = true
        isInlineCommitted = true
        return rendered
    }

    /// Clears the full set of line-local streaming state. It is deliberately
    /// shared by normal newline handling, safety flushes, and `finish()` so a
    /// formatter can safely be reused after any of those paths.
    private mutating func resetPendingLineState() {
        pendingLine = ""
        pendingLineScalarCount = 0
        hasEmittedPendingPrefix = false
        pendingLineStartState = .leadingWhitespace
        thinkingTitle = .start
        isInlineCommitted = false
        inlineSpanScanner = InlineSpanBoundaryScanner()
    }

    /// Drops an already-rendered tail after a safety flush without pretending
    /// that the following delta begins a new logical line. This is distinct from
    /// `resetPendingLineState()`, which is only valid at a real newline or end
    /// of stream. After it the line continues on the raw prose path, exactly as
    /// a safety flush did before early inline emission existed.
    private mutating func clearPendingTailPreservingLineContext() {
        pendingLine = ""
        pendingLineScalarCount = 0
        hasEmittedPendingPrefix = true
        pendingLineStartState = .resolved
        thinkingTitle = .start
        isInlineCommitted = false
        inlineSpanScanner = InlineSpanBoundaryScanner()
    }
}
