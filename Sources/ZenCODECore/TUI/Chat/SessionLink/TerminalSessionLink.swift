//
//  TerminalSessionLink.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The link of the terminal chat to the `zen` that opened it
//  (`--session-link`), and what each `sessions.*` call of that one does here,
//  while the user goes on using the terminal.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Serves the calls of another session on the session the terminal runs now.
///
/// The calls run on ``ChatSessionActor`` beside the panel loop, not through its
/// FIFO: the loop consumes nothing while a menu or the card of `Esc` is open,
/// when a call must still read the session, answer, and stop. Only a prompt goes
/// through the loop's queue.
@ChatSessionActor
final class TerminalSessionLink {
    private weak var chat: TerminalChat?
    /// The panel loop, while it consumes events; `nil` during the startup, whose
    /// questions are the user's.
    private weak var loop: TerminalInteractivePanelLoop?
    /// Kept because releasing it closes the link; `nil` once it is closed.
    private var client: SessionLinkClient?
    /// What the controller is told; `nil` while the link is not open.
    private(set) var news: TerminalSessionNews?
    /// The prompts that came during the startup, for the queue of the loop.
    private var waitingPrompts: [String] = []
    /// The notices of the startup, which would not survive its screen; `nil`
    /// once they are written.
    private var heldNotices: [String]? = []
    /// The other session ended this one, with its `exit` message or a `/exit`
    /// it sent: the panel loop leaves as with a typed one, or as soon as it
    /// starts.
    private(set) var isExitRequested = false

    init(chat: TerminalChat) {
        self.chat = chat
    }

    // MARK: - Lifetime

    /// Accepts the invitation at `path`. A link that fails is only a notice: the
    /// session starts anyway.
    func connect(to path: String) async {
        do {
            let client = try await SessionLinkClient.connect(path: path) { [weak self] call in
                guard let self else { throw CancellationError() }
                return try await serve(call)
            } onExit: { [weak self] in
                Task(name: "ZenCODE.TUI.session-link-exit") { @ChatSessionActor in
                    await self?.exitChat()
                }
            } onDecision: { [weak self] id, answer in
                Task(name: "ZenCODE.TUI.session-link-decision") { @ChatSessionActor in
                    self?.userDidDecide(id, answer)
                }
            }
            self.client = client
            news = chat.map { TerminalSessionNews(chat: $0, client: client) }
            news?.follow()
            // Before the end of the link can hide it.
            await chat?.statusBar.update(isGuided: true)
            Task(name: "ZenCODE.TUI.session-link-end") { [weak self] in
                await client.waitUntilClosed()
                await self?.controllerDidLeave(client)
            }
            await notify("ZenCODE: linked to the session that opened this one, which can work here too.\n")
        } catch {
            await notify("ZenCODE: not linked to the session that opened this one. \(error.localizedDescription)\n")
        }
    }

    /// The startup screen is there: the notices held meanwhile are written.
    func startupDidEnd() async {
        let notices = heldNotices ?? []
        heldNotices = nil
        for notice in notices {
            await chat?.writeSystemMessage(notice)
        }
    }

    /// `loop` is about to consume its events: it takes the prompts that wait for
    /// it, then those that come. A session asked to end ends at once.
    func loopWillConsumeEvents(_ loop: TerminalInteractivePanelLoop) async {
        news?.startupDidEnd()
        while !waitingPrompts.isEmpty {
            // As many as the queue holds, which is empty: none is refused.
            _ = await loop.enqueue(waitingPrompts.removeFirst(), origin: .link)
        }
        self.loop = loop
        if isExitRequested {
            await loop.exitFromLink()
        }
    }

    /// Ends this chat for the other session, at its `exit` message or once its
    /// `/exit` ran. The link stays open until the chat has ended.
    func exitChat() async {
        isExitRequested = true
        waitingPrompts = []
        await loop?.exitFromLink()
    }

    /// Closes the link; nothing happens once it is closed.
    func close() {
        let client = client
        self.client = nil
        loop = nil
        news?.stop()
        news = nil
        client?.close()
    }

    /// Closes the link of a terminal without the panel, whose line-by-line loop
    /// cannot take the prompts of another session.
    func closeWithoutPanel() async {
        guard client != nil else { return }
        close()
        await notify("ZenCODE: unlinked from the session that opened this one, as this terminal is not interactive.\n")
    }

    private func controllerDidLeave(_ client: SessionLinkClient) async {
        // Else this side closed it.
        guard self.client === client else { return }
        self.client = nil
        news?.stop()
        news = nil
        await chat?.statusBar.update(isGuided: false)
        // A session that asked this one to end may leave before it is done.
        guard !isExitRequested else { return }
        let text = "ZenCODE: the session that opened this one is gone. This one goes on by itself."
        guard heldNotices == nil else {
            await notify(text + "\n")
            return
        }
        // A turn may be writing its answer, which the row does not cut.
        await chat?.renderCoordinator.writeSessionNotice(text)
    }

    private func notify(_ text: String) async {
        guard heldNotices == nil else {
            heldNotices?.append(text)
            return
        }
        await chat?.writeSystemMessage(text)
    }

    // MARK: - The user's decisions

    /// The user decided the request `id` in the Telegram chat of the other
    /// session: the question of the terminal closes. Only what they did there
    /// comes this way, never a `sessions.*` call, so it answers what only they
    /// can, also during the startup. One that comes too late is ignored.
    private func userDidDecide(_ id: UUID, _ answer: SessionToolUserAnswer) {
        chat?.currentIncarnation.pendingRequestHost?.resolve(id, answer: answer.requestAnswer)
    }

    // MARK: - Calls

    /// Runs `call` and returns what the model of the other session reads; it
    /// reads the text of a thrown error too.
    private func serve(_ call: SessionLinkCall) async throws -> String {
        guard let chat else { throw CancellationError() }
        let id = call.session
        let arguments = try SessionToolArguments(argumentsJSON: call.arguments.compactString())
        guard let loop else {
            return try serveDuringStartup(call.tool, arguments, id: id, chat: chat)
        }
        switch call.tool {
        case .list:
            return headline(of: chat, id: id, in: loop, snapshot: await snapshot(of: chat))
        case .status:
            return await SessionToolText.status(of: facts(of: chat, id: id, in: loop))
        case .read:
            return try await read(arguments, facts: facts(of: chat, id: id, in: loop))
        case .send:
            return try await send(arguments, to: id, chat: chat, loop: loop)
        case .message:
            return try await message(arguments, to: id, chat: chat)
        case .answer:
            return try answer(arguments, of: id, chat: chat)
        case .stop:
            return try await stop(id, chat: chat, loop: loop)
        case .open, .show:
            throw SessionToolError("\(call.tool.rawValue) does not run in \(id): only the session that guides it runs it.")
        }
    }

    /// The startup may wait for the user: a prompt waits with it, and nothing
    /// else can be done yet.
    private func serveDuringStartup(
        _ tool: SessionTool,
        _ arguments: SessionToolArguments,
        id: String,
        chat: TerminalChat
    ) throws -> String {
        if tool == .send {
            let line = try SessionToolPrompt.line(for: arguments.requiredText("text"), acceptsExit: true)
            guard waitingPrompts.count < ChatPromptQueue<TerminalPromptOrigin>.defaultCapacity else {
                throw SessionToolError(
                    "\(id) did not take the prompt. \(ChatSessionNoticeText.promptQueueFullText(isPromptRunning: false))"
                )
            }
            waitingPrompts.append(line)
            return "\(id) is starting, and may be waiting for the user, in its terminal. "
                + "The prompt starts by itself once it is ready. Do not wait for it."
        }
        let queue = waitingPrompts.isEmpty ? "" : ", prompts in the queue: \(waitingPrompts.count)"
        let text = "\(id): project \(Self.projectLabel(of: chat)), starting\(queue). "
            + "It may be waiting for the user, in its terminal."
        guard [.list, .status].contains(tool) else { throw SessionToolError(text) }
        return text
    }

    private func read(_ arguments: SessionToolArguments, facts: SessionToolFacts) async throws -> String {
        let page = try arguments.page()
        switch try arguments.text("source")?.lowercased() ?? "answer" {
        case "answer": return try await SessionToolText.answer(of: facts, page: page)
        case "chat": return try await SessionToolText.chat(of: facts, page: page)
        default: throw SessionToolError("The argument “source” must be answer or chat.")
        }
    }

    private func send(
        _ arguments: SessionToolArguments,
        to id: String,
        chat: TerminalChat,
        loop: TerminalInteractivePanelLoop
    ) async throws -> String {
        let line = try SessionToolPrompt.line(for: arguments.requiredText("text"), acceptsExit: true)
        let submission = Self.isDrivenFromTelegram(chat)
            ? .refused(Self.dormantRefusalText)
            : await loop.enqueue(line, origin: .link)
        return try SessionToolReply.submitted(
            line,
            to: id,
            as: submission,
            isWaitingForUser: chat.currentIncarnation.reducer?.snapshot.pendingRequests.isEmpty == false,
            isLineOfWork: loop.isLineOfWork
        )
    }

    private func message(_ arguments: SessionToolArguments, to id: String, chat: TerminalChat) async throws -> String {
        let text = SharedChatMentionParser.terminalSafeText(try arguments.requiredText("text"))
        let name = try arguments.text("to") ?? "coordinator"
        try Self.requireTerminalDrives(chat)
        let roster = await chat.sessionRunner.sharedChatMentionRoster(rootSessionID: chat.sessionID)
        let (destination, label) = try SessionToolReply.recipient(
            named: name,
            in: SharedChatMentionParser.suggestions(for: roster.participants, handleMap: roster.handleMap),
            handles: roster.handleMap
        )
        let failure = await chat.deliverSharedChatMentionFromLink(.init(destination: destination, text: text))
        return try SessionToolReply.messaged(label, of: id, failure: failure)
    }

    private func answer(_ arguments: SessionToolArguments, of id: String, chat: TerminalChat) throws -> String {
        let name = try arguments.requiredText("request")
        try Self.requireTerminalDrives(chat)
        let requests = chat.currentIncarnation.pendingRequestHost
        let request = try SessionToolReply.request(
            name,
            of: id,
            among: requests?.reducer.snapshot.pendingRequests ?? []
        )
        guard requests?.userOnlyRequestIDs.contains(request.id) == false else {
            throw SessionToolError(SessionToolSurface.terminal.userOnlyText)
        }
        let answer = try SessionToolAnswer(
            to: request.kind,
            choices: arguments.list("choices"),
            text: arguments.text("text"),
            surface: .terminal
        )
        let isAnswered = requests?.resolve(request.id, forSessionTool: answer.requestAnswer) == true
        if isAnswered {
            // The line that asked goes on only once this call is over.
            news?.controllerDidAnswer()
        }
        return try SessionToolReply.answered(answer, of: id, isAnswered: isAnswered)
    }

    private func stop(_ id: String, chat: TerminalChat, loop: TerminalInteractivePanelLoop) async throws -> String {
        try Self.requireTerminalDrives(chat)
        let hasSubAgents = await snapshot(of: chat)?.subAgents.snapshots.contains(where: \.pending) == true
        let queuedCount = loop.queuedPrompts.count
        news?.controllerStops()
        let stop = await loop.stopFromLink()
        if stop == .nothing {
            news?.controllerStoppedNothing()
        }
        return SessionToolReply.stopped(
            stop,
            of: id,
            hasSubAgents: hasSubAgents,
            queuedCount: queuedCount,
            surface: .terminal
        )
    }

    // MARK: - Telegram

    private static let dormantRefusalText = ChatSlotAdmission.dormantRefusalText
        .trimmingCharacters(in: .newlines)

    private static func isDrivenFromTelegram(_ chat: TerminalChat) -> Bool {
        chat.sessionHost.activeChannel(in: chat.terminalSlotID) == .telegram
    }

    private static func requireTerminalDrives(_ chat: TerminalChat) throws {
        if isDrivenFromTelegram(chat) {
            throw SessionToolError(dormantRefusalText)
        }
    }

    // MARK: - Facts

    private static func projectLabel(of chat: TerminalChat) -> String {
        SessionToolTargets.projectLabel(chat.chatSession.workingDirectory, among: [])
    }

    /// The published state of the session, with its sub-agents as they are now:
    /// the terminal publishes them only around the calls that concern them.
    private func snapshot(of chat: TerminalChat) async -> ChatSessionSnapshot? {
        guard let reducer = chat.currentIncarnation.reducer else { return nil }
        await chat.chatSession.publishSubAgentOverviewIfChanged(presenter: reducer)
        return reducer.snapshot
    }

    /// The line of `sessions.list` for the session.
    private func headline(
        of chat: TerminalChat,
        id: String,
        in loop: TerminalInteractivePanelLoop,
        snapshot: ChatSessionSnapshot?
    ) -> String {
        SessionToolReply.headline(
            id: id,
            project: Self.projectLabel(of: chat),
            title: snapshot?.summary.title,
            agentName: chat.selectedAgent?.displayName,
            modelID: chat.chatSession.statusModel().modelID,
            isWaitingForUser: snapshot?.pendingRequests.isEmpty == false,
            isWorking: Self.isWorking(loop, snapshot: snapshot),
            subAgentCount: snapshot?.subAgents.snapshots.count(where: \.pending) ?? 0,
            queuedCount: loop.queuedPrompts.count,
            isDrivenFromTelegram: Self.isDrivenFromTelegram(chat)
        )
    }

    private func facts(
        of chat: TerminalChat,
        id: String,
        in loop: TerminalInteractivePanelLoop
    ) async -> SessionToolFacts {
        let messages = await chat.sessionRunner.sharedChatTranscriptMessages(rootSessionID: chat.sessionID)
        let participants = await chat.sessionRunner.sharedChatParticipants(rootSessionID: chat.sessionID)
        let snapshot = await snapshot(of: chat)
        return SessionToolFacts(
            id: id,
            headline: headline(of: chat, id: id, in: loop, snapshot: snapshot),
            surface: .terminal,
            isLineRunning: Self.isWorking(loop, snapshot: snapshot),
            queue: loop.queuedPrompts.texts,
            snapshot: snapshot,
            userOnlyRequestIDs: chat.currentIncarnation.pendingRequestHost?.userOnlyRequestIDs ?? [],
            notes: SessionToolFacts.notes(in: snapshot?.log ?? []),
            messages: messages,
            participants: Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) })
        )
    }

    /// Whether the loop has a line or a turn, or a turn runs without it: one of
    /// the live voice, or of Telegram.
    private static func isWorking(_ loop: TerminalInteractivePanelLoop, snapshot: ChatSessionSnapshot?) -> Bool {
        loop.isGenerating || loop.lineInProgress != nil || snapshot?.turn.isGenerating == true
    }
}
