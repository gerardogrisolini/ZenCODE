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
            await rebindTelegramTopicToCurrentSession()
            statusFactsHandler?()
            // The session's model decides whether live voice runs.
            voiceModelHandler?()
        default:
            break
        }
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
/// delegated agent's, so it refreshes the git summary. It records the task
/// graphs `/tasks` publishes, for their cards.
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
    /// The task graphs `/tasks` published (explicit overviews), oldest first,
    /// until the window takes them (``takeExplicitTaskGraphs()``).
    private(set) var explicitTaskGraphs: [ZenExplicitTaskGraph] = []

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

    /// Records a graph `/tasks` published (an explicit overview), with the
    /// epoch of the session the slot runs now. An automatic overview records
    /// nothing, without work (the window follows it in the reducer's
    /// snapshot), and neither does an explicit one without graph.
    func presentTaskGraphOverview(
        _ overview: ChatTaskGraphOverview?,
        origin: ChatOverviewOrigin,
        publication _: ChatOverviewPublication?
    ) async {
        guard origin == .explicit,
              let overview,
              let sessionHost,
              let slotID,
              let epoch = sessionHost.incarnation(in: slotID)?.epoch
        else { return }
        explicitTaskGraphs.append(ZenExplicitTaskGraph(epoch: epoch, overview: overview))
    }

    /// The graphs `/tasks` published since the last call, oldest first.
    func takeExplicitTaskGraphs() -> [ZenExplicitTaskGraph] {
        defer { explicitTaskGraphs.removeAll() }
        return explicitTaskGraphs
    }
}

/// A task graph `/tasks` published, in the session of `epoch`.
struct ZenExplicitTaskGraph: Sendable, Equatable {
    let epoch: UInt64
    let overview: ChatTaskGraphOverview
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
