//
//  ZenSessionGuide.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  A session of the window as the guide of the others: who it guides, and what
//  each call of its `sessions.*` tools does. Opening a session is in
//  `ZenSessionGuide+Opening.swift`, what this one is told of those it guides
//  in `ZenSessionGuide+Notices.swift`, and what it hands to Telegram in
//  `ZenSessionGuide+Telegram.swift`.
//

import Foundation
import ZenCODECore

/// Runs the calls of the `sessions.*` tools of one session
/// (``ZenWindowSession/guide``) on the other sessions of the window. Every call
/// answers soon: none waits for a turn to end.
///
/// The session guides those it opens and those it writes to
/// (``ZenWindowSession/guidedBy``), until either closes or this one loses the
/// tools; a new or loaded session on either side changes nothing. A session has
/// one guide, and one that is guided guides no other, so what the guides are
/// told can never go round in a circle.
@MainActor
final class ZenSessionGuide {
    /// The session that guides, set once it exists.
    weak var session: ZenWindowSession?
    weak let runtime: ZenAppRuntime?
    /// The number of each session, given when a call first sees it and never
    /// used for another one.
    private var numbers: [UUID: Int] = [:]
    /// The sessions this one guides, by their ``ZenWindowSession/id``.
    var guided: [UUID: ZenGuidedSession] = [:]
    /// The sessions this one opened, which the user's `/exit` asks about; kept
    /// when it stops guiding them.
    private var openedIDs: Set<UUID> = []
    /// The openings that go on, and those that failed once their call was
    /// answered, until something tells it.
    var openings: [Opening] = []

    /// What the model is told of the guided sessions.
    var notices = SessionToolNotices()
    /// Something came that starts a turn, and no turn tells it yet.
    var hasNews = false
    /// The turn that tells the notices, of the window or of Telegram, from its
    /// prompt to its end: one at a time.
    var telling: Telling?
    /// Runs while ``hasNews``, and during the turn of the window that tells it.
    var delivery: Task<Void, Never>?
    /// Waits to tell the slot that there is news (``announceNews()``).
    var announcement: Task<Void, Never>?
    /// The last step asked of the slot of the session (``onSlot(_:)``).
    var lastSlotStep: Task<Void, Never>?

    init(runtime: ZenAppRuntime) {
        self.runtime = runtime
    }

    /// What the runner of the session is built with. It holds the guide weakly:
    /// the session keeps it.
    var host: SessionToolHost {
        SessionToolHost(surface: .app, instructions: SessionToolSurface.app.instructions) { [weak self] call in
            guard let self else { throw Self.closed }
            return try await run(call)
        }
    }

    // MARK: - Calls

    /// The answer to a call that outlives its session.
    nonisolated static let closed = SessionToolError("This session is closed, so nothing was done.")
    /// The answer once the user turned the tools off.
    static let toolsOff = SessionToolError("The Sessions tools are off in this session now, so nothing was done.")

    /// Runs `call` and returns what the model reads; it reads the text of a
    /// thrown error too.
    func run(_ call: SessionToolCall) async throws -> String {
        guard let session, !session.isClosed else { throw Self.closed }
        guard await session.refreshSessionTools() else { throw Self.toolsOff }
        let arguments = call.arguments
        return switch call.tool {
        case .list: list()
        case .open: try await open(arguments)
        case .send: try send(arguments)
        case .message: try await message(arguments)
        case .status: await SessionToolText.status(of: facts(of: try target(in: arguments)))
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

    /// The open sessions of the window but this one.
    private var others: [ZenWindowSession] {
        window?.sessions.filter { !$0.isClosed && $0 !== session } ?? []
    }

    /// Those this one opened that are still open.
    var openedSessions: [ZenWindowSession] {
        others.filter { openedIDs.contains($0.id) }
    }

    /// The openings that go on: their sessions are not in the window yet.
    var pendingOpenings: [Opening] {
        openings.filter { $0.result == nil }
    }

    /// The user chose to close the sessions this one opened: those still
    /// opening close as soon as they open.
    func discardPendingOpenings() {
        for opening in pendingOpenings {
            opening.isUnwanted = true
        }
    }

    /// The short id of `session`, such as `s1`.
    func id(of session: ZenWindowSession) -> String {
        let number = numbers[session.id] ?? numbers.count + 1
        numbers[session.id] = number
        return "s\(number)"
    }

    /// The session that a call names.
    private func target(in arguments: SessionToolArguments) throws -> ZenWindowSession {
        let name = try arguments.requiredText("session")
        // Only an id that a call gave already: a guessed one names nothing.
        guard let session = others.first(where: { numbers[$0.id] != nil && id(of: $0) == name.lowercased() }) else {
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
            isShownOnScreen: session === window?.selectedSession,
            guidance: guidance(of: session)
        )
    }

    private func guidance(of session: ZenWindowSession) -> String? {
        if let guide = session.guidedBy {
            return guide === self ? "guided by you" : "guided by another session"
        }
        return session.guide.isGuiding ? "guides other sessions" : nil
    }

    private func facts(of session: ZenWindowSession) -> SessionToolFacts {
        SessionToolFacts(session, id: id(of: session), headline: headline(of: session))
    }

    // MARK: - Guiding

    /// Whether the session guides others, or is opening one that it will guide.
    var isGuiding: Bool {
        !guided.isEmpty || !pendingOpenings.isEmpty
    }

    /// Throws when another session guides this one, which then guides none.
    func requireOwnLead() throws {
        guard session?.guidedBy == nil else {
            throw SessionToolError(
                "Another session guides this one, so this one cannot guide any. It can once that session closes, "
                    + "or the user turns Sessions off in the /tools of that one."
            )
        }
    }

    /// Throws when this session cannot guide `session`. Nothing may suspend from
    /// here to ``guide(_:isNew:)``, or another session could come between them.
    func requireGuidable(_ session: ZenWindowSession) throws {
        try requireOwnLead()
        guard session.guidedBy == nil || session.guidedBy === self else {
            throw SessionToolError(
                "\(id(of: session)) is guided by another session, so you cannot work in it. Tell the user, who can "
                    + "close that session or turn Sessions off in its /tools."
            )
        }
        guard !session.guide.isGuiding else {
            throw SessionToolError("\(id(of: session)) guides other sessions, so it cannot be guided.")
        }
    }

    /// This session guides `session` from now on; `isNew` for one it has just
    /// opened, of which what happened already is news too.
    func guide(_ session: ZenWindowSession, isNew: Bool = false) {
        if isNew {
            openedIDs.insert(session.id)
        }
        guard guided[session.id] == nil else { return }
        guided[session.id] = ZenGuidedSession(session, isNew: isNew)
        session.guidedBy = self
        if isNew, let snapshot = session.snapshot {
            sessionDidChange(session, to: snapshot)
        }
    }

    /// This session closes, or lost the tools: it guides no other, and is told
    /// nothing more.
    func release() {
        for guided in guided.values {
            guided.session.guideDidLeave()
        }
        guided = [:]
        openings.removeAll { $0.result != nil }
        notices = SessionToolNotices()
        hasNews = false
        telling = telling.map { _ in .released }
        delivery?.cancel()
        delivery = nil
        announcement?.cancel()
        announcement = nil
        onSlot { $0.removeGuidedRequests(in: $1) }
    }

    // MARK: - Reading

    private func list() -> String {
        let others = others
        var lines = others.isEmpty ? ["No other session is open."] : ["Open sessions, beside this one:"]
        lines += others.map(headline(of:))
        lines += takeOpeningNews()
        let projects = projects.map(projectLabel)
        lines.append(projects.isEmpty ? "No project is known." : "Known projects: \(projects.joined(separator: ", ")).")
        return lines.joined(separator: "\n")
    }

    private func read(_ arguments: SessionToolArguments) async throws -> String {
        let facts = facts(of: try target(in: arguments))
        let page = try arguments.page()
        switch try arguments.text("source")?.lowercased() ?? "answer" {
        case "answer": return try await SessionToolText.answer(of: facts, page: page)
        case "chat": return try await SessionToolText.chat(of: facts, page: page)
        default: throw SessionToolError("The argument “source” must be answer or chat.")
        }
    }

    /// Shows the session when the screen can move to it (``selectForUser(_:)``),
    /// and brings the window forward, but not for a session that waits for
    /// something only the user can decide.
    private func show(_ arguments: SessionToolArguments) throws -> String {
        let session = try target(in: arguments)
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
    private func selectForUser(_ session: ZenWindowSession) -> String? {
        guard let window else { return "the window is closed" }
        let shown = window.selectedSession
        guard shown !== session else { return nil }
        guard window.isUserTyping?() != true, ZenWindowSession.nonBlank(shown?.draft) == nil else {
            return "the user is writing"
        }
        guard shown?.pendingRequest == nil, shown?.closeQuestion == nil else {
            return "the session on it waits for an answer"
        }
        window.select(session)
        return nil
    }

    // MARK: - Writing

    private func send(_ arguments: SessionToolArguments) throws -> String {
        let session = try target(in: arguments)
        // Also `/exit`, which closes that session.
        return try submit(SessionToolPrompt.line(for: arguments.requiredText("text"), acceptsExit: true), to: session)
    }

    /// Sends `line` to `session` and says what became of it. A session that
    /// refuses it is not guided for that.
    func submit(_ line: String, to session: ZenWindowSession) throws -> String {
        try requireGuidable(session)
        let submission = session.submit(line, origin: .guide)
        let reply = try SessionToolReply.submitted(
            line,
            to: id(of: session),
            as: submission,
            isWaitingForUser: session.pendingRequest != nil,
            isLineOfWork: session.isLineOfWork
        )
        // Before the line does anything: it runs in a task of its own.
        guide(session)
        return reply
    }

    private func message(_ arguments: SessionToolArguments) async throws -> String {
        let session = try target(in: arguments)
        let text = SharedChatMentionParser.terminalSafeText(try arguments.requiredText("text"))
        let name = try arguments.text("to") ?? "coordinator"
        try requireGuidable(session)
        try Self.requireAppDrives(session)
        let (destination, label) = try SessionToolReply.recipient(
            named: name,
            in: session.mentionSuggestions,
            handles: session.mentionHandles
        )
        // Before it suspends: a request that shows meanwhile is news.
        guide(session)
        await refresh(session)
        let messageID = UUID()
        guided[session.id]?.news.controllerWrites(messageID)
        let failure = await session.deliver(text, to: destination, messageID: messageID)
        return try SessionToolReply.messaged(label, of: id(of: session), failure: failure)
    }

    private func answer(_ arguments: SessionToolArguments) async throws -> String {
        let session = try target(in: arguments)
        let id = id(of: session)
        let name = try arguments.requiredText("request")
        try requireGuidable(session)
        try Self.requireAppDrives(session)
        let request = try SessionToolReply.request(name, of: id, among: session.snapshot?.pendingRequests ?? [])
        guard !session.isUserOnly(request) else { throw SessionToolError(SessionToolSurface.app.userOnlyText) }
        let answer = try SessionToolAnswer(
            to: request.kind,
            choices: arguments.list("choices"),
            text: arguments.text("text")
        )
        guide(session)
        // Before it suspends too: the line that asked may end first.
        guided[session.id]?.news.controllerDidAnswer()
        let isAnswered = await session.answer(request, with: answer)
        if !isAnswered {
            guided[session.id]?.news.controllerAnsweredNothing()
        }
        return try SessionToolReply.answered(answer, of: id, isAnswered: isAnswered)
    }

    /// Stops the session, which is not guided for that alone.
    private func stop(_ arguments: SessionToolArguments) async throws -> String {
        let session = try target(in: arguments)
        try requireGuidable(session)
        try Self.requireAppDrives(session)
        let hasSubAgents = session.subAgents.snapshots.contains(where: \.pending)
        let queued = session.queuedLines.count
        guided[session.id]?.news.controllerStops()
        let stop = await session.stopWithoutAsking()
        if stop == .nothing {
            guided[session.id]?.news.controllerStoppedNothing()
        }
        return SessionToolReply.stopped(
            stop,
            of: id(of: session),
            hasSubAgents: hasSubAgents,
            queuedCount: queued,
            surface: .app
        )
    }

    private static func requireAppDrives(_ session: ZenWindowSession) throws {
        guard !session.isDrivenFromTelegram else {
            throw SessionToolError(ZenWindowSession.dormantRefusalText)
        }
    }
}
