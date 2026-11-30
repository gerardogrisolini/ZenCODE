//
//  TerminalStatusBar+Rendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
#if canImport(os)
import os
#endif
import ZenCODERuntime

extension TerminalStatusBar {
    func configureTerminalLocked(state: inout State) -> Bool {
        let fileDescriptor = output?.fileDescriptor ?? 1
        guard let geometry = Self.currentTerminalGeometry(fileDescriptor: fileDescriptor),
              geometry.rows >= minimumRowsLocked(state: &state),
              geometry.columns >= 40 else {
            return false
        }

        state.row = geometry.rows
        state.columns = geometry.columns
        return true
    }

    func refreshTerminalGeometryLocked(
        state: inout State,
        geometry: (rows: Int, columns: Int)?
    ) -> Bool {
        guard let geometry else {
            invalidateTerminalGeometryLocked(state: &state)
            return false
        }
        guard geometry.rows >= minimumRowsLocked(state: &state),
              geometry.columns >= 40 else {
            invalidateTerminalGeometryLocked(state: &state)
            return false
        }
        state.row = geometry.rows
        state.columns = geometry.columns
        // A resize event invalidates the viewport even if coalesced signals end
        // at the original dimensions. Never infer the old chrome's location.
        state.needsViewportRebuild = true
        state.lastStatusRender = nil
        return true
    }

    func invalidateTerminalGeometryLocked(state: inout State) {
        state.row = 0
        state.columns = 0
        state.lastStatusRender = nil
        primaryScreen.enterAppendOnly(reason: "cursor layout unavailable at terminal geometry")
    }

    /// Repaints only the Chat-owned layout. A margin write homes the cursor,
    /// even when DECSTBM repeats the current margins, so ordinary unread and
    /// selection refreshes must not write it at all.
    func repaintSharedChatLayoutLocked(state: inout State) {
        guard state.row > 0, state.columns > 0, !state.isResizePending else { return }
        renderLocked(state: &state)
    }

    func renderLocked(state: inout State) {
        if let panel = state.inputPanelState {
            primaryScreen.rememberInput(text: panel.text, cursorIndex: panel.cursorIndex)
        }
        guard !primaryScreen.isAppendOnly else { return }
        guard state.row > 0, state.columns > 0, !state.isResizePending else {
            return
        }
        guard !state.isFooterHidden else {
            commitHiddenFooterLocked(state: &state)
            return
        }

        let statusSequence = statusRenderSequenceLocked(state: &state)
        // The full render paints both input panel and status, so update the
        // status cache to the sequence just written. Subsequent status-only
        // renders with identical content will be suppressed.
        state.lastStatusRender = statusSequence
        let sequence = "\u{1B}[?25l" + sharedChatReaderRenderSequenceLocked(state: &state) + inputPanelRenderSequenceLocked(state: &state) + statusSequence
        primaryScreen.commitFooter(
            geometry: .init(rows: state.row, columns: state.columns),
            reservedRows: reservedBottomRowsLocked(state: &state),
            sequence: sequence,
            rebuild: state.needsViewportRebuild
        )
        state.needsViewportRebuild = false
    }

    /// The render of a hidden bottom layout (``TerminalStatusBar/setFooterHidden(_:)``):
    /// no row is reserved and nothing of the dock, the input panel or the
    /// status is drawn. The empty footer is committed once, when the layout
    /// is hidden, and again only for a new geometry, which the panel drawn
    /// over the screen (a modal surface of the same compositor) needs; every
    /// other render, a spinner tick or a new draft, writes nothing.
    private func commitHiddenFooterLocked(state: inout State) {
        guard !state.isHiddenFooterCommitted || state.needsViewportRebuild else { return }
        primaryScreen.commitFooter(
            geometry: .init(rows: state.row, columns: state.columns),
            reservedRows: 0,
            sequence: "",
            rebuild: state.needsViewportRebuild
        )
        state.needsViewportRebuild = false
        state.isHiddenFooterCommitted = true
    }

    /// Status-only invalidation used by spinner and metrics updates. The input
    /// panel layout is unchanged, so rebuilding and repainting it would only add
    /// allocations and terminal traffic. A hidden bottom layout draws no
    /// status, so the sequence is not even built and the cache stays as the
    /// transition left it (empty): showing the layout again draws it whole.
    func renderStatusLocked(state: inout State) {
        guard state.row > 0, state.columns > 0, !state.isResizePending, !state.isFooterHidden else {
            return
        }
        let sequence = statusRenderSequenceLocked(state: &state)
        guard state.lastStatusRender != sequence else {
            return
        }
        renderLocked(state: &state)
    }

    func sharedChatReaderViewportRowsLocked(state: inout State) -> Int {
        max(0, sharedChatReaderReservedRowsLocked(state: &state) - 2)
    }

    /// Rows the docked reader may occupy inside the bottom-panel budget.
    ///
    /// The priority order at small heights is fixed: the minimum scrollable
    /// transcript first, then one editor row, then the dock, and suggestions
    /// last — `inputPanelSuggestionRowCountLocked` already yields its rows to an
    /// attached observation. A dock gets header/body/footer together; when that
    /// does not fit it degrades to its header only, never stealing scroll rows.
    ///
    /// At the smallest geometry `minimumRowsLocked` accepts (8 rows with a
    /// panel) chrome (3) + status (2) + one editor row + two scrollable rows
    /// already consume the screen, so no reserved row is left. The compact
    /// indicator is not dropped there: it degrades into the existing mode row
    /// (see `inputPanelRenderSequenceLocked`), which keeps the unread counter
    /// visible without shrinking the transcript region below its minimum or
    /// emitting a degenerate one-line scrolling region.
    ///
    /// A compact dock is only an unread notification: it reserves its row while
    /// unread traffic exists and disappears entirely — reclaiming the row —
    /// once every retained message has been read. The status bar reinstalls it
    /// on the next unread arrival through the same `setSharedChatReader` path.
    func sharedChatReaderReservedRowsLocked(state: inout State) -> Int {
        guard let dock = state.sharedChatReaderDock,
              state.inputPanelState != nil,
              dock.isExpanded || dock.unreadCount > 0 else { return 0 }

        let available = state.row
            - Self.minimumScrollableRows
            - Self.inputPanelChromeRows
            - Self.attachedStatusRows
            - inputPanelSuggestionRowCountLocked(state: &state)
            - 1
        guard available > 0 else { return 0 }
        guard dock.isExpanded else { return 1 }
        let fullDockRows = min(
            8,
            max(1, dock.rows(width: statusBoxContentWidthLocked(state: &state)).count) + 2,
            available
        )
        return fullDockRows >= 3 ? fullDockRows : 1
    }

    /// Compact unread indicator folded into the input panel's mode row.
    ///
    /// Returned only when an attached observation cannot be given a reserved
    /// row of its own, so the counter degrades instead of disappearing.
    func sharedChatReaderModeRowBadgeLocked(state: inout State) -> String? {
        guard let dock = state.sharedChatReaderDock,
              sharedChatReaderReservedRowsLocked(state: &state) == 0,
              // The badge is the same unread notification as the reserved
              // compact header: a fully read compact reader must not degrade
              // into a permanent "0 new" fragment of the mode row.
              dock.isExpanded || dock.unreadCount > 0 else {
            return nil
        }
        if dock.isExpanded, dock.entries.isEmpty {
            return "Chat: 0 messages · Ctrl+Y close"
        }
        return "Chat: \(dock.unreadCount) unread · Ctrl+Y \(dock.isExpanded ? "close" : "read")"
    }

    func sharedChatReaderRenderSequenceLocked(state: inout State) -> String {
        guard var dock = state.sharedChatReaderDock else { return "" }
        let width = statusBoxContentWidthLocked(state: &state)
        let viewport = sharedChatReaderViewportRowsLocked(state: &state)
        dock.clamp(viewportRows: viewport, width: width)
        state.sharedChatReaderDock = dock
        let top = max(1, state.row - reservedBottomRowsLocked(state: &state) + 1)
        let rows = dock.rows(width: width)
        let visible = Array(rows.enumerated().dropFirst(dock.scrollOffset).prefix(viewport))
        let headerText: String
        if !dock.isExpanded {
            let messageLabel = dock.entries.count == 1 ? "message" : "messages"
            headerText = "Chat · \(dock.entries.count) \(messageLabel) · \(dock.unreadCount) new"
        } else if dock.entries.isEmpty {
            headerText = "Chat · 0 messages"
        } else {
            headerText = "Chat · \(dock.selectedIndex + 1)/\(dock.entries.count) · \(dock.unreadCount) new"
        }
        guard sharedChatReaderReservedRowsLocked(state: &state) > 0 else { return "" }
        // The collapsed reader keeps the same bordered compact header used by
        // the expanded reader, rather than unframed body-coloured text.
        let palette = TerminalStyle.SharedChat.palette(for: TerminalMarkdownPalette.detected.appearance)
        let boxWidth = statusBoxWidthLocked(state: &state)
        let topTitle = Self.fit(headerText, width: max(1, boxWidth - 5))
        let topRule = String(repeating: "─", count: max(0, boxWidth - TerminalTextMetrics.displayWidth(topTitle) - 5))
        let header = "\(palette.border)╭─ \(palette.title)\(topTitle)\(palette.border) \(topRule)╮\(TerminalStyle.reset)"
        guard dock.isExpanded else {
            return "\u{1B}7\u{1B}[\(top);1H\u{1B}[2K\(header)\u{1B}8"
        }
        // Use the dedicated muted shared-chat palette rather than the orange
        // input chrome.
        let footerText = Self.fit("↑/↓ scroll · ←/→ message · Home/End first/last", width: max(1, boxWidth - 5))
        let footerRule = String(repeating: "─", count: max(0, boxWidth - TerminalTextMetrics.displayWidth(footerText) - 5))
        let footer = "\(palette.border)╰─ \(palette.body)\(footerText)\(palette.border) \(footerRule)╯\(TerminalStyle.reset)"
        var sequence = "\u{1B}7"
        let lines = viewport > 0
            ? [header] + visible.map { index, row in
                let textStyle = index == 0 ? TerminalStyle.Text.muted : TerminalStyle.Text.primary
                return "\(palette.border)│\(TerminalStyle.reset) \(textStyle)\(Self.padded(Self.fit(row, width: width), width: width))\(TerminalStyle.reset) \(palette.border)│\(TerminalStyle.reset)"
            } + [footer]
            : [header]
        for (offset, line) in lines.enumerated() {
            sequence += "\u{1B}[\(top + offset);1H\u{1B}[2K" + line
        }
        sequence += "\u{1B}8"
        return sequence
    }

    func inputPanelRenderSequenceLocked(state: inout State) -> String {
        guard let inputPanelState = state.inputPanelState else {
            return ""
        }

        let reservedRows = reservedBottomRowsLocked(state: &state)
        let topRow = max(1, state.row - reservedRows + 1) + sharedChatReaderReservedRowsLocked(state: &state)
        let boxWidth = statusBoxWidthLocked(state: &state)
        let orange = TerminalStyle.Chrome.promptBorder
        let dim = TerminalStyle.Chrome.suggestion
        let reset = TerminalStyle.reset
        let horizontalRule = String(repeating: "─", count: max(0, boxWidth - 2))
        let contentWidth = statusBoxContentWidthLocked(state: &state)
        let inputRows = inputPanelDisplayRowsLocked(
            state: &state,
            text: inputPanelState.text,
            cursorIndex: inputPanelState.cursorIndex
        )
        let suggestionRows = inputPanelSuggestionRowsLocked(
            state: &state,
            lines: inputPanelState.suggestionLines,
            selectedIndex: inputPanelState.suggestionSelectedIndex
        )
        let modeLine = Self.padded(
            Self.inputPanelModeLineText(
                modeText: inputPanelState.modeText,
                helpText: inputPanelState.helpText,
                compactHelpText: inputPanelState.compactHelpText,
                sharedChatBadge: sharedChatReaderModeRowBadgeLocked(state: &state),
                prioritizesModeText: inputPanelState.prioritizesModeText,
                width: contentWidth
            ),
            width: contentWidth
        )

        let inputSequence = inputRows.enumerated().map { offset, inputRow in
            [
                "\u{1B}[\(topRow + offset + 1);1H",
                "\u{1B}[2K",
                orange,
                "│",
                reset,
                " ",
                inputRow,
                " ",
                orange,
                "│",
                reset
            ].joined()
        }.joined()
        let suggestionSequence = suggestionRows.enumerated().map { offset, suggestionRow in
            [
                "\u{1B}[\(topRow + inputRows.count + offset + 1);1H",
                "\u{1B}[2K",
                orange,
                "│",
                reset,
                " ",
                dim,
                suggestionRow,
                reset,
                " ",
                orange,
                "│",
                reset
            ].joined()
        }.joined()
        let modeRow = topRow + inputRows.count + suggestionRows.count + 1
        let parts = [
            "\u{1B}7",
            "\u{1B}[\(topRow);1H",
            "\u{1B}[2K",
            orange,
            "╭",
            horizontalRule,
            "╮",
            reset,
            inputSequence,
            suggestionSequence,
            "\u{1B}[\(modeRow);1H",
            "\u{1B}[2K",
            orange,
            "│",
            reset,
            " ",
            dim,
            modeLine,
            reset,
            " ",
            orange,
            "│",
            reset,
            "\u{1B}[\(modeRow + 1);1H",
            "\u{1B}[2K",
            orange,
            "├",
            horizontalRule,
            "┤",
            reset,
            "\u{1B}8"
        ]
        return parts.joined()
    }

    static func inputPanelModeLineText(
        modeText: String,
        helpText: String,
        compactHelpText: String?,
        sharedChatBadge: String? = nil,
        prioritizesModeText: Bool = false,
        width: Int
    ) -> String {
        // Normally chat leads because this badge is the last indicator when the
        // dock cannot fit. During the picker the selected accent takes priority:
        // with zero suggestion rows the mode text is its only visible location.
        let modeAndBadge: String
        if let sharedChatBadge {
            modeAndBadge = prioritizesModeText
                ? "\(modeText) · \(sharedChatBadge)"
                : "\(sharedChatBadge) · \(modeText)"
        } else {
            modeAndBadge = modeText
        }
        let fullText = "\(modeAndBadge) · \(helpText)"
        guard visibleCharacterCount(fullText) > width,
              let compactHelpText else {
            return fit(fullText, width: width)
        }
        return fit("\(modeAndBadge) · \(compactHelpText)", width: width)
    }

    func statusRenderSequenceLocked(state: inout State) -> String {
        let boxWidth = statusBoxWidthLocked(state: &state)
        let contentWidth = statusBoxContentWidthLocked(state: &state)
        let orange = TerminalStyle.Chrome.promptBorder
        let lightText = TerminalStyle.Text.secondary
        let reset = TerminalStyle.reset
        let horizontalRule = String(repeating: "─", count: max(0, boxWidth - 2))
        let text = Self.fit(statusTextLocked(state: &state), width: contentWidth)
        // Keep the status bar's neutral foreground quieter than terminal white.
        // Semantic fragments retain their own colors; after each reset, restore
        // the light-gray baseline instead of falling back to the terminal default.
        let styledText = lightText + text.replacingOccurrences(
            of: reset,
            with: reset + lightText
        )
        let padding = max(0, contentWidth - Self.visibleCharacterCount(text))
        let isAttachedToInputPanel = state.inputPanelState != nil
        var sequence = "\u{1B}7"
        if !isAttachedToInputPanel {
            sequence += "\u{1B}[\(max(1, state.row - 2));1H"
            + "\u{1B}[2K"
            + orange
            + "╭"
            + horizontalRule
            + "╮"
            + reset
        }
        sequence += "\u{1B}[\(max(1, state.row - 1));1H"
        + "\u{1B}[2K"
        + orange
        + "│"
        + reset
        + " "
        + styledText
        + reset
        + String(repeating: " ", count: padding)
        + " "
        + orange
        + "│"
        + reset
        + "\u{1B}[\(state.row);1H"
        + "\u{1B}[2K"
        + orange
        + "╰"
        + horizontalRule
        + "╯"
        + reset
        + "\u{1B}8"
        return sequence
    }

    func reservedBottomRowsLocked(state: inout State) -> Int {
        guard !state.isFooterHidden else { return 0 }
        guard let inputPanelState = state.inputPanelState else {
            return Self.standaloneStatusRows
        }
        return sharedChatReaderReservedRowsLocked(state: &state)
        + Self.inputPanelChromeRows
        + inputPanelDisplayLineCountLocked(
            state: &state,
            text: inputPanelState.text,
            cursorIndex: inputPanelState.cursorIndex
        )
        + inputPanelSuggestionRowCountLocked(state: &state)
        + Self.attachedStatusRows
    }

    func minimumRowsLocked(state: inout State) -> Int {
        let minimumReservedRows: Int
        if state.inputPanelState == nil {
            minimumReservedRows = Self.standaloneStatusRows
        } else {
            // Geometry must remain valid for short (8-row) terminals even
            // when a dock is open: at that height the dock claims no reserved
            // row and its unread counter is folded into the mode row instead.
            minimumReservedRows = Self.inputPanelChromeRows + Self.attachedStatusRows + 1
        }
        return max(5, minimumReservedRows + Self.minimumScrollableRows)
    }

    nonisolated func statusTextLocked(state: inout State) -> String {
        let tokensUsed = state.latestContextWindow?.usedTokens
        ?? state.latestMetrics?.totalTokenCount
        var fragments: [String] = []
        if let accessModeFragment = Self.accessModeStatusFragment(state.localExecAccessMode) {
            fragments.append(accessModeFragment)
        }
        if let voiceFragment = Self.voiceStatusFragment(voiceMode: state.voiceModeState) {
            fragments.append(voiceFragment)
        }
        if state.latestModelID != nil, state.isProcessing {
            let loader = Self.spinnerFrames[state.spinnerIndex % Self.spinnerFrames.count]
            fragments.append(loader)
        }
        if let latestAgentName = state.latestAgentName {
            fragments.append(Self.agentNameStatusFragment(latestAgentName))
        }
        if let latestModelID = state.latestModelID {
            fragments.append(
                Self.modelStatusFragment(
                    modelID: latestModelID,
                    thinkingSelection: state.latestThinkingSelection
                )
            )
        }
        if tokensUsed != nil || state.latestContextWindow?.maxTokens != nil {
            let contextText = StatusMetricsFormatting.tokenWindowText(
                usedTokens: state.latestContextWindow?.usedTokens,
                metricUsedTokens: tokensUsed,
                maxTokens: state.latestContextWindow?.maxTokens
            )
            fragments.append(contextText)
        }
        if state.isProcessing, let startInstant = state.processingStartInstant {
            // Live elapsed time while the request is running. Whole seconds keep
            // the fragment stable between ticks so only the spinner-driven
            // redraws (already happening) carry the once-per-second change.
            let elapsedSeconds = Double(
                startInstant.duration(to: ContinuousClock.now).components.seconds
            )
            fragments.append(StatusMetricsFormatting.durationText(elapsedSeconds))
        } else if let duration = state.latestMetrics?.responseDurationSeconds {
            fragments.append(StatusMetricsFormatting.durationText(duration))
        }
        if let latestMetrics = state.latestMetrics,
           let tokenCountsText = Self.styledGenerationTokenCountsFragment(latestMetrics) {
            fragments.append(tokenCountsText)
        }
        if let latestMetrics = state.latestMetrics,
           let throughputText = Self.styledGenerationThroughputFragment(latestMetrics) {
            fragments.append(throughputText)
        }
        if let latestSubscriptionUsage = state.latestSubscriptionUsage,
           let usageText = Self.styledSubscriptionUsageFragment(latestSubscriptionUsage) {
            fragments.append(usageText)
        }
        if let latestGitStatusSummary = state.latestGitStatusSummary {
            fragments.append(Self.gitStatusFragment(summary: latestGitStatusSummary))
        }
        return fragments.joined(separator: " · ")
    }

    static func accessModeStatusFragment(_ accessMode: AgentLocalExecAccessMode) -> String? {
        switch accessMode {
        case .standard:
            return nil
        case .fullAccess:
            return "\(TerminalStyle.Status.failure)●\(TerminalStyle.reset)"
        }
    }

    /// The microphone with U+20E0 COMBINING ENCLOSING CIRCLE BACKSLASH: the
    /// terminal's barred microphone for a paused voice mode, the app's
    /// `mic.slash`.
    static let pausedVoiceGlyph = "🎤\u{20E0}"

    /// The voice-mode indicator, the first fragment after the full-access dot:
    /// voice mode's state, as the app's indicator names it. Reading aloud wins
    /// over the pause, the pause over the start; `nil` while voice mode is
    /// off.
    static func voiceStatusFragment(voiceMode: VoiceModeSessionState) -> String? {
        guard voiceMode.isOn else { return nil }
        let glyph: String
        let style: String
        if voiceMode.isSpeaking {
            glyph = "🔊"
            style = TerminalStyle.Status.active
        } else if voiceMode.isPaused {
            glyph = Self.pausedVoiceGlyph
            style = TerminalStyle.Text.muted
        } else if voiceMode.isStarting {
            glyph = "🎙️"
            style = TerminalStyle.Text.muted
        } else {
            glyph = "🎤"
            style = TerminalStyle.Status.active
        }
        return "\(style)\(glyph)\(TerminalStyle.reset)"
    }

}
