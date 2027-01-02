import Foundation

/// The assistant text of one turn as the terminal presents it, block by
/// block: a block is the text between two tool boundaries, or between the
/// last one and the end of the turn. Runtime content events do not identify
/// final answers: a tool boundary proves a block is commentary, turn
/// completion proves the last one is the answer. This state is
/// presentation-only, never persisted.
///
/// How a block reaches the screen depends on its ``Presentation``:
/// - ``Presentation/streamed`` (a turn the terminal runs or adopted): every
///   delta is handed back to be written at once, refined as the trim of a
///   whole block would refine it. The block's leading whitespace is dropped,
///   and its trailing whitespace is withheld until more text follows, so it
///   is dropped where the block ends: the screen shows each block as
///   `trimmingCharacters(in: .whitespacesAndNewlines)` of its text.
/// - ``Presentation/held`` (a live voice turn): the block is held until a
///   tool boundary or the end of the turn writes it whole.
///
/// Either way the whole text of the block is kept as it streamed: the last
/// block is the turn's answer.
actor TerminalAssistantResponseBuffer {
    enum Presentation: Sendable {
        /// Each delta is written as it streams.
        case streamed
        /// The block is written when it closes.
        case held
    }

    /// A block a tool boundary closed.
    struct ClosedBlock: Sendable {
        /// The whole text of the block, as it streamed.
        let text: String
        /// What the screen still lacks of the block: all of it when it was
        /// held, nothing when it streamed.
        let unwrittenText: String
    }

    /// The answer of a turn, at its end.
    struct FinalAnswer: Sendable {
        /// The text of the last block, or the fallback when no content
        /// streamed in the whole turn.
        let text: String
        /// Whether the screen already shows the answer: the last block
        /// streamed text other than whitespace, or the catch-up of a moved
        /// turn rendered it.
        let isPresented: Bool
    }

    private static let whitespace = CharacterSet.whitespacesAndNewlines

    nonisolated let presentation: Presentation
    /// The whole text of the block in progress.
    private var pending = ""
    private var receivedContent = false
    /// The streamed block wrote text other than whitespace: its leading
    /// whitespace is behind it.
    private var blockWroteText = false
    /// The trailing whitespace of the streamed block, written only if more
    /// text follows in the block.
    private var withheldWhitespace = ""
    /// Whether the block in progress is already on screen: the catch-up of a
    /// turn that moved onto the terminal rendered what it had streamed.
    private var blockShownByCatchUp = false

    init(presentation: Presentation) {
        self.presentation = presentation
    }

    /// Records `delta` in the block and returns what to write of it now:
    /// nothing while the block is held.
    func append(_ delta: String) -> String {
        guard !delta.isEmpty else { return "" }
        receivedContent = true
        pending += delta
        guard presentation == .streamed else { return "" }
        let scalars = (withheldWhitespace + delta).unicodeScalars
        var start = scalars.startIndex
        if !blockWroteText {
            while start < scalars.endIndex, Self.whitespace.contains(scalars[start]) {
                start = scalars.index(after: start)
            }
        }
        var end = scalars.endIndex
        while end > start {
            let last = scalars.index(before: end)
            guard Self.whitespace.contains(scalars[last]) else { break }
            end = last
        }
        withheldWhitespace = String(scalars[end...])
        let text = String(scalars[start..<end])
        if !text.isEmpty {
            blockWroteText = true
        }
        return text
    }

    /// Closes the block at a tool boundary; the next delta begins a new one.
    func closeBlock() -> ClosedBlock {
        let text = pending
        resetBlock()
        return ClosedBlock(
            text: text,
            unwrittenText: presentation == .held ? text : ""
        )
    }

    /// The turn moved onto the terminal after running on another channel,
    /// and the catch-up rendered what it streamed there, the block in
    /// progress included: that block is dropped, what streams from now on
    /// begins a new one, and the turn counts as one that streamed content, so
    /// its end shows only what streams from now on instead of the whole
    /// response again. Until a tool boundary, an answer with nothing more to
    /// stream counts as presented.
    func discardPresentedContent() {
        resetBlock()
        receivedContent = true
        blockShownByCatchUp = true
    }

    /// The answer at the end of the turn: the last block, or `fallback` when
    /// no content streamed. Closes the last block.
    func finalAnswer(fallback: String) -> FinalAnswer {
        guard receivedContent else {
            return FinalAnswer(text: fallback, isPresented: false)
        }
        let isPresented = presentation == .streamed && (blockWroteText || blockShownByCatchUp)
        return FinalAnswer(text: closeBlock().text, isPresented: isPresented)
    }

    private func resetBlock() {
        pending = ""
        blockWroteText = false
        blockShownByCatchUp = false
        withheldWhitespace = ""
    }
}
