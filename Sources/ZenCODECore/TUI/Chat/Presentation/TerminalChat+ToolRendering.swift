//
//  TerminalChat+ToolRendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// What the compact rows of a call leave out because the live preview of
    /// its file write or edit, drawn right above them, already showed it. A
    /// call without a target ignores it: its block stays complete.
    enum CompactToolPreviewMerge: Sendable, Equatable {
        /// Nothing: the block keeps its header and its target.
        case none
        /// The header: the preview header named the canonical tool, so the
        /// block keeps only its status row, with the target as always, the
        /// only place where the path is shown, whichever order the model wrote
        /// its arguments in.
        case header
    }

    /// The syntax-highlighting language of a file, chosen strictly from its
    /// extension (`swift`, `python`, `typescript`, …); see
    /// ``ToolLanguageHint/hint(forPath:)``. A host app uses it to color a file
    /// as the terminal does.
    public nonisolated static func codeLanguageHint(forPath path: String) -> String? {
        ToolLanguageHint.hint(forPath: path)
    }

    /// Builds the canonical compact and detailed rows for a tool lifecycle.
    /// Callers provide only their available geometry and placement; coordinator
    /// calls and delegated calls therefore cannot drift in status or diff output.
    nonisolated static func toolPresentationRows(
        for toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult?,
        statusDetail: String?,
        contentInsetWidth: Int,
        columnWidth: Int,
        includesSourceChanges: Bool = true,
        previewMerge: CompactToolPreviewMerge = .none
    ) -> ToolPresentationRows {
        let safeContentWidth = max(1, columnWidth - contentInsetWidth - 1)
        let statusIcon = result.map { result in
            ToolRenderingPolicy.toolResultIsFailure(for: toolCall, result: result) ? "⚠️" : "✅"
        } ?? "⏳"

        return ToolPresentationRows(
            compactRows: compactToolLines(
                for: toolCall,
                statusIcon: statusIcon,
                statusDetail: statusDetail,
                contentInsetWidth: contentInsetWidth,
                columnWidth: columnWidth,
                previewMerge: previewMerge
            ).map(DetailedToolRow.text),
            detailRows: includesSourceChanges
                ? safelyWrappedDetailedToolRows(
                    ToolSnippetRenderer.standardToolCallRows(
                        for: toolCall,
                        result: result,
                        contentWidth: safeContentWidth
                    ),
                    contentInsetWidth: contentInsetWidth,
                    columnWidth: columnWidth,
                    codeLanguage: ToolLanguageHint.hint(for: toolCall)
                )
                : [],
            detailContentWidth: safeContentWidth
        )
    }

    public func writeToolCallStarted(_ toolCall: DirectAgentToolCall) async {
        let maximumInPlaceRows = await statusBar.scrollableOutputRowCapacity()
        await renderCoordinator.writeToolCallStarted(
            toolCall,
            maximumInPlaceRows: maximumInPlaceRows
        )
    }

    public func writeToolCallCompleted(
        _ toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult
    ) async {
        let maximumInPlaceRows = await statusBar.scrollableOutputRowCapacity()
        await renderCoordinator.writeToolCallCompleted(
            toolCall,
            result: result,
            maximumInPlaceRows: maximumInPlaceRows
        )
    }

    /// Draws a fragment of a file write or edit the model is still writing.
    /// Only the start of a drawn call reads the scrolling capacity, which it
    /// needs to release an owned sub-agent overview like a tool block does.
    func writeToolCallPreview(_ preview: DirectAgentToolCallPreview) async {
        var maximumInPlaceRows: Int?
        if case let .toolStarted(name) = preview,
           TerminalToolCallPreviewFormatter.drawsTool(named: name) {
            maximumInPlaceRows = await statusBar.scrollableOutputRowCapacity()
        }
        await renderCoordinator.writeToolCallPreview(
            preview,
            maximumInPlaceRows: maximumInPlaceRows
        )
    }

    func writeAccessModeChangeMessage(_ accessMode: AgentLocalExecAccessMode) async {
        await renderCoordinator.writeAccessModeChangeMessage(accessMode)
    }

    nonisolated static func compactToolTerminalText(
        _ lines: [String],
        lineInset: String,
        newline: Bool = false,
        terminator: String = "\n",
        titleRowCount: Int = 1
    ) -> String {
        let text = lines
            .enumerated()
            .map { index, line in
                "\r\u{1B}[2K\(lineInset)\(renderCompactToolLine(line, isTitle: index < titleRowCount))\(TerminalStyle.reset)"
            }
            .joined(separator: "\n")
        return "\(text)\(terminator)\(newline ? "\n" : "")"
    }

    /// Colors a compact tool line within the orange family: the title row keeps
    /// the full orange identity color, while the target/status row drops to a
    /// lighter peach-orange so the block stays readable instead of flat
    /// monochromatic orange.
    nonisolated static func renderCompactToolLine(
        _ line: String,
        isTitle: Bool
    ) -> String {
        let baseColor = isTitle ? toolTitleColor : toolValueColor
        return "\(baseColor)\(renderCompactToolDuration(in: line, restoring: baseColor))"
    }

    /// Builds the compact rows of a call. `previewMerge` drops what the live
    /// preview of a file write or edit already showed: the header with the
    /// canonical tool name. The block then follows the source rows with its
    /// status row only, which keeps the target as always. The merge is
    /// ignored when the call has no target: the block then stays complete.
    nonisolated static func compactToolLines(
        for toolCall: DirectAgentToolCall,
        statusIcon: String,
        statusDetail: String? = nil,
        contentInsetWidth: Int = 0,
        columnWidth: Int? = nil,
        previewMerge: CompactToolPreviewMerge = .none
    ) -> [String] {
        let title = ToolArgumentReader.sanitizedMetadataText(toolCall.name) ?? "tool"
        let header = "\(ToolCallPresentation.toolIcon(for: toolCall.name))  \(title)"
        let target = ToolCallPresentation.displayToolTarget(for: toolCall)
            .flatMap(ToolArgumentReader.sanitizedMetadataText)
        // A call that presents several targets (`local.multiRead`) lists each
        // one on its own row, so no path hides behind another, and keeps the
        // status row last, with the icon and the elapsed time only.
        let listedTargets = listedToolTargets(for: toolCall)
        let omitsHeader = previewMerge == .header && target != nil
        let statusLine = listedTargets.isEmpty
            ? compactToolStatusLine(
                target: target ?? header,
                statusIcon: statusIcon,
                statusDetail: statusDetail,
                collapsesTargetWhitespace: target != nil,
                contentInsetWidth: contentInsetWidth,
                columnWidth: columnWidth
            )
            : compactToolStatusOnlyLine(
                statusIcon: statusIcon,
                statusDetail: statusDetail,
                contentInsetWidth: contentInsetWidth,
                columnWidth: columnWidth
            )
        let targetLines = listedTargets.map {
            compactToolTargetLine(
                $0,
                contentInsetWidth: contentInsetWidth,
                columnWidth: columnWidth
            )
        }
        if omitsHeader {
            return targetLines + [statusLine]
        }
        guard target != nil || !listedTargets.isEmpty else {
            return [statusLine]
        }
        return [header] + targetLines + [statusLine]
    }

    /// The targets a call presents as a list (`local.multiRead`), each
    /// neutralized like every other metadata row. A call that presents no list
    /// keeps the single target row of ``compactToolLines(for:statusIcon:statusDetail:contentInsetWidth:columnWidth:previewMerge:)``.
    private nonisolated static func listedToolTargets(
        for toolCall: DirectAgentToolCall
    ) -> [String] {
        ToolCallPresentation.displayToolTargets(for: toolCall)
            .compactMap(ToolArgumentReader.sanitizedMetadataText)
    }

    /// One listed target per row, fitted to the same safe width as a status
    /// row so a long path never wraps an in-place block.
    nonisolated static func compactToolTargetLine(
        _ target: String,
        contentInsetWidth: Int = 0,
        columnWidth: Int? = nil
    ) -> String {
        fitDisplayWidth(
            compactToolInlineTarget(target),
            width: compactToolSafeLineWidth(
                contentInsetWidth: contentInsetWidth,
                columnWidth: columnWidth
            )
        )
    }

    /// The status row of a block that lists its targets on their own rows: the
    /// icon and the elapsed time only, fitted to the same safe width.
    nonisolated static func compactToolStatusOnlyLine(
        statusIcon: String,
        statusDetail: String? = nil,
        contentInsetWidth: Int = 0,
        columnWidth: Int? = nil
    ) -> String {
        compactToolStatusText(
            icon: statusIcon,
            detail: statusDetail,
            maximumWidth: compactToolSafeLineWidth(
                contentInsetWidth: contentInsetWidth,
                columnWidth: columnWidth
            )
        )
    }

    /// The content budget of a compact row. One trailing column is reserved:
    /// a line exactly terminal-width wraps ambiguously, so the in-place rewrite
    /// on completion would move up one row too few and leave the previous title
    /// line behind.
    private nonisolated static func compactToolSafeLineWidth(
        contentInsetWidth: Int,
        columnWidth: Int?
    ) -> Int {
        let resolvedColumns = columnWidth ?? TerminalTextMetrics.terminalColumnCount()
        let columns = max(0, resolvedColumns - contentInsetWidth)
        return max(0, columns - 1)
    }

    nonisolated static func compactToolStatusLine(
        target: String,
        statusIcon: String,
        statusDetail: String? = nil,
        collapsesTargetWhitespace: Bool = true,
        contentInsetWidth: Int = 0,
        columnWidth: Int? = nil
    ) -> String {
        let safeLineWidth = compactToolSafeLineWidth(
            contentInsetWidth: contentInsetWidth,
            columnWidth: columnWidth
        )
        let statusText = compactToolStatusText(
            icon: statusIcon,
            detail: statusDetail,
            maximumWidth: safeLineWidth
        )
        let suffixWidth = TerminalTextMetrics.displayWidth(statusText)
        let textWidthLimit = safeLineWidth - suffixWidth - 1
        guard textWidthLimit > 0 else {
            return suffixWidth <= safeLineWidth ? statusText : ""
        }
        let fittedTarget = fitDisplayWidth(
            collapsesTargetWhitespace ? compactToolInlineTarget(target) : target,
            width: textWidthLimit
        )
        guard !fittedTarget.isEmpty else {
            return suffixWidth <= safeLineWidth ? statusText : ""
        }
        return "\(fittedTarget) \(statusText)"
    }

    /// A narrow terminal must never wrap an in-place compact row. Keep the
    /// status icon in that case and omit all-or-nothing metadata rather than
    /// slicing a duration or an `exit N` token into an ambiguous fragment.
    private nonisolated static func compactToolStatusText(
        icon: String,
        detail: String?,
        maximumWidth: Int
    ) -> String {
        guard let detail, !detail.isEmpty else {
            return icon
        }
        // ⚠️ carries a variation selector that most terminals render as a
        // double-width emoji, visually consuming one trailing space. Add an
        // extra separator so the icon stays visually separated from the detail.
        let separator = icon == "⚠️" ? "  " : " "
        let expanded = "\(icon)\(separator)\(detail)"
        return TerminalTextMetrics.displayWidth(expanded) <= maximumWidth ? expanded : icon
    }

    /// Compact status rows have no font-size control, so elapsed time uses the
    /// same gray as thinking to reduce its visual weight without adding cells or
    /// changing the in-place redraw width budget.
    private nonisolated static func renderCompactToolDuration(
        in line: String,
        restoring baseColor: String
    ) -> String {
        guard let range = compactToolDurationRange(in: line) else {
            return line
        }
        return "\(line[..<range.lowerBound])\(toolDurationColor)\(line[range])\(baseColor)\(line[range.upperBound...])"
    }

    private nonisolated static func compactToolDurationRange(
        in line: String
    ) -> Range<String.Index>? {
        guard let markerRange = ["✅ ", "⚠️ "]
            .compactMap({ line.range(of: $0, options: .backwards) })
            .max(by: { $0.lowerBound < $1.lowerBound }) else {
            return nil
        }
        let start = markerRange.upperBound
        // Skip any extra padding whitespace between the status icon and the
        // duration token (the ⚠️ emoji renders as double-width and carries an
        // extra separator space to compensate).
        let tokenStart = line[start...].drop(while: \.isWhitespace).startIndex
        let end = line[tokenStart...].firstIndex(where: \.isWhitespace) ?? line.endIndex
        let token = line[tokenStart..<end]
        guard isCanonicalToolDurationToken(token) else {
            return nil
        }
        let suffix = line[end...]
        if !suffix.isEmpty {
            let exitPrefix = " exit "
            guard suffix.hasPrefix(exitPrefix),
                  ToolRenderingPolicy.isCanonicalExitCode(suffix.dropFirst(exitPrefix.count)) else {
                return nil
            }
        }
        return tokenStart..<end
    }

    private nonisolated static func isCanonicalToolDurationToken(
        _ token: Substring
    ) -> Bool {
        let numeric: Substring
        if token.hasSuffix("ms") {
            numeric = token.dropLast(2)
        } else if token.hasSuffix("s") {
            numeric = token.dropLast()
        } else {
            return false
        }

        let components = (numeric.first == "<" ? numeric.dropFirst() : numeric).split(
            separator: ".",
            omittingEmptySubsequences: false
        )
        return (components.count == 1 || components.count == 2)
            && components.allSatisfy { component in
                !component.isEmpty && component.allSatisfy(\.isWholeNumber)
            }
    }

    nonisolated static func compactToolInlineTarget(_ target: String) -> String {
        target
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    nonisolated static func fitDisplayWidth(_ text: String, width: Int) -> String {
        guard TerminalTextMetrics.displayWidth(text) > width else {
            return text
        }
        guard width > 0 else {
            return ""
        }
        guard width > 3 else {
            // There is no room for the three-column ellipsis. Keep the prior
            // no-ellipsis fallback, but make it genuinely width-aware: a wide
            // grapheme cannot be copied into a one-cell budget.
            var output = ""
            var outputWidth = 0
            for character in text {
                let characterWidth = TerminalANSIText.visibleWidth(of: character)
                guard outputWidth + characterWidth <= width else {
                    break
                }
                output.append(character)
                outputWidth += characterWidth
            }
            return output
        }
        // Inputs carry no ANSI, so the shared grapheme-safe core is exact here.
        return TerminalANSIText.truncate(
            text,
            to: width,
            ellipsis: "...",
            ellipsisWidth: 3
        )
    }
}
