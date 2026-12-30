//
//  SessionToolReply.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What the `sessions.*` tools that act on a session answer, and its line of
//  `sessions.list`. The host reads the session and acts on it; nothing here
//  holds state.
//

import Foundation

/// What became of a prompt sent to a session.
public enum SessionToolSubmission: Equatable, Sendable {
    /// It runs now, as the line of the session or beside it.
    case started
    /// It waits in the queue, at this position from 1.
    case queued(position: Int)
    /// It was not taken, for this reason; the session shows nothing of it.
    case refused(String)
}

/// What `sessions.stop` ended.
public enum SessionToolStop: Equatable, Sendable {
    /// The turn, with the sub-agents.
    case turn
    /// The line that ran no turn, with its text when it is a submitted one.
    /// `wasWaiting` for an answer, it is cancelled; else it only starts no turn.
    case line(String?, wasWaiting: Bool)
    case nothing
}

/// The texts of the `sessions.*` tools about one session.
public enum SessionToolReply {
    // MARK: - List

    /// The line of `sessions.list` for a session.
    ///
    /// - Parameters:
    ///   - project: The label of its project (``SessionToolTargets``).
    ///   - isShownOnScreen: Only for a host that shows one session at a time.
    ///   - guidance: Who guides it, or that it guides others, in a few words;
    ///     only for a host whose sessions can be guided by more than one.
    public static func headline(
        id: String,
        project: String,
        title: String?,
        agentName: String?,
        modelID: String?,
        isWaitingForUser: Bool,
        isWorking: Bool,
        subAgentCount: Int,
        queuedCount: Int,
        isDrivenFromTelegram: Bool,
        isShownOnScreen: Bool = false,
        guidance: String? = nil
    ) -> String {
        var parts = ["\(id): project \(project)"]
        parts.append(title.map { "title \(SessionToolQuote.line($0, limit: 80))" } ?? "no title yet")
        parts += [
            agentName.map { "agent \(SessionToolQuote.line($0, limit: 60))" },
            modelID.map { "model \(SessionToolQuote.line($0, limit: 80))" }
        ].compactMap(\.self)
        if isWaitingForUser {
            parts.append("waiting for the user")
        } else {
            parts.append(isWorking ? "working" : "idle")
        }
        if subAgentCount > 0 {
            parts.append("sub-agents at work: \(subAgentCount)")
        }
        if queuedCount > 0 {
            parts.append("prompts in the queue: \(queuedCount)")
        }
        if isDrivenFromTelegram {
            parts.append("driven from Telegram")
        }
        if isShownOnScreen {
            parts.append("shown on screen")
        }
        if let guidance {
            parts.append(guidance)
        }
        return parts.joined(separator: ", ") + "."
    }

    // MARK: - Prompts

    /// Why a plain prompt of another session does not run: it would answer a
    /// question of the Goal or of the Planner that only the user may answer
    /// (``SessionToolNews/isTurnOfController``).
    public static let waitsForUserReplyText = "The session waits for the user's answer to its Goal or Planner, "
        + "so a prompt from another session cannot run now. Ask the user to answer there."

    /// What became of the prompt `line` sent to the session `id`; throws when
    /// the session did not take it.
    ///
    /// - Parameter isLineOfWork: The line that runs is in a turn or about to
    ///   start one.
    public static func submitted(
        _ line: String,
        to id: String,
        as submission: SessionToolSubmission,
        isWaitingForUser: Bool,
        isLineOfWork: Bool
    ) throws -> String {
        if case let .refused(reason) = submission {
            throw SessionToolError("\(id) did not take the prompt. \(reason)")
        }
        if case let .queued(position) = submission {
            let blocker = if isWaitingForUser {
                "\(id) is waiting for the user first: read the request with sessions.status."
            } else if isLineOfWork {
                "It starts when the work before it ends."
            } else {
                "What comes before it may need the user: check with sessions.status."
            }
            return "The prompt is number \(position) in the queue of \(id). \(blocker)"
        }
        if line == SessionToolPrompt.exitCommand {
            return "\(id) is closing. Do not wait for it."
        }
        guard SessionToolPrompt.menuCommands.contains(line) else {
            return "\(id) started on the prompt. Do not wait for it."
        }
        return "\(id) is opening the menu of \(line). Read its request with sessions.status, "
            + "then answer it with sessions.answer, as the user decides."
    }

    // MARK: - Messages

    /// Whom `name` addresses in the shared chat of a session: a mention, with
    /// or without its `@`, or the name of an agent.
    ///
    /// - Parameters:
    ///   - suggestions: The mentions of the room.
    ///   - handles: Their agent handles, each with its participant id.
    /// - Returns: The destination, and its `label` for ``messaged(_:of:failure:)``.
    public static func recipient(
        named name: String,
        in suggestions: [SharedChatMentionParser.Suggestion],
        handles: [String: String]
    ) throws -> (destination: AgentSharedChat.Destination, label: String) {
        let name = name.hasPrefix("@") ? String(name.dropFirst()) : name
        var matches = SessionToolNames.matches(name, in: suggestions) { [$0.handle] }
        if matches.isEmpty {
            matches = SessionToolNames.matches(name, in: suggestions) { suggestion in
                if case let .agent(name) = suggestion.target { [name] } else { [] }
            }
        }
        guard matches.count == 1, let match = matches.first else {
            let candidates = (matches.isEmpty ? suggestions : matches)
                .map { SessionToolQuote.line($0.handle, limit: 60) }
                .joined(separator: ", ")
            let problem = matches.isEmpty ? "is not in the shared chat now" : "names more than one agent"
            throw SessionToolError("\(SessionToolQuote.line(name)) \(problem). It can go to: \(candidates).")
        }
        switch match.target {
        case .coordinator: return (.coordinator, "the coordinator of")
        case .all: return (.all, "everyone in")
        case let .agent(name):
            guard let participantID = handles[match.handle] else {
                throw SessionToolError(SharedChatMentionParser.inactiveAgentMessage)
            }
            return (.direct([participantID]), "the agent \(SessionToolQuote.line(name, limit: 60)) of")
        }
    }

    /// What became of a message to `label` in the session `id`; throws when it
    /// was not delivered, for the reason `failure`.
    public static func messaged(_ label: String, of id: String, failure: String?) throws -> String {
        if let failure {
            throw SessionToolError("The message was not delivered. \(failure)")
        }
        return "The message reached \(label) \(id). "
            + "A reply comes in the shared chat or in the next answer: sessions.read reads both."
    }

    // MARK: - Requests

    /// The request of `requests`, those of the session `id`, that `name` names:
    /// by the id a status writes (``SessionToolText``), or more of it.
    public static func request(
        _ name: String,
        of id: String,
        among requests: [ChatPendingRequest]
    ) throws -> ChatPendingRequest {
        let name = name.lowercased()
        let matches = requests.filter {
            name.count >= 8 && $0.id.uuidString.lowercased().hasPrefix(name)
        }
        guard matches.count == 1, let request = matches.first else {
            throw SessionToolError(
                "No request of \(id) with the id \(SessionToolQuote.line(name, limit: 40)) is waiting: "
                    + "it may be answered already. Call sessions.status for those that wait."
            )
        }
        return request
    }

    /// What became of `answer` to a request of the session `id`; throws when
    /// the request did not take it.
    public static func answered(_ answer: SessionToolAnswer, of id: String, isAnswered: Bool) throws -> String {
        guard isAnswered else {
            throw SessionToolError("The request was already answered or withdrawn, so this answer changed nothing.")
        }
        return "Answered the request of \(id) with \(answer.summary)."
    }

    // MARK: - Stopping

    /// What `stop` ended in the session `id`.
    ///
    /// - Parameters:
    ///   - hasSubAgents: Some sub-agent was at work before the stop.
    ///   - queuedCount: The prompts in the queue before the stop.
    public static func stopped(
        _ stop: SessionToolStop,
        of id: String,
        hasSubAgents: Bool,
        queuedCount: Int,
        surface: SessionToolSurface
    ) -> String {
        let queue = queuedCount == 0 ? "" : " The queue stays, prompts: \(queuedCount)."
        let next = queuedCount == 0 ? "" : "\(queue) The next one starts now."
        let goOn = hasSubAgents ? " Its sub-agents go on." : ""
        switch stop {
        case .turn:
            return "Stopped the turn of \(id)\(hasSubAgents ? " and its sub-agents" : "").\(next)"
        case let .line(text, wasWaiting: true):
            let line = text.map { SessionToolQuote.line($0, limit: 60) } ?? surface.waitingLine
            return "No turn was running in \(id). \(line), which was waiting for an answer, is cancelled.\(goOn)\(next)"
        case let .line(text, wasWaiting: false):
            let line = text.map { SessionToolQuote.line($0, limit: 60) } ?? "What runs there"
            let end = text?.hasPrefix("/") == false
                ? "is cancelled before its turn"
                : "goes on to its end, and starts no turn"
            return "No turn was running in \(id). \(line) \(end).\(goOn)\(queue)"
        case .nothing:
            return "No turn is running in \(id): "
                + (hasSubAgents ? "only its sub-agents work, and they go on." : "there is nothing to stop.")
        }
    }
}
