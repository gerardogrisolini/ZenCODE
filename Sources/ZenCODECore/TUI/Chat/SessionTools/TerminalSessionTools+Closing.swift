//
//  TerminalSessionTools+Closing.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  The end of a chat that opened other sessions: the terminal asks whether to
//  close them too or to leave them open, and closes them. Only the user decides
//  it. A single session ends before that with a `/exit` sent by
//  `sessions.send`, whose tab closes the same way.
//

import Foundation
import ZenCODERuntime

extension TerminalSessionTools {
    /// How long a session has to end before this `zen` goes on without it.
    nonisolated static let exitTimeout: Duration = .seconds(10)

    /// Asks every open session to end, all together, and closes the tab of each
    /// that did within `timeout`. Returns a row for each that did not end, or
    /// whose tab stays.
    func closeSessions(within timeout: Duration = exitTimeout) async -> [String] {
        let open = takeSessions()
        return await withTaskGroup(of: (Int, String?).self) { group in
            for (index, session) in open.enumerated() {
                group.addTask { (index, await Self.close(session, within: timeout)) }
            }
            var rows: [Int: String] = [:]
            for await (index, row) in group {
                rows[index] = row
            }
            return rows.sorted { $0.key < $1.key }.map(\.value)
        }
    }

    /// The row of what could not be done for `session`, `nil` when it is closed.
    private nonisolated static func close(_ session: Session, within timeout: Duration) async -> String? {
        defer { session.peer.close() }
        session.peer.requestExit()
        guard await isClosed(session.peer, within: timeout) else {
            return "ZenCODE: \(screenName(of: session)) did not close in time: look at its tab."
        }
        return await closeTab(of: session)
    }

    /// Closes the tab of `session`, whose `zen` ended. Returns the row of why
    /// it stays, `nil` when it is closed.
    nonisolated static func closeTab(of session: Session) async -> String? {
        do {
            try await session.tab.closeAfterExit()
            return nil
        } catch {
            return "ZenCODE: \(screenName(of: session)) ended, but its tab was not closed. \(error.localizedDescription)"
        }
    }

    private nonisolated static func screenName(of session: Session) -> String {
        SessionToolNoticeText.screenName(project: session.projectName, title: session.title)
    }

    /// Whether the link of `peer` closed within `timeout`.
    private nonisolated static func isClosed(_ peer: SessionLinkPeer, within timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await peer.waitUntilClosed()
                return !Task.isCancelled
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let isClosed = await group.next() ?? false
            group.cancelAll()
            return isClosed
        }
    }
}

extension TerminalChat {
    /// Asks whether to close the sessions this one opened that are still open,
    /// and closes them on a yes. Does nothing without such sessions or without
    /// an interactive terminal, where they stay open.
    ///
    /// Runs once the chat has ended and its status bar has stopped, as
    /// ``offerWorktreeClosureIfNeeded()``. From here on nothing is told of
    /// those sessions.
    func offerOpenedSessionsClosureIfNeeded() async {
        guard stdinIsTerminal, let sessionTools, !sessionTools.sessions.isEmpty else { return }
        sessionTools.hasChatEnded = true
        let open = sessionTools.sessions
        let isClosing = await TerminalCheckboxMenu.selectOneOffActor(
            title: Self.openedSessionsMenuTitle(open),
            items: Self.openedSessionsMenuItems(count: open.count),
            selected: false
        ) ?? false
        guard isClosing else { return }
        // One that closed while the menu was open is not asked again.
        let rows = await sessionTools.closeSessions()
        if !rows.isEmpty {
            AgentOutput.standardOutput.writeString(rows.joined(separator: "\n") + "\n")
        }
    }

    /// The title of the question: how many sessions are open, and which. It is
    /// cut to one line, so the number comes first.
    private nonisolated static func openedSessionsMenuTitle(_ sessions: [TerminalSessionTools.Session]) -> String {
        let names = sessions.map {
            SessionToolNoticeText.screenName(project: $0.projectName, title: $0.title)
        }
        let count = sessions.count == 1
            ? "1 session you opened is still open"
            : "\(sessions.count) sessions you opened are still open"
        return "\(count): \(names.joined(separator: ", "))"
    }

    /// The rows of the question: keep them open, the default, or close them.
    private nonisolated static func openedSessionsMenuItems(
        count: Int
    ) -> [TerminalCheckboxMenuItem<Bool>] {
        let them = count == 1 ? "it" : "them"
        return [
            TerminalCheckboxMenuItem(value: false, title: "Keep \(them) open", detail: nil),
            TerminalCheckboxMenuItem(
                value: true,
                title: "Close \(them)",
                detail: "Work stops; chats not saved with /sessions save are lost"
            )
        ]
    }
}
