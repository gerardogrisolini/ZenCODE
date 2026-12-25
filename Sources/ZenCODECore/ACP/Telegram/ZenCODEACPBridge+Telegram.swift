//
//  ZenCODEACPBridge+Telegram.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/11/26.
//

import Foundation
import Synchronization
import ToolCore
import ZenCODERuntime

/// The channel hooks of every slot an ACP bridge opens: the composition and
/// the environment of the turns the slot's Telegram channel runs
/// (``ChatSessionChannelHooks/turnSessionConfiguration(for:controller:)``,
/// ``ChatSessionChannelHooks/runTurnFromAnotherChannel(controller:_:)``),
/// which are those of the editor's own prompts, so a prompt from the linked
/// chat runs with the session's configuration (its system prompt, the history
/// the client gave it, its grant) plus the tools of the turn's purpose, with
/// the agent's skills selected and with the text file system the client
/// serves and the workspace roots it added (``SessionWorkspaceRoots``), as a
/// prompt typed in the editor does: a file the turn writes goes to the
/// editor's buffer, not past it to the disk. Once the turn ran, however
/// it ended, the session's conversation is saved, as the editor's turns save
/// theirs (``ZenCODEACPBridge/saveSessionHistoryAfterTurn(of:)``). An ACP v2
/// editor sees such a turn as foreground work of the session: `running` while
/// it runs, then `idle` with the reason it ended for. It takes its place before
/// it is composed, so it starts from what the turn before it left.
///
/// One object serves every slot of the bridge: it finds the session by the
/// controller it is asked for, which is the live incarnation's. The bridge
/// owns it and binds itself once it exists (``bind(to:)``); it holds the
/// bridge weakly. A controller the bridge no longer runs (its session closed,
/// or the bridge shut down, while the turn was reserved or composed) is
/// refused with ``ACPTelegramTurnRefusal/sessionNotRunning``: without the
/// session's configuration and environment the turn would run without the
/// editor's grant, the client's file system, and the agent's skills, so it
/// does not run at all.
///
/// ACP's editor turns never move to Telegram: `/telegram on` is itself a
/// `session/prompt`, which holds the slot's reservation, and the editor's
/// prompts present through a presenter bound to the prompt, not through the
/// slot's presenter, so no turn of the editor is ever open when the slot
/// changes hands. The other hooks keep their no-op defaults.
@ChatSessionActor
final class ACPSessionChannelHooks: ChatSessionChannelHooks {
    private struct WeakBridge: Sendable {
        weak var bridge: ZenCODEACPBridge?
    }

    /// Set once by the bridge, after it exists; read on the chat actor.
    private let bridgeBox = Mutex(WeakBridge())

    nonisolated init() {}

    /// Binds the hooks to `bridge`, the bridge that owns them.
    nonisolated func bind(to bridge: ZenCODEACPBridge) {
        bridgeBox.withLock { $0.bridge = bridge }
    }

    private nonisolated var bridge: ZenCODEACPBridge? {
        bridgeBox.withLock { $0.bridge }
    }

    func turnSessionConfiguration(
        for purpose: ChatTurnPurpose,
        controller: ChatSessionController
    ) async throws -> AgentCoreSessionConfiguration {
        // The turn holds the reservation here, before the first suspension: its
        // prompt is what a `session/cancel` of the turn cancels in the host.
        let promptID = bridge?.host.activePromptID(of: controller) ?? UUID()
        guard let bridge,
              let configuration = await bridge.beginTelegramTurn(promptID, of: controller) else {
            throw ACPTelegramTurnRefusal.sessionNotRunning
        }
        // The turn ends in ``runTurnFromAnotherChannel(controller:_:)``, and
        // nothing suspends until there. One cancelled while it waited for its
        // place never gets there: the host finds its reservation gone and
        // refuses it, so it ends here.
        if bridge.host.activePromptID(of: controller) != promptID {
            await bridge.endTelegramTurn(promptID, of: controller, .failure(CancellationError()))
        }
        return configuration.addingAllowedToolNames(controller.additionalToolNames(for: purpose))
    }

    /// The editor's prompts send no progress of the active plan, so the
    /// linked chat's turns send none either.
    var turnsIncludeActivePlanProgress: Bool {
        false
    }

    func runTurnFromAnotherChannel(
        controller: ChatSessionController,
        _ body: () async throws -> ChatTurnResult
    ) async throws -> ChatTurnResult {
        let promptID = bridge?.host.activePromptID(of: controller) ?? UUID()
        // A controller the bridge no longer runs has no environment: the turn
        // is refused before it runs.
        guard let bridge,
              let environment = await bridge.turnEnvironment(of: controller) else {
            throw ACPTelegramTurnRefusal.sessionNotRunning
        }
        // The editor's order: inside the client's file system, the agent's
        // skills are selected, then the turn starts.
        let result: ChatTurnResult
        do {
            result = try await ZenCODEACPBridge.withTurnScope(
                clientFiles: environment.clientFiles,
                workspaceRoots: environment.workspaceRoots
            ) {
                await bridge.applySelectedAgentSkills(
                    sessionID: environment.sessionID,
                    selectedAgent: environment.selectedAgent
                )
                return try await body()
            }
        } catch {
            // The turn ran, however it ended: its history is kept, as the
            // editor's turns keep theirs on every exit.
            await bridge.saveSessionHistoryAfterTurn(of: controller)
            await bridge.endTelegramTurn(promptID, of: controller, .failure(error))
            throw error
        }
        await bridge.saveSessionHistoryAfterTurn(of: controller)
        await bridge.endTelegramTurn(promptID, of: controller, .success(result))
        return result
    }
}

/// Why ``ACPSessionChannelHooks`` refused a turn of the slot's Telegram
/// channel before running it: nothing of the turn started, its reservation
/// is released, and the channel tells the chat nothing about it.
enum ACPTelegramTurnRefusal: Error, Equatable {
    /// The bridge no longer runs the session of the turn's controller: the
    /// editor closed it (`session/close`) or the bridge shut down.
    case sessionNotRunning
}

/// What a turn from Telegram needs around it on an ACP session beyond its
/// configuration, as ``ZenCODEACPBridge/turnEnvironment(of:)`` prepares it.
struct ACPTelegramTurnEnvironment: Sendable {
    let sessionID: String
    /// The agent whose skills the turn selects, as the editor's prompt does
    /// (``ZenCODEACPBridge/applySelectedAgentSkills(sessionID:selectedAgent:)``).
    let selectedAgent: AgentProfile?
    /// The text file system the client serves to the session, if it
    /// advertised one.
    let clientFiles: ClientTextFileSystem?
    /// The workspace roots the client added to the session, for the tool
    /// layer while the turn runs (``SessionWorkspaceRoots``); `nil` without any.
    let workspaceRoots: SessionWorkspaceRoots?
}

extension ZenCODEACPBridge {
    /// The live session whose incarnation runs `controller`; `nil` when no
    /// live session runs it.
    func liveSession(of controller: ChatSessionController) -> SessionState? {
        sessions.values.first { $0.controller === controller }
    }

    /// The configuration of the live session whose incarnation runs
    /// `controller`, as the editor's prompts compose from it; `nil` when no
    /// live session runs it.
    func sessionConfiguration(of controller: ChatSessionController) -> AgentCoreSessionConfiguration? {
        liveSession(of: controller)?.configuration
    }

    /// What the editor's prompt gives its turn, for a turn from Telegram on
    /// the live session whose incarnation runs `controller`: the session's
    /// agent, whose skills the turn selects, and the client's file system made
    /// for the incarnation, usable while it lives (the editor's prompts get
    /// both through the same helpers,
    /// ``applySelectedAgentSkills(sessionID:selectedAgent:)`` and
    /// ``clientTextFileSystem(sessionID:epoch:)``). `nil` when no live session
    /// runs `controller`.
    func turnEnvironment(of controller: ChatSessionController) -> ACPTelegramTurnEnvironment? {
        guard let session = liveSession(of: controller) else { return nil }
        return ACPTelegramTurnEnvironment(
            sessionID: session.id,
            selectedAgent: session.selectedAgent,
            clientFiles: clientTextFileSystem(sessionID: session.id, epoch: session.epoch),
            workspaceRoots: Self.workspaceRoots(of: session)
        )
    }

    /// Starts the turn from Telegram `promptID` as the foreground work of the
    /// session of `controller`, which it waits for on ACP v2, and returns the
    /// configuration it runs with, read once it has its place: a cancelled turn
    /// that still wound down is in its history. `nil` when the session is not
    /// there any more, or closes.
    func beginTelegramTurn(
        _ promptID: UUID,
        of controller: ChatSessionController
    ) async -> AgentCoreSessionConfiguration? {
        guard await beginForegroundWork(promptID, of: controller) else { return nil }
        return sessionConfiguration(of: controller)
    }

    /// Reports to an ACP v2 editor the end of the turn from Telegram `promptID`,
    /// which ended with `result`, after the last change of the task graph.
    func endTelegramTurn(
        _ promptID: UUID,
        of controller: ChatSessionController,
        _ result: Result<ChatTurnResult, any Error>
    ) async {
        guard protocolVersion == .v2, let session = liveSession(of: controller) else { return }
        let outcome: ACPPromptTurnOutcome = switch result {
        case let .success(result): .stopped(stopReason: Self.acpStopReason(result.response.stopReason))
        case let .failure(error): Self.turnOutcome(for: error)
        }
        await publishTaskGraphPlan(sessionID: session.id, epoch: session.epoch)
        await endForegroundWork(
            promptID,
            sessionID: session.id,
            epoch: session.epoch,
            stop: Self.activityStop(for: outcome)
        )
    }

    /// The reason a `session/prompt` is refused while the slot's session is
    /// busy: the editor's own prompt, or a turn from Telegram while Telegram
    /// drives the slot, which the editor cannot take over in the middle (see
    /// `routeACPTelegramCommand`): it stops it with `session/cancel`, or
    /// waits for it to end, and `/telegram off` then catches up.
    func promptBusyMessage(slotID: ChatSlotID) async -> String {
        if await host.reservedPromptIsTelegramTurn(in: slotID) {
            return Self.telegramTurnBusyMessage
        }
        return "A prompt is already running for this session."
    }

    static let telegramTurnBusyMessage =
        "A turn from Telegram is running for this session. Send session/cancel to stop it, or wait for it to end, then send /telegram off."
}

// MARK: - Notices in the `/telegram on` reply

extension ChatSessionHost {
    /// ``activateTelegram(in:primaryChannelDescription:)`` for a channel that
    /// has no place for a text outside a prompt's reply: the notices the slot's
    /// Telegram channel presents while it attaches (the activation text, then,
    /// for one, a topic that could not be created) are collected instead of
    /// dropped and returned, in order and without their trailing newlines,
    /// for the reply. The channel's notice sink is restored afterwards, so
    /// every later notice is dropped again, as it was. When the activation
    /// throws, the notices are dropped and the error is rethrown.
    func activateTelegramCollectingNotices(
        in slotID: ChatSlotID,
        primaryChannelDescription: String
    ) async throws -> [String] {
        guard let channel = telegramChannelCreatingIfNeeded(
            in: slotID, primaryChannelDescription: primaryChannelDescription
        ) else {
            throw ChatSessionHostError.unknownSlot
        }
        let collector = ACPTelegramNoticeCollector()
        let previousSink = channel.noticeSink
        channel.noticeSink = { text, _ in collector.append(text) }
        defer { channel.noticeSink = previousSink }
        try await activateTelegram(in: slotID, primaryChannelDescription: primaryChannelDescription)
        return collector.take()
    }
}

/// The notices a Telegram channel presented while ACP answered `/telegram
/// on`, without their trailing newlines.
@ChatSessionActor
private final class ACPTelegramNoticeCollector {
    private var notices: [String] = []

    init() {}

    func append(_ text: String) {
        var notice = Substring(text)
        while notice.last?.isNewline == true {
            notice.removeLast()
        }
        notices.append(String(notice))
    }

    func take() -> [String] {
        defer { notices.removeAll() }
        return notices
    }
}
