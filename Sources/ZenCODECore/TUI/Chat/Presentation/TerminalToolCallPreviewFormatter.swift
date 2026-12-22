//
//  TerminalToolCallPreviewFormatter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/11/26.
//

import Foundation
import ZenCODERuntime

/// Draws a file write or edit while the model is still writing its tool call,
/// as ds4-agent does: a header row naming the canonical tool, then the source
/// text printed as it arrives and repainted in color one row at a time. The
/// header never carries the target path, whichever order the model writes its
/// arguments in: the path is only read, to choose the language and to identify
/// the call (``DrawnCall``), and the compact tool block that follows the
/// preview shows it on its status row. The old and new text of every edit of a
/// `local.multiEdit` call arrive inside the JSON of its `edits` argument: they
/// are decoded as they stream (see ``EditListDecoder``) and drawn one after the
/// other, as the separate arguments of `local.edit` are, without the JSON
/// around them. The text of the `patch` (or `diff`) argument of
/// `local.applyPatch` is drawn as it is, its rows repainted with the diff
/// colors (see ``ParameterRole/patch``); the call has no path argument, and is
/// identified by the target its patch names.
///
/// A pure state machine: it takes the ``DirectAgentToolCallPreview`` fragments
/// in stream order and returns the exact text to write, without any I/O.
/// ``TerminalChatRenderCoordinator`` owns the value and performs the writes.
///
/// Every scalar of source text is written as soon as it arrives, without
/// color, and kept in the buffer of the current row. At the end of a row the
/// row is repainted with the syntax colors only when the repaint covers exactly
/// the cells already written: a carriage return, the same inset and diff
/// marker, and the same printable-ASCII text, on a row narrower than the
/// terminal. A row of an addition or a removal also carries the tint of the
/// whole row that the file artifacts show, from its marker to the right edge;
/// the `ESC[K` that fills that blank tail is the only thing the repaint erases.
/// An empty row of an addition or a removal carries the same tint, from its
/// marker alone: nothing of it is on screen before, so its colored copy is
/// written once, without a carriage return, and the writer places the chat
/// margin before its marker as on every other row. The rows of a source text
/// are highlighted in order with what the rows before them left open, so a
/// block comment or a multi-line string that spans rows is colored as in a
/// code block (``syntaxState``).
/// There is no row limit, no elision, and no line number.
///
/// Other output interrupts a call without ending it (``interrupt(columns:)``):
/// its rows are closed, but the call is remembered, and its next drawn source
/// text reopens the header with the tool name alone and goes on from a new
/// row, as a streamed thought reopens its title. A path that streams while the
/// call is suspended writes nothing, so it reopens nothing.
struct TerminalToolCallPreviewFormatter: Sendable {
    /// What one argument of a drawn tool shows.
    enum ParameterRole: Sendable, Equatable {
        /// The target path: it selects the language of the source text and
        /// identifies the call, but it is never drawn.
        case path
        /// Source text; each of its rows starts with `marker` when there is one.
        case code(marker: CodeMarker?)
        /// A JSON array of edits: the `old` and `new` strings of its objects are
        /// source text with the markers of an edit, in order and without a
        /// separator; the rest of the JSON is not drawn.
        case editList
        /// The text of a patch, drawn as it is, with the rules of source text
        /// without a marker: the `+`, `-`, and space that start its rows are
        /// already part of the text. Every line that ends is classified once
        /// and in order by one ``TerminalCodeBlockRenderer/DiffState`` kept
        /// across the lines of the argument, as a diff fence of the Markdown
        /// stream does, the rows that are not repainted (not ASCII, too wide,
        /// empty) included, and its row is repainted with the diff colors and
        /// the row tint of its kind. The source of an addition, removal, or
        /// context line is highlighted in the language of the file of the
        /// current section: the path of the last completed
        /// `*** Add File: `, `*** Update File: `, or `*** Delete File: ` line,
        /// or of a `+++ ` line classified as a file header; before any of them
        /// only the diff colors apply.
        ///
        /// An interruption ends the row of a line on screen, not the line: the
        /// line is still classified once, whole, when it ends, but none of its
        /// rows is repainted, the row the interruption ended included, since
        /// none of them holds the whole line.
        case patch
    }

    /// The diff marker that starts every row of an edit's old or new text. It
    /// is terminal presentation, not source: it is never highlighted.
    enum CodeMarker: Sendable, Equatable {
        case removal
        case addition

        var text: String {
            switch self {
            case .removal: "- "
            case .addition: "+ "
            }
        }
    }

    /// A tool whose calls are drawn, with the role of each argument it shows.
    /// Every other argument is not drawn.
    struct DrawnTool: Sendable, Equatable {
        /// The canonical tool name the header shows, so the header of a drawn
        /// call is the header of the tool block that follows it.
        let name: String
        let parameters: [String: ParameterRole]
    }

    /// What a drawn call showed when it ended: the canonical tool name, the
    /// path it received (for `local.applyPatch`, the target its patch names,
    /// as ``ToolCallPresentation/patchDisplayTarget(from:)`` writes it: the
    /// first file, then `(+N more)`), and whether its rows were still open on
    /// screen (no other output followed its header). The tool block that
    /// follows the call uses it to avoid repeating the header.
    struct DrawnCall: Sendable, Equatable {
        let toolName: String
        let path: String
        let endedOnScreen: Bool
    }

    static let tabWidth = 4

    private static let contentParameters: [String: ParameterRole] = [
        "path": .path,
        "file_path": .path,
        "content": .code(marker: nil)
    ]

    private static let editParameters: [String: ParameterRole] = [
        "path": .path,
        "file_path": .path,
        "old": .code(marker: .removal),
        "new": .code(marker: .addition)
    ]

    private static let multiEditParameters: [String: ParameterRole] = [
        "path": .path,
        "file_path": .path,
        "edits": .editList
    ]

    /// `diff` is the alias `local.applyPatch` accepts for `patch`.
    private static let patchParameters: [String: ParameterRole] = [
        "patch": .patch,
        "diff": .patch
    ]

    /// The section headers of a Begin Patch payload, as `local.applyPatch`
    /// reads them.
    static let patchSectionPrefixes = ["*** Add File: ", "*** Update File: ", "*** Delete File: "]

    /// The drawn tool named `name`, compared on letters and digits only and
    /// without case, so `local_write` is `local.write`; `nil` for any
    /// tool that is not drawn.
    static func drawnTool(named name: String) -> DrawnTool? {
        switch normalizedToolName(name) {
        case "localwrite":
            DrawnTool(name: "local.write", parameters: contentParameters)
        case "localappend":
            DrawnTool(name: "local.append", parameters: contentParameters)
        case "localedit":
            DrawnTool(name: "local.edit", parameters: editParameters)
        case "localreplace":
            DrawnTool(name: "local.replace", parameters: editParameters)
        case "localmultiedit":
            DrawnTool(name: "local.multiEdit", parameters: multiEditParameters)
        case "localapplypatch":
            DrawnTool(name: "local.applyPatch", parameters: patchParameters)
        default:
            nil
        }
    }

    static func drawsTool(named name: String) -> Bool {
        drawnTool(named: name) != nil
    }

    static func normalizedToolName(_ name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Colors and repaints are written only to an interactive terminal; any
    /// other channel receives plain text without carriage returns.
    let isInteractive: Bool
    /// The chat margin that the writer places before the first visible cell of
    /// a row; a repaint rewrites it after its carriage return.
    let lineInset: String
    let palette: TerminalMarkdownPalette

    var tool: DrawnTool?
    var headerIsOpen = false
    /// The open argument when it is drawn; `nil` between arguments and inside
    /// an argument that is not drawn.
    var parameter: ParameterRole?
    /// The reading of the open argument when it is an edit list: it keeps its
    /// place in the JSON across fragments, and across an interruption.
    var editList = EditListDecoder()
    var path = ""
    var language: String?
    /// The classification of the lines of the open patch argument, kept
    /// across its lines, and across an interruption.
    var diffState = TerminalCodeBlockRenderer.DiffState()
    /// The raw text of the current line of the open patch argument, from its
    /// start: an interruption ends its row on screen, not the line.
    var patchLine = ""
    /// An interruption split the current patch line across rows: none of
    /// them is repainted.
    var patchLineIsSplit = false
    /// The name of the open patch argument (`patch` or `diff`).
    var patchArgument = ""
    /// The raw text each patch argument of the call received, by name: the
    /// patch the call applies names its target (``DrawnCall/path``).
    var patchTexts: [String: String] = [:]
    /// What the source rows already repainted left open (a block comment, a
    /// multi-line string), kept across rows and across an interruption like the
    /// state of a code block, so a row inside a construct that spans rows is
    /// colored as it is in the block the text ends up in. Each source (an
    /// argument, a string of an edit list) starts from nothing, and a patch,
    /// whose lines the code block highlights one at a time, never uses it.
    var syntaxState = TerminalCodeBlockRenderer.SyntaxState()
    /// The terminal-safe text written on the current source row, without the
    /// inset and the marker.
    var row = ""
    var rowWidth = 0
    var rowIsPrintableASCII = true
    /// A carriage return ended the row: a line feed right after it completes
    /// the same CRLF break instead of starting another row.
    var swallowsLineFeed = false
    /// An interruption ended a non-empty source row on screen: a line break
    /// right after the call reopens completes that row instead of drawing an
    /// empty one that is not in the source.
    var rowWasEndedByInterruption = false

    init(
        isInteractive: Bool,
        lineInset: String,
        palette: TerminalMarkdownPalette = .detected
    ) {
        self.isInteractive = isInteractive
        self.lineInset = lineInset
        self.palette = palette
    }

    /// A drawn call is open: its rows are on screen and its end is pending.
    var isOpen: Bool {
        tool != nil && !isSuspended
    }

    /// A drawn call was interrupted by other output and is remembered: none of
    /// its rows is open on screen until its next drawn text
    /// (``resumes(with:)``), and its end or a new call forgets it.
    var isSuspended = false

    /// Whether `preview` reopens the suspended call: text of an argument it
    /// draws that writes something. The caller prepares the transcript
    /// first, as for a start.
    func resumes(with preview: DirectAgentToolCallPreview) -> Bool {
        guard isSuspended, parameter != nil, case let .parameterText(text) = preview else {
            return false
        }
        return draws(text)
    }

    /// Consumes one fragment and returns the text to write. Fragments that
    /// arrive without the start of a drawn tool return nothing; while the call
    /// is suspended only its drawn text returns something, the reopened header
    /// first. `columns` is read only when a row may be repainted, so the
    /// caller can supply the width measured at that moment.
    mutating func consume(
        _ preview: DirectAgentToolCallPreview,
        columns: () -> Int
    ) -> String {
        switch preview {
        case let .toolStarted(name):
            let ended = finish(columns: columns)
            return ended.text + (begin(toolNamed: name) ?? "")
        case let .parameterStarted(name):
            return beginParameter(named: name, columns: columns)
        case let .parameterText(text):
            return appendParameterText(text, columns: columns)
        case .parameterEnded:
            return endParameter(columns: columns)
        case .ended:
            return finish(columns: columns).text
        }
    }

    /// Opens the header row of a call to `name` and returns it, or returns
    /// `nil` and draws nothing when `name` is not a drawn tool. The caller
    /// finishes an open call first (see ``finish(columns:)``), so it can
    /// prepare the transcript between the two.
    mutating func begin(toolNamed name: String) -> String? {
        resetCall()
        guard let drawnTool = Self.drawnTool(named: name) else {
            return nil
        }
        tool = drawnTool
        headerIsOpen = true
        return headerTitle()
    }

    /// Ends the call, whatever its state. An open call's current source row
    /// is repainted when it can be and closed, the header row (the tool name
    /// alone) is closed, and the cursor is left at the start of a row; a
    /// suspended call has nothing open and is forgotten without output.
    /// Returns the text to write and what the call drew (its path included,
    /// which the preview itself never draws), or `nil` when no drawn call was
    /// open or suspended; other output followed the header of a suspended
    /// call, so that header is not recorded as on screen.
    mutating func finish(columns: () -> Int) -> (text: String, drawn: DrawnCall?) {
        guard let tool else {
            return ("", nil)
        }
        let output = isSuspended ? "" : endParameter(columns: columns) + closeHeader()
        let drawn = DrawnCall(
            toolName: tool.name,
            path: patchTexts.isEmpty ? path : patchTarget(),
            endedOnScreen: !isSuspended
        )
        resetCall()
        return (output, drawn)
    }

    /// Closes the open call's rows before other output, with the same text as
    /// ``finish(columns:)`` (except that a patch row is not repainted, see
    /// ``ParameterRole/patch``), but suspends the call instead of ending it:
    /// its tool, the path received so far (which still selects the language
    /// and identifies the call), the patch text and the line it is on, and the
    /// open argument with its role are kept for its next drawn text.
    mutating func interrupt(columns: () -> Int) -> String {
        guard isOpen else {
            return ""
        }
        // A carriage return that ended the last row still pairs with the
        // line feed that may follow it.
        let pairsLineFeed = swallowsLineFeed
        let endsSourceRow = !row.isEmpty
        // The row of a patch line ends on screen, but not the line.
        let output = (parameter == .patch ? suspendPatchRow() : closeRow(columns: columns))
            + closeHeader()
        swallowsLineFeed = pairsLineFeed
        rowWasEndedByInterruption = endsSourceRow
        isSuspended = true
        return output
    }

    // MARK: - Arguments

    private mutating func beginParameter(
        named name: String,
        columns: () -> Int
    ) -> String {
        guard let tool else {
            return ""
        }
        // An argument left open ends where the next one starts.
        var output = endParameter(columns: columns)
        parameter = tool.parameters[name]
        switch parameter {
        case .path:
            path = ""
        case .code, .editList:
            output += closeHeader()
            // Content that arrives before any path is highlighted with the
            // generic profile, like an unknown extension.
            language = path.isEmpty ? nil : ToolLanguageHint.hint(forPath: path)
            resetRow()
            // An edit list is read from the first scalar of its JSON.
            editList = EditListDecoder()
        case .patch:
            output += closeHeader()
            resetRow()
            // A patch names its files itself: until its first file header
            // only the diff colors apply.
            language = nil
            diffState = TerminalCodeBlockRenderer.DiffState()
            patchLine = ""
            patchLineIsSplit = false
            patchArgument = name
            patchTexts[name] = ""
        case nil:
            break
        }
        return output
    }

    private mutating func appendParameterText(
        _ text: String,
        columns: () -> Int
    ) -> String {
        guard tool != nil, let parameter, !text.isEmpty else {
            return ""
        }
        var output = isSuspended && draws(text) ? reopen() : ""
        switch parameter {
        case .path:
            output += appendPath(text)
        case let .code(marker):
            for scalar in text.unicodeScalars {
                output += appendCode(scalar, marker: marker, columns: columns)
            }
        case .editList:
            for scalar in text.unicodeScalars {
                output += appendEdit(scalar, columns: columns)
            }
        case .patch:
            patchTexts[patchArgument, default: ""] += text
            for scalar in text.unicodeScalars {
                output += appendPatch(scalar, columns: columns)
            }
        }
        // A call that stays suspended took only line breaks that complete
        // the row its interruption ended: they write nothing.
        return isSuspended ? "" : output
    }

    /// Whether `text` of the open argument writes anything. A path is never
    /// drawn, so its text writes nothing; in source text only the line breaks
    /// that complete a row already ended on screen write nothing. The text of
    /// an edit list is decoded first, on a copy of the reading, and only the
    /// source text it decodes to counts: the JSON around it, and the end of a
    /// string, write nothing.
    private func draws(_ text: String) -> Bool {
        switch parameter {
        case .code, .patch:
            break
        case .editList:
            return drawsEdit(text)
        case .path, nil:
            return false
        }
        var scalars = text.unicodeScalars[...]
        if rowWasEndedByInterruption, let first = scalars.first, first == "\n" || first == "\r" {
            scalars = scalars.dropFirst()
            if first == "\r", scalars.first == "\n" {
                scalars = scalars.dropFirst()
            }
        } else if swallowsLineFeed, scalars.first == "\n" {
            scalars = scalars.dropFirst()
        }
        return !scalars.isEmpty
    }

    /// ``draws(_:)`` for an edit list: the decoded scalars go through the
    /// same line-break rules as ``appendEdit(_:columns:)``, on copies of the
    /// state they change.
    private func drawsEdit(_ text: String) -> Bool {
        var decoder = editList
        var rowWasEnded = rowWasEndedByInterruption
        var pairsLineFeed = swallowsLineFeed
        for scalar in text.unicodeScalars {
            for event in decoder.consume(scalar) {
                switch event {
                case let .scalar(decoded, _):
                    if !Self.absorbsLineBreak(
                        decoded,
                        rowWasEnded: &rowWasEnded,
                        pairsLineFeed: &pairsLineFeed
                    ) {
                        return true
                    }
                case .stringEnded:
                    // The end of a string closes its row and its line-break state.
                    rowWasEnded = false
                    pairsLineFeed = false
                }
            }
        }
        return false
    }

    private mutating func endParameter(columns: () -> Int) -> String {
        let output = closeRow(columns: columns)
        parameter = nil
        swallowsLineFeed = false
        syntaxState = TerminalCodeBlockRenderer.SyntaxState()
        return output
    }

    /// Repaints and ends the current source row, if there is one, with the
    /// marker of the argument open now: the one of its text, or the one of the
    /// string of an edit list that is open. The line of a patch ends with it.
    mutating func closeRow(columns: () -> Int) -> String {
        switch parameter {
        case let .code(marker):
            return closeRow(marker: marker, columns: columns)
        case .editList:
            return closeRow(marker: editList.openMarker, columns: columns)
        case .patch:
            return closePatchRow(columns: columns)
        case .path, nil:
            resetRow()
            return ""
        }
    }

    mutating func closeRow(marker: CodeMarker?, columns: () -> Int) -> String {
        guard !row.isEmpty else {
            resetRow()
            return ""
        }
        let output = repaintSourceRow(
            marker: marker,
            background: rowBackground(marker),
            columns: columns
        ) + "\n"
        resetRow()
        return output
    }
}
