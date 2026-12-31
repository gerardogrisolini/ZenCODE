//
//  TelegramChannel+GuidedSessions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  A session that guides others while Telegram drives it: its user is not at the
//  computer, so the chat asks what only they can decide in the guided sessions,
//  and the turns that tell the model about those sessions start from here. The
//  slot keeps both (`ChatSessionHost+GuidedSessions.swift`).
//

import Foundation
import ToolCore

/// The requests of the guided sessions, each in a task of its own
/// (``guidedRequestTasks``) that waits its turn with the requests of this
/// session: a permission in the broker's queue, a menu after the one that waits
/// (`TelegramChannel+ChoiceMenus.swift`). The slot keeps a request until the user
/// answers it or it ends elsewhere, so one that the chat did not get is asked
/// again when the route changes, at the next message of the chat, or at the next
/// `/telegram on`.
extension TelegramChannel {
    private enum GuidedRequestOutcome {
        /// The user decided it, or let the time of a permission run out.
        case answered(SessionToolUserAnswer)
        /// The chat did not get it.
        case undeliverable
        /// Its task was cancelled: it ended elsewhere, the route changed, or the
        /// channel no longer drives the slot.
        case withdrawn
    }

    // MARK: - Asking

    /// Asks the requests that the slot keeps and the chat does not ask yet, in
    /// order. Nothing happens while the channel does not drive the slot, or has
    /// no route.
    func askGuidedRequests() {
        guard drivesSlot, readsIngress, activeRouteLease != nil, let host else { return }
        for guided in host.guidedRequests(in: slotID) where guidedRequestTasks[guided.request.id] == nil {
            guidedRequestTasks[guided.request.id] = Task(name: "ZenCODE.Telegram.guided-request") { [weak self] in
                await self?.askGuidedRequest(guided)
            }
        }
    }

    /// The slot no longer keeps the request `requestID`: the chat asks it no more.
    func withdrawGuidedRequest(_ requestID: UUID) {
        guidedRequestTasks[requestID]?.cancel()
    }

    /// Stops asking, and waits until nothing is asked. The slot keeps the
    /// requests.
    func withdrawGuidedRequests() async {
        let tasks = Array(guidedRequestTasks.values)
        for task in tasks {
            task.cancel()
        }
        for task in tasks {
            await task.value
        }
    }

    private func askGuidedRequest(_ guided: ChatGuidedRequest) async {
        let lease = activeRouteLease
        let outcome = await outcome(ofAsking: guided)
        guidedRequestTasks[guided.request.id] = nil
        switch outcome {
        case let .answered(answer):
            guard host?.takeGuidedRequest(guided.request.id, in: slotID) == true else { return }
            await guided.answer(answer)
        case .undeliverable:
            // Only a new route is worth another try now.
            if activeRouteLease != lease {
                askGuidedRequests()
            }
        case .withdrawn:
            // For the new route, when that is why.
            askGuidedRequests()
        }
    }

    private func outcome(ofAsking guided: ChatGuidedRequest) async -> GuidedRequestOutcome {
        switch guided.request.kind {
        case let .toolConsent(toolName, title, kind, command, workingDirectory):
            let consent = AgentToolAuthorizationRequest(
                turnID: nil,
                sessionID: guided.session,
                toolCallID: guided.request.id.uuidString,
                toolName: toolName,
                title: title,
                kind: kind,
                command: command,
                workingDirectory: workingDirectory
            )
            // The guided session remembers an *Always*.
            return switch await permissionOutcome(of: consent, for: guided) {
            case .allowedOnce: .answered(.allowOnce)
            case .allowedAlways: .answered(.allowAlways)
            case .denied, .timedOut: .answered(.deny)
            case .undeliverable: .undeliverable
            case .cancelled: .withdrawn
            }
        case let .workspaceAccess(path, toolTitles):
            let access = Self.workspaceAccessAuthorization(
                ChatWorkspaceAccessRequest(
                    workspaceURL: URL(fileURLWithPath: path, isDirectory: true),
                    toolTitles: toolTitles
                ),
                sessionID: guided.session
            )
            if LocalExecPermissionPolicy.isAlwaysAllowed(access) {
                return .answered(.workspaceAccess(granted: true))
            }
            switch await permissionOutcome(of: access, for: guided) {
            case .allowedOnce:
                return .answered(.workspaceAccess(granted: true))
            case .allowedAlways:
                saveAlwaysAllowed(access)
                return .answered(.workspaceAccess(granted: true))
            case .denied, .timedOut:
                return .answered(.workspaceAccess(granted: false))
            case .undeliverable:
                return .undeliverable
            case .cancelled:
                return .withdrawn
            }
        case let .chooseOne(title, items, selectedID):
            return await menuOutcome(
                of: guided,
                title: title,
                items: items,
                selectedIDs: selectedID.map { [$0] } ?? [],
                isMultipleChoice: false
            )
        case let .chooseMany(title, items, selectedIDs):
            return await menuOutcome(
                of: guided,
                title: title,
                items: items,
                selectedIDs: selectedIDs,
                isMultipleChoice: true
            )
        }
    }

    /// Asks `request` with the broker's card, whose title names the session.
    private func permissionOutcome(
        of request: AgentToolAuthorizationRequest,
        for guided: ChatGuidedRequest
    ) async -> TerminalTelegramPermissionOutcome {
        guard let lease = activeRouteLease else { return .undeliverable }
        return await permissionBroker.authorize(
            request.withTitle("\(guided.name) \(request.title)"),
            lease: lease,
            whenWithdrawn: { [weak self] in await self?.tellThatRequestEnded(guided) },
            sendMessage: { [weak self] message in await self?.sendPlainText(message, on: lease) ?? false }
        )
    }

    /// Asks a menu whose title names the session.
    private func menuOutcome(
        of guided: ChatGuidedRequest,
        title: String,
        items: [ChatChoiceItem],
        selectedIDs: Set<String>,
        isMultipleChoice: Bool
    ) async -> GuidedRequestOutcome {
        let outcome = await askChoice(
            title: "\(guided.name) \(title)",
            items: items,
            selectedIDs: selectedIDs,
            isMultipleChoice: isMultipleChoice,
            whenWithdrawn: { [weak self] in await self?.tellThatRequestEnded(guided) }
        )
        switch outcome {
        case let .chosen(ids) where isMultipleChoice: return .answered(.choices(ids: Set(ids)))
        case let .chosen(ids): return .answered(ids.first.map { .choice(id: $0) } ?? .cancelled)
        case .cancelled: return .answered(.cancelled)
        case .undeliverable: return .undeliverable
        case .withdrawn: return .withdrawn
        }
    }

    /// Tells the chat, which shows the request of `guided`, that it waits no
    /// more; nothing when the slot still keeps it, as it is asked again.
    private func tellThatRequestEnded(_ guided: ChatGuidedRequest) async {
        guard host?.holdsGuidedRequest(guided.request.id, in: slotID) != true,
              let lease = activeRouteLease else { return }
        _ = await sendPlainText("\(guided.name) no longer waits for your answer here.", on: lease)
    }

    /// Sends `text` as it is, in as many messages as it needs, outside the turn
    /// in progress, whose reporter may end before the text is sent. Markdown
    /// would drop characters of a command, and the brackets of a name.
    private func sendPlainText(_ text: String, on lease: TerminalTelegramRouteLease) async -> Bool {
        let pieces = TerminalTelegramAPIClient.messageTextPieces(text)
        for piece in pieces {
            guard await sendSharedChatCard(piece, to: lease.key.chatID, lease: lease) != nil else { return false }
        }
        return !pieces.isEmpty
    }

    /// The route of the link came, went, or changed: what was asked on the one
    /// before is asked on the new one.
    func guidedSessionsRouteDidChange() {
        for task in guidedRequestTasks.values {
            task.cancel()
        }
        askGuidedRequests()
        startNoticeTurnIfFree()
    }

    // MARK: - Notices

    /// The source of the notices has some to tell; nothing happens while the
    /// channel does not drive the slot.
    func noticesAreReady() {
        guard drivesSlot else { return }
        mayHaveNotices = true
        startNoticeTurnIfFree()
    }

    /// Starts the turn that tells the notices, a hidden one on the link's route
    /// as the turns of the shared chat, once the channel is free: called
    /// wherever it may have become so. A permission that waits in the chat does
    /// not hold it back; a question that takes the next message or a tap does.
    ///
    /// An attempt that starts no turn is not such a moment, and the source is
    /// asked once for each time it had something to tell
    /// (``mayHaveNotices``): nothing is tried over and over.
    func startNoticeTurnIfFree() {
        guard mayHaveNotices, drivesSlot, readsIngress,
              activeTurnTask == nil, !isSessionGenerating, promptQueue.isEmpty, finishingTurnCount == 0,
              !isQuestionWaiting,
              let lease = activeRouteLease,
              let source = host?.noticeSource(in: slotID) else { return }
        activeTurnTask = Task(name: "ZenCODE.Telegram.notice-turn") { [weak self] in
            guard let self else { return }
            await synchronizeSharedChatConsumerBusyState()
            let didAttempt = await tellNotices(of: source, on: lease)
            await turnTaskDidEnd(mayTellNotices: didAttempt)
        }
    }

    /// Whether the next message of the chat, or a tap, answers a question.
    private var isQuestionWaiting: Bool {
        pendingLineReader != nil || pendingAttachmentReader != nil || choiceMenuTurns.isTaken
    }

    /// Runs the turn that tells the notices of `source`, if there are any now.
    /// `false` when they still wait for the channel to be free.
    private func tellNotices(of source: SessionToolNoticeSource, on lease: TerminalTelegramRouteLease) async -> Bool {
        guard await validateLease(lease),
              await controller?.awaitsReply() == false,
              !isQuestionWaiting, !Task.isCancelled else { return false }
        // From here on a new signal is for another turn.
        mayHaveNotices = false
        guard let prompt = await source.begin() else { return true }
        let outcome = await runNoticeTurn(prompt, on: lease)
        if outcome == .notStarted {
            mayHaveNotices = true
        }
        await source.end(outcome)
        return outcome != .notStarted
    }

    private func runNoticeTurn(
        _ prompt: String,
        on lease: TerminalTelegramRouteLease
    ) async -> SessionToolNoticeSource.Outcome {
        guard let host, let controller, drivesSlot else { return .notStarted }
        nextTurnLease = lease
        defer { nextTurnLease = nil }
        do {
            try await host.runTelegramTurn(in: slotID, prompt: prompt, isUserVisible: false)
            return .told
        } catch let failure as ChatTurnFailure {
            return failure.isCancellation || controller.didAnswerLastPrompt ? .told : .failed
        } catch {
            // Refused before it ran.
            return .notStarted
        }
    }
}
