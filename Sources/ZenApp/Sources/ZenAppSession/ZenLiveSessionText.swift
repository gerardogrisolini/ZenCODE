//
//  ZenLiveSessionText.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  What Live reads of a session: its status in short, and the pages of its
//  last answer and of its shared chat. Written off the main actor, since a
//  log may be long.
//

import Foundation
import ToolCore
import ZenCODECore

/// A session at one moment, for ``ZenLiveSessionText``.
struct ZenLiveSessionFacts: Sendable {
    /// The short id of the session.
    let id: String
    /// Its line of `sessions.list`.
    let headline: String
    let isLineRunning: Bool
    let queue: [String]
    /// `nil` until the session it runs now published one.
    let snapshot: ChatSessionSnapshot?
    /// The requests that only the user can answer.
    let userOnlyRequestIDs: Set<UUID>
    let transcript: [ZenTranscriptItem]
    let messages: [AgentSharedChat.Message]
    let participants: [String: AgentSharedChat.Participant]

    @MainActor
    init(_ session: ZenWindowSession, id: String, headline: String) {
        self.id = id
        self.headline = headline
        isLineRunning = session.isLineRunning
        queue = session.queuedLines.map(\.text)
        snapshot = session.snapshot.flatMap { $0.epoch == session.current.epoch ? $0 : nil }
        userOnlyRequestIDs = Set(snapshot?.pendingRequests.filter(session.isUserOnly).map(\.id) ?? [])
        transcript = session.transcript
        messages = session.sharedChat.messages
        participants = session.sharedChatParticipants
    }
}

enum ZenLiveSessionText {
    /// The length of a status, about; its requests come first.
    private static let statusLength = 2_000
    private static let requestsLength = 1_300
    private static let pageLength = 4_000

    // MARK: - Status

    @concurrent
    static func status(of facts: ZenLiveSessionFacts) async -> String {
        var text = facts.headline
        if let requests = requests(facts.snapshot?.pendingRequests ?? [], userOnly: facts.userOnlyRequestIDs) {
            text += "\n\(requests)"
        }
        let sections = [turn(of: facts), activity(of: facts), files(of: facts), tasks(of: facts),
                        subAgents(of: facts), queue(of: facts)]
        var isCut = false
        for section in sections.compactMap(\.self) {
            if text.count + section.count < statusLength {
                text += "\n\(section)"
            } else {
                isCut = true
            }
        }
        return isCut ? "\(text)\nMore is going on than fits here." : text
    }

    /// The requests that wait for an answer, oldest first. Only those that
    /// Live answers have an id: the others are in `userOnly`.
    private static func requests(_ requests: [ChatPendingRequest], userOnly: Set<UUID>) -> String? {
        guard !requests.isEmpty else { return nil }
        var lines = ["Waiting for an answer:"]
        var left = requestsLength
        for (index, request) in requests.enumerated() {
            let line = description(of: request, isUserOnly: userOnly.contains(request.id), length: left)
            guard index == 0 || line.count <= left else {
                lines.append("\(requests.count - index) more requests are waiting behind these.")
                break
            }
            lines.append(line)
            left -= line.count
        }
        return lines.joined(separator: "\n")
    }

    /// A request and its options, in about `length` characters; one that Live
    /// cannot answer has no id and no options, and ends with `userOnly`.
    static func description(
        of request: ChatPendingRequest,
        isUserOnly: Bool,
        length: Int,
        userOnly: String = "Only the user can decide it, in the app: ask the user to look at it there."
    ) -> String {
        let id = shortID(of: request)
        switch request.kind {
        case let .chooseOne(title, _, _) where isUserOnly, let .chooseMany(title, _, _) where isUserOnly,
             let .chooseManyWithFocus(title, _, _, _, _, _):
            return "The menu \(ZenLiveQuote.line(title)) is open. \(userOnly)"
        case let .readLine(prompt) where isUserOnly:
            return "The session asks for words: \(ZenLiveQuote.line(prompt, limit: 300)). \(userOnly)"
        case let .chooseOne(title, items, selectedID):
            let choice = "Request \(id), \(ZenLiveQuote.line(title)): choose one option."
            return "\(choice) \(options(items, selected: Set([selectedID].compactMap(\.self)), length: length))"
        case let .chooseMany(title, items, selectedIDs):
            let choice = "Request \(id), \(ZenLiveQuote.line(title)): choose one or more options."
            return "\(choice) \(options(items, selected: selectedIDs, length: length))"
        case let .readLine(prompt):
            return "Request \(id), answer in words: \(ZenLiveQuote.line(prompt, limit: 600))"
        case let .toolConsent(consent):
            let asker = consent.delegatedAgentName.map { "The sub-agent \(ZenLiveQuote.line($0, limit: 60))" } ?? "The session"
            let action = consent.command.nilIfBlank ?? consent.titleWithoutDelegatedAgent
            return "\(asker) asks permission to use the tool \(ZenLiveQuote.line(consent.toolName)), for this action: "
                + "\(ZenLiveQuote.line(action, limit: 300)). \(userOnly)"
        case .workspaceAccess:
            return "The session asks for access to a folder. \(userOnly)"
        case .pickAttachment, .pickAttachments:
            return "The session asks for a file to attach. \(userOnly)"
        }
    }

    /// The id of a request as the model reads it: the start of the real one.
    static func shortID(of request: ChatPendingRequest) -> String {
        String(request.id.uuidString.lowercased().prefix(8))
    }

    /// The id of an option as the model reads it, without quotes.
    static func optionID(_ item: ChatChoiceItem) -> String {
        String(ZenLiveQuote.line(item.id, limit: 120).dropFirst().dropLast())
    }

    /// The options of a menu with their ids, or with the names alone when that
    /// is too long; the last ones are left out when the names are too long too.
    static func options(_ items: [ChatChoiceItem], selected: Set<String> = [], length: Int = requestsLength) -> String {
        func option(_ item: ChatChoiceItem, withID: Bool) -> String {
            var text = ZenLiveQuote.line(item.title, limit: 60)
            if withID, item.id != item.title {
                text += " (id “\(optionID(item))”)"
            }
            if withID, let detail = item.detail?.nilIfBlank {
                text += ", \(ZenLiveQuote.line(detail, limit: 60))"
            }
            return selected.contains(item.id) ? "\(text), selected now" : text
        }
        let full = items.map { "- \(option($0, withID: true))" }.joined(separator: "\n")
        guard full.count > length else { return "Options:\n\(full)" }
        var names = ""
        for (index, item) in items.enumerated() {
            let name = option(item, withID: false)
            guard names.count + name.count < length else {
                return "Options, to answer by name: \(names) and \(items.count - index) more, which the app shows."
            }
            names += names.isEmpty ? name : "; \(name)"
        }
        return "Options, to answer by name: \(names)."
    }

    /// What the session does now and how its last turn ended.
    private static func turn(of facts: ZenLiveSessionFacts) -> String {
        let turn = facts.snapshot?.turn
        if let turn, turn.isGenerating {
            let writes = turn.liveAssistantText.nilIfBlank != nil
            return writes ? "A turn is running: it is writing its answer." : "A turn is running."
        }
        let ending = switch turn?.outcome?.status {
        case .completed: "The last turn completed."
        case .cancelled: "The last turn was stopped."
        case .failed: "The last turn failed."
        case nil: turn?.turnID == nil ? "No turn has run yet." : "The last turn ended early."
        }
        let lines = facts.isLineRunning ? ["A command is running.", ending] : [ending]
        return (lines + notes(in: facts.transcript).map { "The session then said: \($0)" }).joined(separator: " ")
    }

    /// The last two messages the session showed after its last turn: how it
    /// failed, what a command answered.
    static func notes(in transcript: [ZenTranscriptItem]) -> [String] {
        var notes: [String] = []
        for item in transcript.reversed() {
            guard notes.count < 2 else { break }
            let text: String
            switch item.content {
            case let .local(message, _): text = message
            case let .notice(notice): text = ChatSessionNoticeText.text(for: notice)
            case let .workflowNotice(notice): text = ChatSessionNoticeText.text(for: notice)
            case .userPrompt, .assistantText, .thought, .toolCall: return notes.reversed()
            case .commandLine, .fileArtifacts, .contextCompaction, .fileChangeSummary, .taskGraph: continue
            }
            // Said above already.
            if text != ZenWindowSession.turnCancelledText {
                notes.append(ZenLiveQuote.line(text, limit: 240))
            }
        }
        return notes.reversed()
    }

    /// The last tool calls of the latest turn.
    private static func activity(of facts: ZenLiveSessionFacts) -> String? {
        guard let snapshot = facts.snapshot, let turnID = snapshot.turn.turnID else { return nil }
        var results: [String: DirectAgentToolResult] = [:]
        var calls: [String] = []
        for entry in snapshot.activity.reversed() {
            guard entry.turnID == turnID, calls.count < 4 else { break }
            if case let .toolCallCompleted(call, result) = entry.kind {
                results[call.id] = result
            } else if case let .toolCallStarted(call) = entry.kind {
                let target = ToolCallPresentation.compactTarget(for: call).map { " \(ZenLiveQuote.line($0, limit: 80))" }
                calls.append("- \(ZenLiveQuote.line(call.name))\(target ?? ""), \(outcome(of: call, result: results[call.id]))")
            }
        }
        guard !calls.isEmpty else { return nil }
        return (["Latest tools of the turn:"] + calls.reversed()).joined(separator: "\n")
    }

    private static func outcome(of call: DirectAgentToolCall, result: DirectAgentToolResult?) -> String {
        guard let result else { return "running" }
        if result.isPermissionDenied {
            return "refused"
        }
        return ToolRenderingPolicy.toolResultIsFailure(for: call, result: result) ? "failed" : "done"
    }

    /// The files the latest turn changed: its summary once it ended, until
    /// then what its tools reported.
    private static func files(of facts: ZenLiveSessionFacts) -> String? {
        guard let snapshot = facts.snapshot, let turnID = snapshot.turn.turnID else { return nil }
        var paths: [String] = []
        if let summary = snapshot.fileChanges.turnSummary {
            paths = summary.entries.map(\.path)
        } else {
            for entry in snapshot.fileChanges.artifactHistory where entry.turnID == turnID {
                guard case let .fileArtifacts(turn, _, _) = entry.kind else { continue }
                paths += turn.artifacts.map(\.displayPath)
            }
            var seen: Set<String> = []
            paths = paths.filter { seen.insert($0).inserted }
        }
        guard !paths.isEmpty else { return nil }
        return "Files changed in the turn: \(some(paths, limit: 5))."
    }

    private static func tasks(of facts: ZenLiveSessionFacts) -> String? {
        guard let tasks = facts.snapshot?.taskGraph?.tasks, !tasks.isEmpty else { return nil }
        let labels: [(TaskStatus, String)] = [
            (.inProgress, "running"), (.completed, "completed"), (.awaitingValidation, "awaiting validation"),
            (.pending, "waiting"), (.blocked, "blocked"), (.failed, "failed"), (.cancelled, "cancelled")
        ]
        let counts = labels.compactMap { status, label in
            let count = tasks.count { $0.task.status == status }
            return count == 0 ? nil : "\(count) \(label)"
        }
        let running = TaskPresentation.sorted(tasks).filter { $0.task.status == .inProgress }.map(\.task.title)
        let text = "Tasks: \(counts.joined(separator: ", "))."
        return running.isEmpty ? text : "\(text) Running now: \(some(running, limit: 3))."
    }

    private static func subAgents(of facts: ZenLiveSessionFacts) -> String? {
        let working = facts.snapshot?.subAgents.snapshots.filter(\.pending) ?? []
        guard !working.isEmpty else { return nil }
        let lines = working.prefix(4).map { agent in
            let tool = agent.currentToolIsRunning ? agent.currentToolName : nil
            let activity = [tool, agent.currentToolTarget].compactMap(\.self).joined(separator: " ")
            let doing = tool == nil ? "" : ", running \(ZenLiveQuote.line(activity, limit: 80))"
            return "- \(ZenLiveQuote.line(agent.name, limit: 60))\(doing)"
        }
        let more = working.count > lines.count ? ["- and \(working.count - lines.count) more"] : []
        return (["Sub-agents at work:"] + lines + more).joined(separator: "\n")
    }

    private static func queue(of facts: ZenLiveSessionFacts) -> String? {
        facts.queue.isEmpty ? nil : "Prompts in the queue: \(some(facts.queue, limit: 3))."
    }

    private static func some(_ texts: [String], limit: Int) -> String {
        let shown = texts.prefix(limit).map { ZenLiveQuote.line($0, limit: 80) }.joined(separator: ", ")
        return texts.count > limit ? "\(shown) and \(texts.count - limit) more" : shown
    }

    // MARK: - Pages

    /// A page of the last answer, or of what the running turn wrote so far.
    @concurrent
    static func answer(of facts: ZenLiveSessionFacts, page: Int) async throws -> String {
        let transcript = facts.snapshot?.transcript ?? []
        let turn = facts.snapshot?.turn
        func text(_ entry: ChatTurnEntry) -> String? {
            if case let .assistantText(text) = entry.kind { text } else { nil }
        }
        if let turn, turn.isGenerating {
            let written = transcript.filter { $0.turnID == turn.turnID }.compactMap(text) + [turn.liveAssistantText]
            if let soFar = written.compactMap(\.nilIfBlank).joined(separator: "\n\n").nilIfBlank {
                return try Self.page(page, of: soFar, title: "The turn is still running. What \(facts.id) wrote so far")
            }
        }
        guard let last = transcript.last(where: { text($0) != nil }), let answer = text(last) else {
            throw ZenLiveToolError("\(facts.id) has written no answer yet.")
        }
        var title = "Last answer of \(facts.id)"
        if let turn, let turnID = turn.turnID {
            if turn.isGenerating {
                title = "The running turn has written nothing yet. Answer of \(facts.id) before it"
            } else if last.turnID != turnID {
                title = "The last turn wrote no answer. Answer of \(facts.id) before it"
            } else if turn.outcome?.status != .completed {
                title = "The last turn did not complete. What \(facts.id) wrote in it"
            }
        }
        return try Self.page(page, of: answer, title: title)
    }

    /// A page of the shared chat, the newest message first.
    @concurrent
    static func chat(of facts: ZenLiveSessionFacts, page: Int) async throws -> String {
        guard !facts.messages.isEmpty else {
            throw ZenLiveToolError("The shared chat of \(facts.id) has no messages.")
        }
        let messages = facts.messages.reversed().map { message in
            let route = SharedChatMessageLabel.route(for: message, participantMap: facts.participants)
            return "\(route):\n\(message.text)"
        }
        return try Self.page(
            page,
            of: messages.joined(separator: "\n\n"),
            title: "Shared chat of \(facts.id), newest message first"
        )
    }

    private static func page(_ number: Int, of text: String, title: String) throws -> String {
        let pages = pages(of: text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard pages.indices.contains(number - 1) else {
            throw ZenLiveToolError("There is no page \(number): the text has \(pages.count) in all.")
        }
        let page = pages[number - 1].trimmingCharacters(in: .newlines)
        let next = number < pages.count ? "\nPage \(number + 1) goes on." : ""
        return "\(title), page \(number) of \(pages.count).\n\(ZenLiveQuote.block(page))\(next)"
    }

    /// `text` in pages of ``pageLength`` characters at most. A page ends, in
    /// its second half, after the last paragraph, else after the last line,
    /// sentence, or word, else between two characters.
    private static func pages(of text: String) -> [Substring] {
        let ends: [(Character, Character) -> Bool] = [
            { $0.isNewline && $1.isNewline },
            { $1.isNewline },
            { ".!?".contains($0) && $1.isWhitespace },
            { $1.isWhitespace }
        ]
        var pages: [Substring] = []
        var rest = text[...]
        while let limit = rest.index(rest.startIndex, offsetBy: pageLength, limitedBy: rest.endIndex),
              limit < rest.endIndex {
            let half = rest[rest.index(rest.startIndex, offsetBy: pageLength / 2) ..< limit]
            let end = ends.lazy.compactMap { ends in
                half.indices.dropFirst().last { ends(half[half.index(before: $0)], half[$0]) }
            }.first.map(half.index(after:)) ?? limit
            pages.append(rest[..<end])
            rest = rest[end...]
        }
        return pages + [rest]
    }
}
