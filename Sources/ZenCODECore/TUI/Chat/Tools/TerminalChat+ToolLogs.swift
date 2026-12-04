//
//  TerminalChat+ToolLogs.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 09/11/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// The most records the snapshot of ``toolLogsSnapshotText(_:)`` prints.
    nonisolated static let toolLogsSnapshotRecordLimit = 20
    /// The most detail lines the snapshot prints under each record.
    nonisolated static let toolLogsSnapshotDetailLineLimit = 6
    /// The widest line of the snapshot, in terminal columns; a longer title or
    /// detail line is cut with an ellipsis.
    nonisolated static let toolLogsSnapshotLineWidth = 160
    /// The indentation of the detail lines under a record of the snapshot.
    private nonisolated static let toolLogsSnapshotDetailIndent = "    "

    /// The input panel's mode while the `/tools logs` panel shows a record. As
    /// with the `/subagent` detail the panel is modal and hides the input
    /// panel, so its help is drawn in the bottom border of the panel
    /// (``TerminalDetailPanel/Kind/panelModeOverride(for:detailReturnsToList:)``).
    nonisolated static let toolLogsDetailPanelOverride = TerminalPanelModeOverride(
        modeText: "Tool logs",
        helpText: subAgentDetailPanelOverride.helpText
    )

    /// The input panel's mode while the `/tools logs` panel shows a record that
    /// it opened from the list: `Esc` goes back to the list instead of closing
    /// the panel.
    nonisolated static let toolLogsListDetailPanelOverride = TerminalPanelModeOverride(
        modeText: "Tool logs",
        helpText: subAgentListDetailPanelOverride.helpText
    )

    /// The input panel's mode while the `/tools logs` panel lists the records.
    nonisolated static let toolLogsListPanelOverride = TerminalPanelModeOverride(
        modeText: "Tool logs",
        helpText: subAgentListPanelOverride.helpText
    )

    /// The input panel's mode that goes with each routing of the panel keys to
    /// the `/tools logs` panel: ``toolLogsListPanelOverride`` for the record
    /// list, ``toolLogsDetailPanelOverride`` for a record (or
    /// ``toolLogsListDetailPanelOverride`` when `detailReturnsToList`: the
    /// record was opened from the list), none once the panel is closed.
    nonisolated static func toolLogsPanelModeOverride(
        for mode: TerminalInteractiveLineReader.SubAgentDetailMode,
        detailReturnsToList: Bool = false
    ) -> TerminalPanelModeOverride? {
        switch mode {
        case .closed: nil
        case .list: toolLogsListPanelOverride
        case .detail: detailReturnsToList ? toolLogsListDetailPanelOverride : toolLogsDetailPanelOverride
        }
    }

    // MARK: - /tools logs

    /// `/tools logs`: reads the recent tool execution records
    /// (``TerminalToolLogReader/recent()``, the most recent first) and shows
    /// them in the panel of ``TerminalToolLogPanelController``: the list of the
    /// records, or directly the only one, with the layout and the keys of
    /// `/subagent`. Like the `/subagent` detail the panel is modal, hiding the
    /// bottom layout and owning every key but end-of-input, so it reads the
    /// keyboard through the panel loop that already owns it and never contends
    /// for standard input. It replaces a panel already open, keeping the bottom
    /// layout hidden from one panel to the other, and runs while a prompt is
    /// generating, which goes on meanwhile.
    ///
    /// Without the interactive layout (``detailPanelScreen()``) it prints a
    /// bounded snapshot of the records on standard error
    /// (``toolLogsSnapshotText(_:)``) and waits for nothing. A log that cannot
    /// be read, and an empty one, are written as a message and open nothing.
    ///
    /// Only the panel shows the result of the calls (``toolLogResult(for:)``),
    /// read when the detail of one record opens: the snapshot is the records as
    /// they were read.
    func handleToolLogsCommand() async {
        let records: [TerminalToolLogRecord]
        do {
            records = try await TerminalToolLogReader.recent()
        } catch is CancellationError {
            return
        } catch {
            // TUI messages use stderr; ACP stdout remains reserved for protocol traffic.
            await writeFailureMessage(
                "ZenCODE: unable to read the tool execution logs: \(error.localizedDescription)\n"
            )
            return
        }
        guard !records.isEmpty else {
            await writeSystemMessage("ZenCODE: no tool execution logs found yet.\n")
            return
        }
        // The layout is checked after the read, which may take a while: the
        // screen may have changed meanwhile.
        guard let screen = detailPanelScreen() else {
            await writeSystemMessage(Self.toolLogsSnapshotText(records))
            return
        }
        await closeDetailPanel(reason: .replaced, keepsFooterHidden: true)
        await openDetailPanel(.toolLogs(records), on: screen)
    }

    /// The result of the call of `record`, read when the panel opens its detail
    /// and only then (``TerminalToolLogResults``): the record decides whether
    /// the call is the coordinator's or a delegated agent's, and
    /// ``ChatSessionController/toolCallDetail(callID:agentID:)`` reads that one
    /// call from the history the session already holds. Nothing is read from
    /// disk, nothing is kept for the record list, and the panel releases what it
    /// read when the detail closes.
    func toolLogResult(for record: TerminalToolLogRecord) async -> TerminalToolLogRecord.Result {
        let chatSession = chatSession
        return await TerminalToolLogResults.result(
            for: record,
            sessionID: chatSession.sessionID,
            toolCallDetail: { callID, agentID in
                await chatSession.toolCallDetail(callID: callID, agentID: agentID)
            }
        )
    }

    /// The `/tools logs` part of ``openDetailPanel(_:on:)``: creates the
    /// controller of the panel drawn in `session`, makes it the open panel,
    /// routes the panel keys to it and opens it on `records`, on the only
    /// record or on the list.
    func openToolLogsPanel(
        _ records: [TerminalToolLogRecord],
        in session: TerminalModalSession
    ) async {
        let controller = TerminalToolLogPanelController(environment: .init(
            viewport: { session.dialogViewport() },
            present: { lines in
                session.updateDialog(TerminalDialogPresentation(prompt: lines.joined(separator: "\n")))
            },
            isCancelled: { session.isCancelled },
            onClosed: { [weak self] reason in
                await self?.closeDetailPanel(reason: reason)
            },
            modeDidChange: { [weak self] isChoosing in
                await self?.detailPanelModeDidChange(isChoosing: isChoosing, session: session)
            },
            sharedChatUnreadCount: { [weak self] in self?.sharedChatUnreadCount ?? 0 },
            resultLookup: { [weak self] record in
                guard let self else { return .unavailable(TerminalToolLogResults.panelClosedReason) }
                return await self.toolLogResult(for: record)
            },
            standardErrorIsTerminal: AgentOutput.standardErrorIsTerminal
        ))
        detailPanel = TerminalDetailPanel(content: .toolLogs(controller), session: session)
        await setDetailPanelMode(records.count == 1 ? .detail : .list, kind: .toolLogs)
        controller.open(records)
    }

    // MARK: - Snapshot

    /// The bounded snapshot `/tools logs` prints without the interactive
    /// layout: a heading, then the most recent
    /// ``toolLogsSnapshotRecordLimit`` records, each as its numbered title and
    /// its first ``toolLogsSnapshotDetailLineLimit`` non-blank detail lines
    /// indented under it, every line cut at ``toolLogsSnapshotLineWidth``
    /// columns, and a last line counting the older records left out. The
    /// records are already free of terminal control characters
    /// (``TerminalToolLogRecord``); nothing here adds any. Ends with a newline.
    nonisolated static func toolLogsSnapshotText(_ records: [TerminalToolLogRecord]) -> String {
        let shown = records.prefix(toolLogsSnapshotRecordLimit)
        var lines = [
            records.count > shown.count
                ? "Tool execution logs, newest first (\(shown.count) of \(records.count)):"
                : "Tool execution logs, newest first (\(shown.count)):"
        ]
        for (index, record) in shown.enumerated() {
            lines.append(cutSnapshotLine("\(index + 1). \(record.title)"))
            let detail = record.detail
                .split(separator: "\n", omittingEmptySubsequences: true)
                .filter { !$0.allSatisfy(\.isWhitespace) }
            for line in detail.prefix(toolLogsSnapshotDetailLineLimit) {
                lines.append(cutSnapshotLine(toolLogsSnapshotDetailIndent + String(line)))
            }
            if detail.count > toolLogsSnapshotDetailLineLimit {
                let left = detail.count - toolLogsSnapshotDetailLineLimit
                lines.append(toolLogsSnapshotDetailIndent + "… \(left) more detail line\(left == 1 ? "" : "s")")
            }
        }
        if records.count > shown.count {
            let left = records.count - shown.count
            lines.append("… \(left) older record\(left == 1 ? "" : "s") not shown.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private nonisolated static func cutSnapshotLine(_ line: String) -> String {
        TerminalANSIText.truncate(line, to: toolLogsSnapshotLineWidth)
    }
}
