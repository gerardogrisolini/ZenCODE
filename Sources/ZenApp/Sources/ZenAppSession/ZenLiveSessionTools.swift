//
//  ZenLiveSessionTools.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  What the `sessions.*` tools of Live do in the app. Every call answers
//  soon: none waits for a turn to end.
//

import Foundation
import ZenCODECore

/// Runs the calls of the `sessions.*` tools (``ZenAppRuntime/liveTools``) on
/// the sessions of the app's window. The Live session is not one of them, so
/// Live cannot act on itself.
@MainActor
final class ZenLiveSessionTools {
    /// The owner, set once it is composed.
    weak var runtime: ZenAppRuntime?
    /// The number of each session, given when a call first sees it and never
    /// used for another one while Live runs.
    private var numbers: [UUID: Int] = [:]
    /// The openings whose outcome neither a call nor a notice told yet.
    var openings: [Opening] = []

    nonisolated init() {}

    /// The answer to a call that outlives Live.
    static let notRunning = SessionToolError("Live does not run any more, so nothing was done.")

    /// Runs `call` and returns what the model reads; it reads the text of a
    /// thrown error too.
    func run(_ call: SessionToolCall) async throws -> String {
        guard runtime?.live.session != nil else { throw Self.notRunning }
        let arguments = call.arguments
        return switch call.tool {
        case .list: list()
        case .open: try await open(arguments)
        case .send: try send(arguments)
        case .message: try await message(arguments)
        case .status: await SessionToolText.status(of: facts(of: try session(in: arguments)))
        case .read: try await read(arguments)
        case .answer: try await answer(arguments)
        case .stop: try await stop(arguments)
        case .show: try show(arguments)
        }
    }

    // MARK: - Sessions

    /// The window, while it can open and show sessions.
    var window: ZenWorkspaceWindow? {
        guard let window = runtime?.workspaceWindow,
              !window.isClosed, !window.isClosingWindow, !window.closeRequested else { return nil }
        return window
    }

    private var sessions: [ZenWindowSession] {
        window?.sessions.filter { !$0.isClosed } ?? []
    }

    /// The short id of `session`, such as `s1`.
    func id(of session: ZenWindowSession) -> String {
        let number = numbers[session.id] ?? numbers.count + 1
        numbers[session.id] = number
        return "s\(number)"
    }

    /// Live stopped: the next one starts without the ids this one knew.
    func forgetIDs() {
        numbers = [:]
    }

    private func session(in arguments: SessionToolArguments) throws -> ZenWindowSession {
        let name = try arguments.requiredText("session")
        // Only an id that a call gave already: a guessed one names nothing.
        guard let session = sessions.first(where: { numbers[$0.id] != nil && id(of: $0) == name.lowercased() }) else {
            throw SessionToolError(
                "No open session has the id \(SessionToolQuote.line(name)). Call sessions.list for the open ones."
            )
        }
        return session
    }

    /// What the list says of `session`, after its id.
    func headline(of session: ZenWindowSession) -> String {
        let status = session.status
        return SessionToolReply.headline(
            id: id(of: session),
            project: projectLabel(session.workspace),
            title: session.sessionTitle,
            agentName: status.agentName,
            modelID: status.modelID,
            isWaitingForUser: session.pendingRequest != nil,
            isWorking: session.isLineRunning,
            subAgentCount: session.subAgents.snapshots.count(where: \.pending),
            queuedCount: session.queuedLines.count,
            isDrivenFromTelegram: session.isDrivenFromTelegram,
            isShownOnScreen: session === window?.shownSession
        )
    }

    private func facts(of session: ZenWindowSession) -> SessionToolFacts {
        SessionToolFacts(session, id: id(of: session), headline: headline(of: session))
    }

    // MARK: - Reading

    private func list() -> String {
        var lines: [String] = []
        if window == nil {
            lines.append("The window of the app is closed: no session is open, and none can open until the user opens it.")
        } else if sessions.isEmpty {
            lines.append("No session is open.")
        } else {
            lines.append("Open sessions:")
            lines += sessions.map(headline(of:))
        }
        lines += takeOpeningNews()
        let projects = projects.map(projectLabel)
        lines.append(projects.isEmpty ? "No project is known." : "Known projects: \(projects.joined(separator: ", ")).")
        return lines.joined(separator: "\n")
    }

    private func read(_ arguments: SessionToolArguments) async throws -> String {
        let facts = facts(of: try session(in: arguments))
        let page = try arguments.page()
        switch try arguments.text("source")?.lowercased() ?? "answer" {
        case "answer": return try await SessionToolText.answer(of: facts, page: page)
        case "chat": return try await SessionToolText.chat(of: facts, page: page)
        default: throw SessionToolError("The argument “source” must be answer or chat.")
        }
    }

    /// Shows `session` when the screen can move to it (``selectForUser(_:)``),
    /// and brings the window forward, but not for a session that waits for
    /// something only the user can decide.
    private func show(_ arguments: SessionToolArguments) throws -> String {
        let session = try session(in: arguments)
        let id = id(of: session)
        let isUsersAlone = session.snapshot?.pendingRequests.contains(where: session.isUserOnly) == true
        let waits = "It waits for something that only the user can decide"
        if let reason = selectForUser(session) {
            let ask = isUsersAlone ? "\(waits): ask" : "Ask"
            return "The screen did not move to \(id), because \(reason). \(ask) the user to open it in the app."
        }
        guard isUsersAlone else {
            window?.bringToFront?()
            return "\(id) is on screen now."
        }
        return "\(id) is selected in the window of the app, which did not come forward. "
            + "\(waits): ask the user to go to the app and look at it."
    }

    /// Puts `session` on screen without taking it from the user: it stays as it
    /// is while the user writes, and while the session on it asks something,
    /// since a click meant for one request must not reach another. The window
    /// does not come forward here: for a request that only the user can answer
    /// it never does, as a Return typed in another app would reach the consent
    /// sheet, whose default allows the call.
    ///
    /// - Returns: Why the screen stayed; `nil` once `session` is on it.
    func selectForUser(_ session: ZenWindowSession) -> String? {
        guard let window else { return "the window is closed" }
        let shown = window.shownSession
        guard shown !== session else { return nil }
        guard window.isUserTyping?() != true, ZenWindowSession.nonBlank(shown?.draft) == nil else {
            return "the user is writing"
        }
        guard shown?.pendingRequest == nil else { return "the session on it waits for an answer" }
        window.select(session)
        return nil
    }

    // MARK: - Writing

    private func send(_ arguments: SessionToolArguments) throws -> String {
        let session = try session(in: arguments)
        return try submit(SessionToolPrompt.line(for: arguments.requiredText("text")), to: session)
    }

    /// Sends `line` to `session` and says what became of it.
    func submit(_ line: String, to session: ZenWindowSession) throws -> String {
        let id = id(of: session)
        let submission = session.submitFromLive(line)
        // Throws for a refused prompt, whose session Live does not guide.
        let reply = try SessionToolReply.submitted(
            line,
            to: id,
            as: submission,
            isWaitingForUser: session.pendingRequest != nil,
            isLineOfWork: session.isLineOfWork
        )
        runtime?.live.guide(session)
        return reply
    }

    private func message(_ arguments: SessionToolArguments) async throws -> String {
        let session = try session(in: arguments)
        let text = SharedChatMentionParser.terminalSafeText(try arguments.requiredText("text"))
        let name = try arguments.text("to") ?? "coordinator"
        guard !session.isDrivenFromTelegram else {
            throw SessionToolError(ZenWindowSession.dormantRefusalText)
        }
        let (destination, label) = try SessionToolReply.recipient(
            named: name,
            in: session.mentionSuggestions,
            handles: session.mentionHandles
        )
        let id = id(of: session)
        // Before it suspends: a request that shows meanwhile is news.
        runtime?.live.guide(session)
        let failure = await session.deliver(text, to: destination)
        return try SessionToolReply.messaged(label, of: id, failure: failure)
    }

    private func answer(_ arguments: SessionToolArguments) async throws -> String {
        let session = try session(in: arguments)
        let id = id(of: session)
        let name = try arguments.requiredText("request")
        guard !session.isDrivenFromTelegram else {
            throw SessionToolError(ZenWindowSession.dormantRefusalText)
        }
        let request = try SessionToolReply.request(name, of: id, among: session.snapshot?.pendingRequests ?? [])
        guard !session.isUserOnly(request) else { throw SessionToolError(SessionToolSurface.app.userOnlyText) }
        let answer = try SessionToolAnswer(
            to: request.kind,
            choices: arguments.list("choices"),
            text: arguments.text("text")
        )
        // Before it suspends, as for a message.
        runtime?.live.guide(session)
        let isAnswered = await session.answer(request, with: answer)
        return try SessionToolReply.answered(answer, of: id, isAnswered: isAnswered)
    }

    private func stop(_ arguments: SessionToolArguments) async throws -> String {
        let session = try session(in: arguments)
        let id = id(of: session)
        guard !session.isDrivenFromTelegram else {
            throw SessionToolError(ZenWindowSession.dormantRefusalText)
        }
        let hasSubAgents = session.subAgents.snapshots.contains(where: \.pending)
        let queued = session.queuedLines.count
        runtime?.live.notices.liveStopsTurn(of: session)
        let stop = await session.stopWithoutAsking()
        return SessionToolReply.stopped(
            stop,
            of: id,
            hasSubAgents: hasSubAgents,
            queuedCount: queued,
            surface: .app
        )
    }
}
