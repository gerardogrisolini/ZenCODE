//
//  TerminalMemoryPanelController+Rendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation

extension TerminalMemoryPanelController {
    // MARK: - Rendering

    /// Draws the panel for the current viewport and presents it, with
    /// ``border`` in its bottom border.
    func render() {
        guard !isStopped else { return }
        let viewport = viewportWatch.frameViewport()
        // The interior width of `TerminalSubAgentDetailPanel.frameLines`.
        let width = max(1, viewport.columns - 4)
        let isTerminal = environment.standardErrorIsTerminal
        let statusRows = (pending.map { Status(kind: .info, text: $0.write.progressText) } ?? status)
            .map { Self.statusRows($0, width: width, standardErrorIsTerminal: isTerminal) } ?? []
        var headerRows: [String] = []
        var bodyRows: [String] = []
        if isLoading {
            bodyRows = [Self.loadingBodyRow(standardErrorIsTerminal: isTerminal)]
        } else if case .showing = panel.mode, let shownIndex {
            let record = records[shownIndex]
            if confirmingID == record.id {
                headerRows = Self.deleteConfirmationHeaderRows(standardErrorIsTerminal: isTerminal)
                bodyRows = Self.deleteConfirmationBodyRows(record, width: width)
            } else {
                headerRows = Self.headerRows(
                    record,
                    position: shownIndex + 1,
                    count: records.count,
                    width: width,
                    standardErrorIsTerminal: isTerminal
                ) + statusRows
                bodyRows = renderedDetail(record, width: width)
            }
        } else if case .choosing = panel.mode {
            headerRows = searchRows(width: width) + statusRows
        }
        present(headerRows: headerRows, bodyRows: bodyRows, viewport: viewport)
    }

    /// What the bottom border says now: the unread shared-chat messages and
    /// the help of the mode the panel shows (``panelModeOverride(for:detailReturnsToList:)``
    /// for ``readerMode``: the list, an entry's detail that goes back to it or
    /// closes the panel, with the keys of the actions that apply, or the delete
    /// confirmation).
    var border: TerminalSubAgentDetailPanel.BorderStatus {
        TerminalSubAgentDetailPanel.BorderStatus(
            unreadSharedChatCount: environment.sharedChatUnreadCount(),
            help: isLoading
                ? Self.loadingHelpText
                : Self.panelModeOverride(for: readerMode, detailReturnsToList: returnsToList)?.helpText
        )
    }

    /// The rows of the detail of `record` at `width`, rendered again only when
    /// the entry or the width changed.
    private func renderedDetail(_ record: Record, width: Int) -> [String] {
        if let detailRows, detailRows.id == record.id, detailRows.width == width {
            return detailRows.rows
        }
        detailRenderCount += 1
        let rows = Self.bodyRows(record, width: width, standardErrorIsTerminal: environment.standardErrorIsTerminal)
        detailRows = DetailRows(id: record.id, width: width, rows: rows)
        return rows
    }
}
