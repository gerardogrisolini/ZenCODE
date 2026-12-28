//
//  ZenWindowChannel.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The window's channel objects on the chat actor: the hooks of its slot
//  (the response-language lock) and its presenter, which renders nothing but
//  drives the sub-agent overview and the git refresh as the terminal's
//  presenter does.
//

import Foundation
import Synchronization
import ToolCore
import ZenCODECore

/// The hooks of a window's slot. The slot holds them weakly: the window
/// session keeps them.
///
/// The response language is locked, as in the terminal, on the first prompt
/// the operator types in an incarnation (configured language, else the system
/// one), and decided again after a new or loaded session and an agent switch.
/// The lock belongs to the incarnation it was taken in: a later incarnation
/// starts unlocked. The Live session locks it before its runtime session is
/// created (``locksLanguageOnCreation``).
///
/// The task-graph observer follows the session as in the terminal: the first
/// step of `/sessions new` and of a load (`.newSessionWillStart`,
/// `.savedSessionWillLoad`) stops the observer of the controller being
/// replaced, and `.newSessionDidStart` and `.savedSessionDidRestore` start
/// the new controller's, so exactly one observer runs. A session the
/// controller creates anew (`sessionDidCreate(reason:)`: the first one, a
/// model change, an agent switch) gets its observer again, because a model
/// change and an agent switch stop the backend first, which ends the graph
/// events of every observer of the runner. The steps that change
/// what the status bar shows (a selection, an agent, a session created anew, a
/// new or loaded session) call ``statusFactsHandler``; the steps of a
/// saved-session load call ``savedSessionLoadStepHandler``.
///
/// The graph events are not replayed, so what changed the graph while no
/// observer listened reaches no one: the graph a loaded session restores
/// before the observer starts, and the graphs an agent switch clears after the
/// backend stopped. So once the observer of `sessionDidCreate(reason:)` or of
/// `.savedSessionDidRestore` started, the graph is read and recorded in the
/// slot's reducer alone (``publishCurrentTaskGraph(isRestored:)``). The one of
/// a loaded session is marked in ``restoredTaskGraphs``: it is no change the
/// window counts.
///
/// The session's Telegram topic follows the session as in the terminal: once
/// a new or loaded session runs (`.newSessionDidStart`,
/// `.savedSessionDidRestore`), the slot's Telegram channel, when a
/// `/telegram on` created one, moves its topic to it
/// (``rebindTelegramTopicToCurrentSession()``).
///
/// The model decides whether live voice runs, as in the terminal: a model preload
/// and a new or loaded session call ``voiceModelHandler``, and the window's
/// voice follows it while the window is the active one.
@ChatSessionActor
final class ZenWindowHooks: ChatSessionChannelHooks {
    weak var sessionHost: ChatSessionHost?
    var slotID: ChatSlotID?
    /// The language a lock decides; the configured one, else the system one.
    var languageNameResolver: @Sendable () -> String? = {
        ResponseLanguageResolver.lockedDisplayName()
    }
    /// Called when the model, thinking level, agent, or command context of
    /// the next turn may have changed.
    var statusFactsHandler: (@Sendable () -> Void)?
    /// Called when a saved-session load reaches a step
    /// (``ZenSavedSessionLoadStep/init(_:)``), first thing in the hook.
    var savedSessionLoadStepHandler: (@Sendable (ZenSavedSessionLoadStep) -> Void)?
    /// Called when the model of the slot's session was loaded again, or the
    /// slot runs a new or restored session, whose model then decides
    /// whether live voice runs.
    var voiceModelHandler: (@Sendable () -> Void)?
    /// The restored task graphs, for the window's count of changes.
    nonisolated let restoredTaskGraphs = ZenRestoredTaskGraphMailbox()

    /// For Live: a lock taken on the first typed prompt changes the system
    /// prompt, so the Core replaces the runtime session, which ends the live
    /// voice attached to it.
    private let locksLanguageOnCreation: Bool
    private var lockedEpoch: UInt64?
    private var languageName: String?

    nonisolated init(locksLanguageOnCreation: Bool) {
        self.locksLanguageOnCreation = locksLanguageOnCreation
    }

    /// The epoch of the incarnation the slot runs now.
    private var currentEpoch: UInt64? {
        guard let sessionHost, let slotID else { return nil }
        return sessionHost.incarnation(in: slotID)?.epoch
    }

    /// The controller of the incarnation the slot runs now.
    private var currentController: ChatSessionController? {
        guard let sessionHost, let slotID else { return nil }
        return sessionHost.incarnation(in: slotID)?.controller
    }

    /// `true` while the current incarnation has its language locked.
    var isResponseLanguageLocked: Bool {
        lockedEpoch != nil && lockedEpoch == currentEpoch
    }

    /// Locks the response language for the current incarnation, once.
    func lockResponseLanguageIfNeeded() {
        guard let epoch = currentEpoch, lockedEpoch != epoch else { return }
        lockedEpoch = epoch
        languageName = languageNameResolver()
    }

    func resetResponseLanguageLock() {
        lockedEpoch = nil
        languageName = nil
    }

    /// Resets a lock taken in another incarnation than `epoch`.
    func resetResponseLanguageLock(unlessLockedIn epoch: UInt64) {
        guard lockedEpoch != epoch else { return }
        resetResponseLanguageLock()
    }

    // MARK: ChatSessionChannelHooks

    func responseLanguageSection() -> String? {
        guard isResponseLanguageLocked, let languageName else { return nil }
        return SystemPromptBuilder.responseLanguageSection(languageName: languageName)
    }

    func responseLanguageShouldLock() {
        lockResponseLanguageIfNeeded()
    }

    func agentDidChange(_ agent: AgentProfile) async {
        resetResponseLanguageLock()
        statusFactsHandler?()
    }

    func sessionWillCreate(reason: ChatSessionRecreationReason) async {
        if locksLanguageOnCreation {
            lockResponseLanguageIfNeeded()
        }
    }

    func sessionDidCreate(reason: ChatSessionRecreationReason) async {
        // As the terminal does: the observer subscribes again to the graph
        // events, which the stopped backend ended.
        await currentController?.startTaskGraphObserver()
        await publishCurrentTaskGraph(isRestored: false)
        statusFactsHandler?()
    }

    func modelDidPreload(_ modelID: String, reason: ChatSessionRecreationReason) async {
        // The preloaded model decides whether live voice runs, as in the terminal.
        voiceModelHandler?()
    }

    func selectionDidApply(_ change: ChatSelectionChange, command: ChatSelectionCommand) async {
        statusFactsHandler?()
    }

    func incarnationDidChange(reason: ChatIncarnationChange) async {
        if let step = ZenSavedSessionLoadStep(reason) {
            savedSessionLoadStepHandler?(step)
        }
        switch reason {
        case .newSessionWillStart, .savedSessionWillLoad:
            // On the controller being replaced.
            resetResponseLanguageLock()
            await currentController?.stopTaskGraphObserver()
        case .newSessionDidStart, .savedSessionDidRestore:
            // On the new controller, which the slot already runs.
            await currentController?.startTaskGraphObserver()
            if case .savedSessionDidRestore = reason {
                await publishCurrentTaskGraph(isRestored: true)
            }
            await rebindTelegramTopicToCurrentSession()
            statusFactsHandler?()
            // The session's model decides whether live voice runs.
            voiceModelHandler?()
        default:
            break
        }
    }

    /// Reads the task graph of the session the slot runs now and records it in
    /// the slot's reducer alone, not through the slot's presenter, which may
    /// send it to Telegram. Nothing is recorded when the graph cannot be read,
    /// when the slot runs another session by then, or when the reducer already
    /// holds a later revision of the same graph. With `isRestored` the graph
    /// is marked first (``restoredTaskGraphs``).
    private func publishCurrentTaskGraph(isRestored: Bool) async {
        guard let sessionHost, let slotID,
              let incarnation = sessionHost.incarnation(in: slotID),
              let runner = sessionHost.runner(in: slotID) else { return }
        let sessionID = incarnation.controller.sessionID
        let overview: ChatTaskGraphOverview?
        do {
            overview = try await ChatTaskGraphOverview.current(in: runner, sessionID: sessionID)
        } catch {
            return
        }
        // From here the reducer is read, the mark posted, and the overview
        // recorded without suspending: everything is on the chat actor.
        guard let current = sessionHost.incarnation(in: slotID),
              current.epoch == incarnation.epoch,
              current.controller.sessionID == sessionID,
              let reducer = current.reducer else { return }
        let recorded = reducer.snapshot.taskGraph
        guard overview != recorded else { return }
        if let overview, let recorded,
           recorded.graph.id == overview.graph.id,
           recorded.graph.revision > overview.graph.revision {
            return
        }
        if isRestored, let overview {
            restoredTaskGraphs.post(ZenRestoredTaskGraphMailbox.Mark(
                epoch: reducer.snapshot.epoch,
                signature: overview.signature
            ))
        }
        await reducer.presentTaskGraphOverview(overview, origin: .automatic, publication: nil)
    }

    /// Moves the session's Telegram topic to the session the slot runs now
    /// (`/sessions new`, a load), named after the saved session or, for a
    /// session never saved, as the channel names a new topic. The saved name
    /// is already the restored session's when `.savedSessionDidRestore`
    /// arrives. Nothing happens without a channel (no `/telegram on` ran in
    /// the slot) or outside topic mode.
    private func rebindTelegramTopicToCurrentSession() async {
        guard let sessionHost, let slotID,
              let channel = sessionHost.telegramChannel(in: slotID),
              let controller = currentController else { return }
        // The name of `TelegramChannel.defaultTopicName(workingDirectory:sessionID:)`,
        // which is internal to the core; `rebind` bounds it as Telegram stores it.
        let displayName = controller.savedSessionState.savedSessionName?.nilIfBlank
            ?? "\(controller.workingDirectory.lastPathComponent) · \(controller.sessionID.suffix(8))"
        await channel.rebind(sessionID: controller.sessionID, displayName: displayName)
    }
}

/// The presenter of a window's slot. The window renders the reducer's
/// snapshot, so this presenter renders nothing; like the terminal's presenter
/// it publishes the sub-agent overview around the `agent.*` tool calls (and
/// refreshes it while one runs) and once more when the turn finishes, which
/// reaches the reducer as an observer, and
/// tells the window when a file-mutation tool settled, the main agent's or a
/// delegated agent's, so it refreshes the git summary.
/// Every call returns quickly: the chat actor is shared.
@ChatSessionActor
final class ZenWindowPresenter: ChatSessionPresenter {
    weak var sessionHost: ChatSessionHost?
    var slotID: ChatSlotID?
    /// Called after a tool that may have changed files settled, or a
    /// delegated agent's completed.
    var fileMutationHandler: (@Sendable () -> Void)?
    weak var voiceHost: ZenWindowVoiceHost?
    // nil until the first delta. Once streamed, even an empty last block wins
    // over response.text, which can include the preceding commentary.
    private var assistantBlock: String?

    nonisolated init() {}

    /// The controller of the incarnation the slot runs now: the presenter is
    /// shared by every incarnation of the slot, so it follows the slot.
    private var controller: ChatSessionController? {
        guard let sessionHost, let slotID else { return nil }
        return sessionHost.incarnation(in: slotID)?.controller
    }

    func turnWillStart(_ request: ChatTurnRequest) async {
        assistantBlock = nil
    }

    func presentAssistantContent(_ content: String) async {
        guard !content.isEmpty else { return }
        if assistantBlock == nil { assistantBlock = "" }
        assistantBlock?.append(content)
    }

    private func readAssistantBlock() {
        guard let text = assistantBlock, !text.isEmpty else { return }
        assistantBlock = ""
        guard let voiceHost else { return }
        voiceHost.post(.readAnswer(text, host: voiceHost))
    }

    func turnWillContinueAutomatically() async {
        readAssistantBlock()
    }

    func presentFinalResponse(_ response: DirectAgentResponse) async {
        if assistantBlock == nil { assistantBlock = response.text }
        readAssistantBlock()
    }

    func presentToolCallStarted(_ toolCall: DirectAgentToolCall) async {
        readAssistantBlock()
        guard let controller else { return }
        await controller.publishSubAgentOverviewIfChanged(relatedToolName: toolCall.name)
        if DirectSubAgentRuntime.isSubAgentToolName(toolCall.name) {
            controller.startSubAgentOverviewRefreshIfNeeded()
        }
    }

    func presentToolCallSettled(_ toolCall: DirectAgentToolCall, result: DirectAgentToolResult) async {
        if ToolMutationClassifier.mayChangeWorkingTree(toolCall.name) {
            fileMutationHandler?()
        }
        guard let controller else { return }
        await controller.publishSubAgentOverviewIfChanged(relatedToolName: toolCall.name)
        if DirectSubAgentRuntime.isSubAgentToolName(toolCall.name) {
            await controller.stopSubAgentOverviewRefresh()
        }
    }

    /// The end of the model work: as the terminal and Telegram do, the
    /// refresh stops, whoever started it, and the overview is published once,
    /// so the window shows the sub-agents as the turn leaves them, also one
    /// that ended after the last `agent.*` call.
    func turnWillFinish() async {
        assistantBlock = nil
        guard let controller else { return }
        await controller.stopSubAgentOverviewRefresh()
    }

    /// A delegated agent's tool that may have changed files refreshes the git
    /// summary when it completes, as the terminal's status bar does; its live
    /// artifacts reach the window through the reducer.
    func presentSubAgentToolEvent(_ event: DirectSubAgentToolEvent) async {
        guard case .completed = event.lifecycle,
              ToolMutationClassifier.mayChangeWorkingTree(event.toolCall.name) else { return }
        fileMutationHandler?()
    }
}

/// The host of the shared consent authorizer: the session host routes the
/// consent of every hosted session to its slot, so this host is asked only
/// for a request no slot runs, which it refuses.
final class ZenRefusingInteractionHost: ChatInteractionHost {
    let capabilities: ChatChannelCapabilities = []

    init() {}

    func requestToolConsent(_ request: AgentToolAuthorizationRequest) async -> ChatConsentDecision? {
        nil
    }
}

/// What the status bar and the welcome view read from the controller, in one
/// hop.
struct ZenControllerFacts: Sendable {
    /// The model's name as the terminal's status bar shows it: the provider's
    /// model id (``ChatStatusModel/modelID``).
    let modelID: String?
    /// The window the settings configure for the model, with no tokens used
    /// (``ChatStatusModel/contextWindow``): what the status bar shows until a
    /// turn reports the window of the runtime. `nil` when none is configured.
    let contextWindow: DirectAgentContextWindowStatus?
    let thinking: AgentThinkingSelection?
    let agentName: String?
    let commandContext: ChatCommandContext
    let startupSummary: ZenStartupSummary

    /// The facts of the next turn of the incarnation `slotID` runs now; `nil`
    /// when it runs none.
    @ChatSessionActor
    static func read(
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID,
        hooks: ZenWindowHooks
    ) async -> ZenControllerFacts? {
        guard let controller = sessionHost.incarnation(in: slotID)?.controller else { return nil }
        let configuration = await controller.turnSessionConfiguration(
            for: .normal,
            responseLanguageSection: hooks.responseLanguageSection()
        )
        let activeTools = await controller.activeToolsSummary()
        let usesLiveVoiceModel = await controller.usesRealtimeVoiceModel()
        let selection = controller.selection
        let statusModel = controller.statusModel()
        return ZenControllerFacts(
            modelID: statusModel.modelID,
            contextWindow: statusModel.contextWindow,
            thinking: configuration.thinkingSelection ?? selection.thinkingOverride,
            agentName: selection.agent?.name,
            // Read at every refresh, as the terminal and ACP read it at each
            // use: `/telegram` shows once the settings enable Telegram, and
            // `/subscriptions` while it runs on a subscription with several
            // accounts.
            commandContext: ZenAppCommands.context(
                for: selection.agent,
                telegramConfigured: ZenAppCommands.isTelegramConfigured(),
                liveVoiceModel: usesLiveVoiceModel,
                subscriptionAccounts: controller.hasSwitchableSubscriptionAccounts()
            ),
            startupSummary: ZenStartupSummary(
                agentName: selection.agent?.displayName,
                activeTools: activeTools,
                activeSkills: controller.selectedPromptSkills()
            )
        )
    }
}

/// The prompts a window hides, posted from the chat actor right before their
/// turn starts and drained by the window before it projects a snapshot.
///
/// The reducer publishes the snapshot that holds a turn's prompt before any
/// presenter sees the turn, so the mark has to be in place before the turn
/// starts: it is posted in the same chat-actor step that checks the
/// reservation and calls `runTurn(_:)`, and the window drains it on the main
/// actor when that snapshot arrives.
final class ZenHiddenPromptMailbox: Sendable {
    struct Mark: Sendable, Equatable {
        let epoch: UInt64
        /// The last sequence of the log before the turn started.
        let afterSequence: Int
    }

    private let marks = Mutex<[Mark]>([])

    init() {}

    func post(_ mark: Mark) {
        marks.withLock { $0.append(mark) }
    }

    func drain() -> [Mark] {
        marks.withLock { marks in
            defer { marks.removeAll() }
            return marks
        }
    }
}

/// The task graph a loaded session restored, posted from the chat actor right
/// before the reducer records it and taken by the window when the snapshot
/// that holds it arrives, so the window does not count it as a change. A
/// graph that changed again before the window saw it does not match, and
/// counts.
final class ZenRestoredTaskGraphMailbox: Sendable {
    struct Mark: Sendable, Equatable {
        let epoch: UInt64
        /// ``ChatTaskGraphOverview/signature``.
        let signature: String
    }

    private let mark = Mutex<Mark?>(nil)

    init() {}

    /// Replaces an earlier mark: a slot restores one session at a time.
    func post(_ restored: Mark) {
        mark.withLock { $0 = restored }
    }

    /// Whether `restored` is the posted mark, which it takes then. Another
    /// mark stays: an earlier incarnation may still publish a snapshot before
    /// the window follows the restored one.
    func take(_ restored: Mark) -> Bool {
        mark.withLock { mark in
            guard mark == restored else { return false }
            mark = nil
            return true
        }
    }
}
