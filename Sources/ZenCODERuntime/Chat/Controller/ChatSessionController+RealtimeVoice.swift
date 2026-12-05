//
//  ChatSessionController+RealtimeVoice.swift
//  ZenCODE
//
//  The live voice attachment of the session: whether the selected model runs
//  live, and the link a channel keeps open beside its text turns.
//

import Foundation

@ChatSessionActor
final class ChatRealtimeVoiceTurn {
    let modelID: String
    var finalAssistantBlock = ""

    init(modelID: String) {
        self.modelID = modelID
    }
}

extension ChatSessionController {
    /// Whether the selected model runs the conversation live.
    public func usesRealtimeVoiceModel() async -> Bool {
        guard let managementRuntime else {
            return false
        }
        let configuration = await composedSessionConfiguration(discoverExternalTools: false)
        return await managementRuntime.supportsRealtimeVoice(configuration: configuration)
    }

    /// Attaches a live voice link to the running session, or returns `nil` when
    /// the selected model is not live.
    ///
    /// The link outlives the call and is closed by the channel that keeps it.
    /// Its gated tool calls ask the session's consent policy, exactly as the
    /// calls of a text turn do.
    public func attachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        guard let managementRuntime else {
            return nil
        }
        if let binding = hostBinding, binding.host?.incarnation(in: binding.slotID)?.controller !== self {
            return nil
        }
        let token = UUID()
        realtimeVoiceAttachToken = token
        let configuration = await composedSessionConfiguration(discoverExternalTools: false)
        guard realtimeVoiceAttachToken == token else { return nil }
        let authorizer = self.authorizer
        guard let link = try await managementRuntime.attachRealtimeVoice(
            configuration: configuration,
            authorizeTool: { request in await authorizer.authorize(request) }
        ) else { return nil }
        guard realtimeVoiceAttachToken == token else {
            if realtimeVoiceLink !== link { await link.close() }
            return nil
        }
        if realtimeVoiceLink === link { return link }

        realtimeVoiceConversationTask?.cancel()
        realtimeVoiceLink?.finish(.detached)
        realtimeVoiceLink = link
        let finishPrevious = enqueueRealtimeVoicePresentation { await $0.finishRealtimeVoiceTurn() }
        realtimeVoiceConversationTask = Task(name: "ZenCODE.live-voice-conversation") { [weak self] in
            for await event in link.conversation {
                guard !Task.isCancelled, let self else { return }
                let step = self.enqueueRealtimeVoicePresentation { controller in
                    guard controller.realtimeVoiceLink === link, controller.runningTurnPresenter == nil else { return }
                    await controller.presentRealtimeVoiceEvent(event, link: link, configuration: configuration)
                }
                await step.value
            }
            guard !Task.isCancelled, let self, self.realtimeVoiceLink === link else { return }
            self.realtimeVoiceLink = nil
            self.realtimeVoiceConversationTask = nil
            let finish = self.enqueueRealtimeVoicePresentation { await $0.finishRealtimeVoiceTurn() }
            await finish.value
        }
        await finishPrevious.value
        // A provider can close immediately after attach. Return that link so
        // the audio controller can still read its final status event.
        if realtimeVoiceLink === link || (realtimeVoiceLink == nil && realtimeVoiceAttachToken == token) {
            return link
        }
        return nil
    }

    /// A session reset drops the old presentation; the channel/reducer reset
    /// their turn state with the rest of the session. Do not finish it into the
    /// new session's presenter (the host's slot presenter may be shared).
    func invalidateRealtimeVoicePresentation() {
        realtimeVoiceAttachToken = nil
        realtimeVoiceConversationTask?.cancel()
        realtimeVoiceConversationTask = nil
        realtimeVoiceLink?.finish(.sessionEnded)
        realtimeVoiceLink = nil
        realtimeVoiceTurn = nil
    }

    func finishRealtimeVoiceTurnBeforeText() async {
        guard realtimeVoicePresentationStep != nil else { return }
        let finish = enqueueRealtimeVoicePresentation { await $0.finishRealtimeVoiceTurn() }
        await finish.value
    }

    /// The stream is serial, but presenter calls suspend. Use the same queue
    /// for lifecycle boundaries so a text turn can't start halfway through a
    /// voice presentation call, or before the voice turn is fully finished.
    private func enqueueRealtimeVoicePresentation(
        _ operation: @escaping @Sendable @ChatSessionActor (ChatSessionController) async -> Void
    ) -> Task<Void, Never> {
        let previous = realtimeVoicePresentationStep
        let step = Task { [weak self] in
            await previous?.value
            if let self { await operation(self) }
        }
        realtimeVoicePresentationStep = step
        return step
    }

    private func presentRealtimeVoiceEvent(
        _ event: RealtimeVoiceConversationEvent,
        link: RealtimeVoiceLink,
        configuration: AgentCoreSessionConfiguration
    ) async {
        let presenter = effectivePresenter(for: nil)
        switch event {
        case let .userTranscript(text):
            await finishRealtimeVoiceTurn()
            _ = await openRealtimeVoiceTurn(prompt: text, link: link, configuration: configuration)
        case let .assistantTranscript(delta):
            guard let turn = await openRealtimeVoiceTurn(link: link, configuration: configuration) else { return }
            turn.finalAssistantBlock += delta
            await presenter.presentAssistantContent(delta)
        case let .toolStarted(call):
            guard let turn = await openRealtimeVoiceTurn(link: link, configuration: configuration) else { return }
            turn.finalAssistantBlock = ""
            await presenter.presentToolCallStarted(call)
        case let .toolCompleted(call, result):
            guard let turn = await openRealtimeVoiceTurn(link: link, configuration: configuration) else { return }
            await presenter.presentToolCallCompleted(call, result: result)
            guard realtimeVoiceTurn === turn, realtimeVoiceLink === link else { return }
            await presenter.presentToolCallSettled(call, result: result)
        case let .responseEnded(toolsPending):
            if !toolsPending { await finishRealtimeVoiceTurn() }
        }
    }

    private func openRealtimeVoiceTurn(
        prompt: String = "", link: RealtimeVoiceLink, configuration: AgentCoreSessionConfiguration
    ) async -> ChatRealtimeVoiceTurn? {
        guard realtimeVoiceLink === link else { return nil }
        if let realtimeVoiceTurn { return realtimeVoiceTurn }
        guard runningTurnPresenter == nil else { return nil }
        let turn = ChatRealtimeVoiceTurn(modelID: link.modelDisplayName)
        realtimeVoiceTurn = turn
        await effectivePresenter(for: nil).turnWillStart(ChatTurnRequest(
            prompt: prompt, sessionConfiguration: configuration, isLiveVoice: true
        ))
        return realtimeVoiceTurn === turn && realtimeVoiceLink === link ? turn : nil
    }

    private func finishRealtimeVoiceTurn() async {
        guard let turn = realtimeVoiceTurn else { return }
        let presenter = effectivePresenter(for: nil)
        // The text runtime emits the outcome before returning the final response.
        // This is presentation only: no controller transcript or artifact writes.
        await presenter.presentTurnEnded(.completed)
        guard realtimeVoiceTurn === turn else { return }
        await presenter.modelTurnDidReturn()
        guard realtimeVoiceTurn === turn else { return }
        await presenter.presentFinalResponse(DirectAgentResponse(
            text: turn.finalAssistantBlock, stopReason: "stop", modelID: turn.modelID
        ))
        guard realtimeVoiceTurn === turn else { return }
        await presenter.turnWillFinish()
        if realtimeVoiceTurn === turn { realtimeVoiceTurn = nil }
    }
}
