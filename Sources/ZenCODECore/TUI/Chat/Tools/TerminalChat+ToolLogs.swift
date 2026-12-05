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

    /// `/tools logs`: shows the recent tool execution records of this session
    /// only, never the history of the others
    /// (``TerminalToolLogReader/recent(sessionID:toolDescriptors:)``, the most
    /// recent first, their titles completed with the descriptors the session
    /// already knows: `AgentCoreSessionRunner.knownToolDescriptorLookup(sessionID:)`,
    /// which never starts a discovery) in the panel of
    /// ``TerminalToolLogPanelController``: the list of the records, or
    /// directly the only one, with the layout and the keys of `/subagent`.
    /// Like the `/subagent` detail the panel is modal, hiding the bottom
    /// layout and owning every key but end-of-input, so it reads the keyboard
    /// through the panel loop that already owns it and never contends for
    /// standard input. It replaces a panel already open, keeping the bottom
    /// layout hidden from one panel to the other, and runs while a prompt is
    /// generating, which goes on meanwhile.
    ///
    /// The read of the system log may take seconds, so the panel opens at
    /// once on ``TerminalToolLogPanelController/loadingRow`` and the log is
    /// read in the background (``TerminalToolLogPanelController/load(_:)``):
    /// the command returns at once, and the loop goes on handling the keys
    /// (`Esc` or `q` close the panel and cancel the read) and the generation.
    /// A log that cannot be read, and an empty one, close the panel and are
    /// written as a message (``toolLogsLoadDidFail(_:session:)``).
    ///
    /// Without the interactive layout (``detailPanelScreen()``) it reads the
    /// log, then prints a bounded snapshot of the records on standard error
    /// (``toolLogsSnapshotText(_:)``) and waits for nothing; a log that cannot
    /// be read, and an empty one, are written as a message.
    ///
    /// The panel shows each record as the log holds it, as the snapshot does: the
    /// log carries no tool result, and a failed call's error description is
    /// already in the `summary` of its record.
    func handleToolLogsCommand() async {
        guard let screen = detailPanelScreen() else {
            await writeToolLogsSnapshot()
            return
        }
        await closeDetailPanel(reason: .replaced, keepsFooterHidden: true)
        await openDetailPanel(.toolLogs, on: screen)
    }

    /// `/tools logs` without the interactive layout: reads the records, then
    /// prints their snapshot, or why there is none.
    private func writeToolLogsSnapshot() async {
        let records: [TerminalToolLogRecord]
        do {
            records = try await toolLogsRead()()
        } catch is CancellationError {
            return
        } catch {
            await writeToolLogsMessage(for: .unreadable(error.localizedDescription))
            return
        }
        guard !records.isEmpty else {
            await writeToolLogsMessage(for: .empty)
            return
        }
        await writeSystemMessage(Self.toolLogsSnapshotText(records))
    }

    /// The `/tools logs` part of ``openDetailPanel(_:on:)``: creates the
    /// controller of the panel drawn in `session`, makes it the open panel,
    /// routes the panel keys to it as for the list (whose `Esc` and `q`
    /// close the panel while it loads) and starts reading the records
    /// (``TerminalToolLogPanelController/load(_:)``), which then open on the
    /// only record or on the list.
    func openToolLogsPanel(in session: TerminalModalSession) async {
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
            loadDidFail: { [weak self] failure in
                await self?.toolLogsLoadDidFail(failure, session: session)
            },
            sharedChatUnreadCount: { [weak self] in self?.sharedChatUnreadCount ?? 0 },
            standardErrorIsTerminal: AgentOutput.standardErrorIsTerminal
        ))
        detailPanel = TerminalDetailPanel(content: .toolLogs(controller), session: session)
        // The routing is set before the read starts: a read that ends at once
        // routes the keys for what it opens, and this call never overrides it.
        await setDetailPanelMode(.list, kind: .toolLogs)
        guard detailPanel?.session === session else { return }
        controller.load(toolLogsRead())
    }

    /// The read of the panel opened in `session` showed no record: closes
    /// the panel, while it is still the one open, and says why.
    func toolLogsLoadDidFail(
        _ failure: TerminalToolLogPanelController.LoadFailure,
        session: TerminalModalSession
    ) async {
        guard detailPanel?.session === session else { return }
        await closeDetailPanel(reason: .dismissed)
        await writeToolLogsMessage(for: failure)
    }

    /// Why `/tools logs` shows no record, as a message of the transcript.
    private func writeToolLogsMessage(for failure: TerminalToolLogPanelController.LoadFailure) async {
        switch failure {
        case .empty:
            await writeSystemMessage("ZenCODE: no tool execution logs found for this session yet.\n")
        case let .unreadable(description):
            // TUI messages use stderr; ACP stdout remains reserved for protocol traffic.
            await writeFailureMessage("ZenCODE: unable to read the tool execution logs: \(description)\n")
        }
    }

    /// The read of the records `/tools logs` shows, off the session actor:
    /// the descriptors the session already knows, then the system log, of this
    /// session only. The session ID is the one the terminal shows when the panel
    /// opens; a record of another session, or of a delegated agent that another
    /// session started, is never part of it.
    private func toolLogsRead() -> @Sendable () async throws -> [TerminalToolLogRecord] {
        let sessionRunner = sessionRunner
        let sessionID = sessionID
        return {
            let toolDescriptors = await sessionRunner.knownToolDescriptorLookup(sessionID: sessionID)
            return try await TerminalToolLogReader.recent(
                sessionID: sessionID,
                toolDescriptors: toolDescriptors
            )
        }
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
