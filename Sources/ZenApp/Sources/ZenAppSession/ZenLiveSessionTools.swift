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

    /// The slash commands a prompt may be: those that start a turn, and those
    /// that open a menu.
    private static let commands = workCommands + menuCommands
    static let workCommands = ["/plan", "/goal", "/review"]
    static let menuCommands = ["/models", "/think"]

    nonisolated init() {}

    /// The answer to a call that outlives Live.
    static let notRunning = ZenLiveToolError("Live does not run any more, so nothing was done.")

    func run(_ call: ZenLiveToolCall) async -> ZenLiveToolResult {
        do {
            guard runtime?.live.session != nil else { throw Self.notRunning }
            let arguments = try ZenLiveToolArguments(call.arguments)
            let text = switch call.tool {
            case .list: list()
            case .open: try await open(arguments)
            case .send: try send(arguments)
            case .message: try await message(arguments)
            case .status: await ZenLiveSessionText.status(of: facts(of: try session(in: arguments)))
            case .read: try await read(arguments)
            case .answer: try await answer(arguments)
            case .stop: try await stop(arguments)
            case .show: try show(arguments)
            }
            return ZenLiveToolResult(text: text, isError: false)
        } catch {
            return ZenLiveToolResult(text: error.localizedDescription, isError: true)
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

    private func session(in arguments: ZenLiveToolArguments) throws -> ZenWindowSession {
        let name = try arguments.requiredText("session")
        // Only an id that a call gave already: a guessed one names nothing.
        guard let session = sessions.first(where: { numbers[$0.id] != nil && id(of: $0) == name.lowercased() }) else {
            throw ZenLiveToolError(
                "No open session has the id \(ZenLiveQuote.line(name)). Call sessions.list for the open ones."
            )
        }
        return session
    }

    /// What the list says of `session`, after its id.
    func headline(of session: ZenWindowSession) -> String {
        let status = session.status
        var parts = ["\(id(of: session)): project \(projectLabel(session.workspace))"]
        parts.append(session.sessionTitle.map { "title \(ZenLiveQuote.line($0, limit: 80))" } ?? "no title yet")
        parts += [
            status.agentName.map { "agent \(ZenLiveQuote.line($0, limit: 60))" },
            status.modelID.map { "model \(ZenLiveQuote.line($0, limit: 80))" }
        ].compactMap(\.self)
        if session.pendingRequest != nil {
            parts.append("waiting for the user")
        } else {
            parts.append(session.isLineRunning ? "working" : "idle")
        }
        let subAgents = session.subAgents.snapshots.count(where: \.pending)
        if subAgents > 0 {
            parts.append("sub-agents at work: \(subAgents)")
        }
        if !session.queuedLines.isEmpty {
            parts.append("prompts in the queue: \(session.queuedLines.count)")
        }
        if session.isDrivenFromTelegram {
            parts.append("driven from Telegram")
        }
        if session === window?.shownSession {
            parts.append("shown on screen")
        }
        return parts.joined(separator: ", ") + "."
    }

    private func facts(of session: ZenWindowSession) -> ZenLiveSessionFacts {
        ZenLiveSessionFacts(session, id: id(of: session), headline: headline(of: session))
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

    private func read(_ arguments: ZenLiveToolArguments) async throws -> String {
        let facts = facts(of: try session(in: arguments))
        let page = try arguments.page()
        switch try arguments.text("source")?.lowercased() ?? "answer" {
        case "answer": return try await ZenLiveSessionText.answer(of: facts, page: page)
        case "chat": return try await ZenLiveSessionText.chat(of: facts, page: page)
        default: throw ZenLiveToolError("The argument “source” must be answer or chat.")
        }
    }

    /// Shows `session` when the screen can move to it (``selectForUser(_:)``),
    /// and brings the window forward, but not for a session that waits for
    /// something only the user can decide.
    private func show(_ arguments: ZenLiveToolArguments) throws -> String {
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

    /// The line a prompt runs as; throws for a slash command that is not one
    /// of ``commands``, and for a `/plan` that removes plans, which only the
    /// user may run.
    static func line(for prompt: String) throws -> String {
        guard prompt.hasPrefix("/") else { return prompt }
        let command = ZenLineRoute.commandToken(of: prompt)
        guard commands.contains(command) else {
            throw ZenLiveToolError(
                "The command \(ZenLiveQuote.line(command, limit: 40)) is not accepted here. "
                    + "The only ones are \(commands.joined(separator: ", "))."
            )
        }
        guard !menuCommands.contains(command) || prompt == command else {
            throw ZenLiveToolError("\(command) takes no arguments: it opens a menu.")
        }
        if command == "/plan", let action = planRemoval(in: prompt.dropFirst(command.count)) {
            throw ZenLiveToolError(
                "The command \(ZenLiveQuote.line("/plan \(action)")) is not accepted here: "
                    + "only the user can run it, in the session."
            )
        }
        return prompt
    }

    /// The action of `/plan` that removes plans, when `arguments` ask for one:
    /// `delete`, with or without more text, or a bare `clear`; `nil` for
    /// anything else, such as the goal “clear up the parser”. The case does not
    /// count, nor do more spaces and line breaks. The parser of the commands is
    /// not visible here: the text is trimmed as it trims it, which also drops
    /// what `isWhitespace` does not count, such as a zero-width space.
    private static func planRemoval(in arguments: Substring) -> String? {
        let arguments = arguments.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if arguments.split(whereSeparator: \.isWhitespace).first == "delete" {
            return "delete"
        }
        return arguments == "clear" ? "clear" : nil
    }

    private func send(_ arguments: ZenLiveToolArguments) throws -> String {
        let session = try session(in: arguments)
        return try submit(Self.line(for: arguments.requiredText("text")), to: session)
    }

    /// Sends `line` to `session` and says what became of it.
    func submit(_ line: String, to session: ZenWindowSession) throws -> String {
        let id = id(of: session)
        let submission = session.submitFromLive(line)
        if case let .refused(reason) = submission {
            throw ZenLiveToolError("\(id) did not take the prompt. \(reason)")
        }
        runtime?.live.guide(session)
        if case let .queued(position) = submission {
            let blocker = if session.pendingRequest != nil {
                "\(id) is waiting for the user first: read the request with sessions.status."
            } else if session.isLineOfWork {
                "It starts when the work before it ends."
            } else {
                "What comes before it may need the user: check with sessions.status."
            }
            return "The prompt is number \(position) in the queue of \(id). \(blocker)"
        }
        guard Self.menuCommands.contains(line) else {
            return "\(id) started on the prompt. Do not wait for it."
        }
        return "\(id) is opening the menu of \(line). Read its request with sessions.status, "
            + "then answer it with sessions.answer, as the user decides."
    }

    private func message(_ arguments: ZenLiveToolArguments) async throws -> String {
        let session = try session(in: arguments)
        let text = SharedChatMentionParser.terminalSafeText(try arguments.requiredText("text"))
        let name = try arguments.text("to") ?? "coordinator"
        guard !session.isDrivenFromTelegram else {
            throw ZenLiveToolError(ZenWindowSession.dormantRefusalText)
        }
        let (destination, label) = try recipient(named: name, in: session)
        let id = id(of: session)
        // Before it suspends: a request that shows meanwhile is news.
        runtime?.live.guide(session)
        if let failure = await session.deliver(text, to: destination) {
            throw ZenLiveToolError("The message was not delivered. \(failure)")
        }
        return "The message reached \(label) \(id). "
            + "A reply comes in the shared chat or in the next answer: sessions.read reads both."
    }

    /// Whom `name` addresses in the shared chat of `session`: a mention, with
    /// or without its `@`, or the name of an agent.
    private func recipient(
        named name: String,
        in session: ZenWindowSession
    ) throws -> (AgentSharedChat.Destination, label: String) {
        let name = name.hasPrefix("@") ? String(name.dropFirst()) : name
        let suggestions = session.mentionSuggestions
        var matches = ZenLiveNames.matches(name, in: suggestions) { [$0.handle] }
        if matches.isEmpty {
            matches = ZenLiveNames.matches(name, in: suggestions) { suggestion in
                if case let .agent(name) = suggestion.target { [name] } else { [] }
            }
        }
        guard matches.count == 1, let match = matches.first else {
            let candidates = (matches.isEmpty ? suggestions : matches)
                .map { ZenLiveQuote.line($0.handle, limit: 60) }
                .joined(separator: ", ")
            let problem = matches.isEmpty ? "is not in the shared chat now" : "names more than one agent"
            throw ZenLiveToolError("\(ZenLiveQuote.line(name)) \(problem). It can go to: \(candidates).")
        }
        switch match.target {
        case .coordinator: return (.coordinator, "the coordinator of")
        case .all: return (.all, "everyone in")
        case let .agent(name):
            guard let participantID = session.mentionHandles[match.handle] else {
                throw ZenLiveToolError(SharedChatMentionParser.inactiveAgentMessage)
            }
            return (.direct([participantID]), "the agent \(ZenLiveQuote.line(name, limit: 60)) of")
        }
    }

    private func answer(_ arguments: ZenLiveToolArguments) async throws -> String {
        let session = try session(in: arguments)
        let id = id(of: session)
        let name = try arguments.requiredText("request").lowercased()
        guard !session.isDrivenFromTelegram else {
            throw ZenLiveToolError(ZenWindowSession.dormantRefusalText)
        }
        // The id as the model reads it (``ZenLiveSessionText/shortID(of:)``), or
        // more of it.
        let matches = session.snapshot?.pendingRequests.filter {
            name.count >= 8 && $0.id.uuidString.lowercased().hasPrefix(name)
        } ?? []
        guard matches.count == 1, let request = matches.first else {
            throw ZenLiveToolError(
                "No request of \(id) with the id \(ZenLiveQuote.line(name, limit: 40)) is waiting: "
                    + "it may be answered already. Call sessions.status for those that wait."
            )
        }
        guard !session.isUserOnly(request) else { throw ZenLiveToolError(ZenLiveAnswer.userOnlyText) }
        let answer = try ZenLiveAnswer(
            to: request.kind,
            choices: arguments.list("choices"),
            text: arguments.text("text")
        )
        // Before it suspends, as for a message.
        runtime?.live.guide(session)
        guard await session.answer(request, with: answer) else {
            throw ZenLiveToolError("The request was already answered or withdrawn, so this answer changed nothing.")
        }
        return "Answered the request of \(id) with \(answer.summary)."
    }

    private func stop(_ arguments: ZenLiveToolArguments) async throws -> String {
        let session = try session(in: arguments)
        let id = id(of: session)
        guard !session.isDrivenFromTelegram else {
            throw ZenLiveToolError(ZenWindowSession.dormantRefusalText)
        }
        let hasSubAgents = session.subAgents.snapshots.contains(where: \.pending)
        let queued = session.queuedLines.count
        let queue = queued == 0 ? "" : " The queue stays, prompts: \(queued)."
        let next = queued == 0 ? "" : "\(queue) The next one starts now."
        let goOn = hasSubAgents ? " Its sub-agents go on." : ""
        runtime?.live.notices.liveStopsTurn(of: session)
        switch await session.stopWithoutAsking() {
        case .turn:
            return "Stopped the turn of \(id)\(hasSubAgents ? " and its sub-agents" : "").\(next)"
        case let .line(text, wasWaiting: true):
            let line = text.map { ZenLiveQuote.line($0, limit: 60) } ?? "What the app was asking there"
            return "No turn was running in \(id). \(line), which was waiting for an answer, is cancelled.\(goOn)\(next)"
        case let .line(text, wasWaiting: false):
            let line = text.map { ZenLiveQuote.line($0, limit: 60) } ?? "What runs there"
            let end = text?.hasPrefix("/") == false ? "is cancelled before its turn" : "goes on to its end, and starts no turn"
            return "No turn was running in \(id). \(line) \(end).\(goOn)\(queue)"
        case .nothing:
            return "No turn is running in \(id): "
                + (hasSubAgents ? "only its sub-agents work, and they go on." : "there is nothing to stop.")
        }
    }
}
