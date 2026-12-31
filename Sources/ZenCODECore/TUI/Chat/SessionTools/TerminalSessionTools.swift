//
//  TerminalSessionTools.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The host of the `sessions.*` tools in the terminal: the sessions this one
//  opened, each a `zen` in a tab of its own, and what a call does with them.
//  Opening one is in `TerminalSessionTools+Opening.swift`, what this session
//  is told of them in `TerminalSessionTools+Notices.swift`, and closing them
//  once it ends in `TerminalSessionTools+Closing.swift`. While Telegram drives
//  the terminal, its chat also asks what only the user can decide in them.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Runs the calls of the `sessions.*` tools of the interactive terminal chat.
///
/// The sessions belong to the terminal, not to the session it runs: they stay
/// after `/sessions new` and `/sessions load`. When this `zen` ends their links
/// close, and their tabs go on, unless the user closes them too.
@ChatSessionActor
final class TerminalSessionTools {
    /// A session this one opened.
    struct Session {
        /// The short id, such as `s1`, never given to another one.
        let id: String
        /// Kept because releasing it closes the link.
        let peer: SessionLinkPeer
        let tab: TerminalTab
        /// The label of its project (``SessionToolTargets``), for the model.
        let project: String
        /// The name of its project, for the screen.
        let projectName: String
        var title: String?
        /// It took a `/exit` sent from here: its tab closes once it ends.
        var isExiting = false

        /// What the model reads of it before what it is told.
        var headline: String {
            let title = title.map { ", title \(SessionToolQuote.line($0, limit: 80))" } ?? ""
            return "\(id), project \(project)\(title):"
        }
    }

    /// What the system prompt says of the tools.
    nonisolated static let instructions = SessionToolSurface.terminal.instructions

    /// The chat of this `zen`, set once it exists. Its slot gets the source of
    /// the notices, which Telegram asks while it drives it.
    weak var chat: TerminalChat? {
        didSet {
            guard let chat else { return }
            chat.sessionHost.setNoticeSource(noticeSource, in: chat.terminalSlotID)
        }
    }
    /// The folder this session works in, always a known project.
    nonisolated let workingDirectory: URL
    /// The open sessions, in the order they opened.
    private(set) var sessions: [Session] = []
    private var lastNumber = 0
    /// The chat ended: what still happens in the sessions is not shown.
    var hasChatEnded = false
    /// The sessions that closed since the last list, as it names them.
    private var closedSessions: [String] = []

    var notices = SessionToolNotices()
    /// Runs from a notice that starts a turn until those close to it came too.
    var gathering: Task<Void, Never>?
    /// The held notices wait for the loop to be free, or for the Telegram channel
    /// when it drives, and for live voice to be quiet.
    var areNoticesReady = false
    /// A turn tells notices now, of the loop or of Telegram: one at a time.
    var isTellingNotices = false
    /// The messages of the shared chats of those sessions that the loop has not
    /// taken for its reader, oldest first, each with the label it shows.
    var chatMessages: [SessionToolChatMessage] = []
    /// Not `nil` from a wake of the loop for ``chatMessages`` until it takes
    /// them: one is on its way at most.
    var chatWake: Task<Void, Never>?

    nonisolated init(workingDirectory: URL) {
        self.workingDirectory = workingDirectory
    }

    /// The host the runner of the terminal is built with.
    nonisolated var host: SessionToolHost {
        SessionToolHost(surface: .terminal, instructions: Self.instructions) { call in
            try await self.run(call)
        }
    }

    // MARK: - Lifetime

    /// Guides the session of `peer`, in `tab`, from now on.
    func add(peer: SessionLinkPeer, tab: TerminalTab, project: URL, among projects: [URL]) -> Session {
        lastNumber += 1
        let session = Session(
            id: "s\(lastNumber)",
            peer: peer,
            tab: tab,
            project: SessionToolTargets.projectLabel(project, among: projects),
            projectName: project.lastPathComponent
        )
        sessions.append(session)
        Task(name: "ZenCODE.TUI.opened-session") { [weak self, id = session.id] in
            for await event in peer.events {
                await self?.didReceive(event, from: id)
            }
            await self?.sessionDidClose(id)
        }
        return session
    }

    private func didReceive(_ event: SessionToolEvent, from id: String) async {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].title = event.title ?? sessions[index].title
        await tell(event, of: sessions[index])
    }

    private func sessionDidClose(_ id: String) async {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let session = sessions.remove(at: index)
        closedSessions.append(String(session.headline.dropLast()))
        await tellClosing(of: session)
        if session.isExiting, let row = await Self.closeTab(of: session), !hasChatEnded {
            await chat?.renderCoordinator.writeSessionNotice(row)
        }
    }

    /// Closes the links: this `zen` ends, and the other tabs go on.
    func close() {
        for session in takeSessions() {
            session.peer.close()
        }
    }

    /// Stops guiding every session: the open ones are the caller's from now on.
    func takeSessions() -> [Session] {
        let open = sessions
        sessions = []
        gathering?.cancel()
        chatWake?.cancel()
        chatMessages = []
        if let chat {
            chat.sessionHost.removeGuidedRequests(in: chat.terminalSlotID)
        }
        return open
    }

    // MARK: - Calls

    /// Runs `call` and returns what the model reads; it reads the text of a
    /// thrown error too.
    func run(_ call: SessionToolCall) async throws -> String {
        switch call.tool {
        case .list:
            return await list()
        case .open:
            return try await open(call.arguments)
        case .show:
            let session = try session(in: call.arguments)
            try await session.tab.show()
            return "The tab of \(session.id) is in front now."
        case .send:
            return try await send(call.arguments)
        case .message, .status, .read, .answer, .stop:
            return try await ask(call.tool, of: session(in: call.arguments), call.arguments.jsonValue)
        }
    }

    /// Sends a prompt to a session, which is marked first when the prompt is
    /// ``SessionToolPrompt/exitCommand`` (``Session/isExiting``).
    private func send(_ arguments: SessionToolArguments) async throws -> String {
        let session = try session(in: arguments)
        guard try arguments.text("text") == SessionToolPrompt.exitCommand else {
            return try await ask(.send, of: session, arguments.jsonValue)
        }
        // Before the call: the session may close right after its answer.
        setExiting(true, of: session.id)
        do {
            return try await ask(.send, of: session, arguments.jsonValue)
        } catch {
            // As before this call: a `/exit` taken earlier still ends it.
            setExiting(session.isExiting, of: session.id)
            throw error
        }
    }

    private func setExiting(_ isExiting: Bool, of id: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].isExiting = isExiting
    }

    /// Runs a call in `session` itself.
    func ask(_ tool: SessionTool, of session: Session, _ arguments: JSONValue = .object([:])) async throws -> String {
        try await session.peer.call(SessionLinkCall(tool: tool, session: session.id, arguments: arguments))
    }

    private func session(in arguments: SessionToolArguments) throws -> Session {
        let name = try arguments.requiredText("session")
        guard let session = sessions.first(where: { $0.id == name.lowercased() }) else {
            throw SessionToolError(
                "No open session has the id \(SessionToolQuote.line(name)). Call sessions.list for the open ones."
            )
        }
        return session
    }

    // MARK: - List

    private func list() async -> String {
        let open = sessions
        // Asked together: one that is slow does not hold the others back.
        let answers = await withTaskGroup(of: (String, String).self) { group in
            for session in open {
                group.addTask { (session.id, await self.listLine(of: session)) }
            }
            var lines: [String: String] = [:]
            for await (id, line) in group {
                lines[id] = line
            }
            return lines
        }
        var lines = open.isEmpty ? ["No session that you opened is open."] : ["Sessions you opened:"]
        lines += open.compactMap { answers[$0.id] }
        if !closedSessions.isEmpty {
            lines.append("Closed since the last list: \(closedSessions.joined(separator: "; ")).")
            closedSessions = []
        }
        let projects = await projects()
        let labels = projects.map { SessionToolTargets.projectLabel($0, among: projects) }
        lines.append("Known projects: \(labels.joined(separator: ", ")).")
        return lines.joined(separator: "\n")
    }

    /// The line of `session`, which it writes itself.
    func listLine(of session: Session) async -> String {
        do {
            let line = try await ask(.list, of: session)
            // It knows its own project only, not that another has the same name.
            let start = "\(session.id): project "
            let name = SessionToolQuote.line(session.projectName, limit: 80)
            guard session.project != name, line.hasPrefix(start + name) else { return line }
            return start + session.project + line.dropFirst(start.count + name.count)
        } catch {
            return "\(session.id): project \(session.project), does not answer. \(error.localizedDescription)"
        }
    }
}
