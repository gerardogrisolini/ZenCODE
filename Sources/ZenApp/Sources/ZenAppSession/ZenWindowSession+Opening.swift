//
//  ZenWindowSession+Opening.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Observation
import ToolCore
import ZenCODECore

extension ZenWindowSession {
    /// Opens a slot for `workspace` on a runner of its own and starts its
    /// first session clean, as a first launch on `workspace` would: from the
    /// defaults of that folder's project (``ChatSessionHost/newSession(in:sessionID:)``),
    /// with the agent's tools and skills and the launch's `--skills` applied.
    /// Every later `/sessions new` typed in the window keeps the selection of
    /// the session it replaces. The slot's runner takes the app's access mode
    /// before the first session starts; a toggle that ends while the window
    /// opens reaches it once ``ZenAppRuntime`` registered the window. On a
    /// failure the slot is closed, and the host shuts its runner down with it.
    ///
    /// `agent`, then the model `modelID`, are selected before the window
    /// exists, in place of the defaults, which are then not started first. The
    /// Core creates the runtime session at each selection that asks for it:
    /// with `agent` and another model it is created twice, on the agent's
    /// model first and then on `modelID`.
    static func open(
        runtime: ZenAppRuntime,
        workspace: URL,
        agent: AgentProfile? = nil,
        modelID: String? = nil
    ) async throws -> ZenWindowSession {
        let id = UUID()
        let hooks = ZenWindowHooks()
        let presenter = ZenWindowPresenter()
        let sessionHost = runtime.sessionHost
        // Before the slot, whose runner is built with its host.
        let guide = ZenSessionGuide(runtime: runtime)
        let descriptor = ChatSlotDescriptor(
            identity: .window(id.uuidString.lowercased()),
            workingDirectory: workspace,
            presenter: presenter,
            interaction: .pendingRequests(
                capabilities: capabilities,
                gatesWorkspaceAccess: false,
                openExternal: runtime.openExternal
            ),
            authorizer: runtime.authorizer,
            channelHooks: hooks,
            commandRegistry: ZenAppCommands.registry,
            defaultOrigin: .app,
            publishesState: true,
            keepsSelectionOnNewSession: true,
            usesDedicatedRunner: true,
            sessionToolHost: guide.host
        )
        let slotID = try await sessionHost.openSlot(descriptor)
        await ZenWindowSteps.bind(hooks: hooks, presenter: presenter, to: sessionHost, slotID: slotID)
        // Where Telegram takes what the session is told of those it guides.
        await sessionHost.setNoticeSource(guide.noticeSource, in: slotID)
        do {
            guard let runner = await sessionHost.runner(in: slotID) else {
                throw ChatSessionHostError.unknownSlot
            }
            // The app's access mode, before the slot's first session starts.
            let accessMode = runtime.localExecAccessMode
            await runner.setLocalExecAccessMode(accessMode)
            let sessionID = "\(ChatSlotDescriptor.defaultSessionIDPrefix)-\(UUID().uuidString.lowercased())"
            let incarnation = try await sessionHost.newSession(in: slotID, sessionID: sessionID)
            try await startSession(of: incarnation.controller, agent: agent, modelID: modelID)
            let window = ZenWindowSession(
                id: id,
                workspace: workspace,
                runtime: runtime,
                hooks: hooks,
                presenter: presenter,
                guide: guide,
                incarnation: incarnation,
                runner: runner,
                localExecAccessMode: accessMode
            )
            await window.start()
            // The startup offer of the task graphs earlier sessions left
            // incomplete, as the window's line, only when there is something
            // to offer (ZenWindowSession+ResumeTaskGraph.swift). The window
            // is not returned yet, so only a line of its new room could start
            // during the pre-check; the window then offers nothing.
            if await window.hasOfferableResumableTaskGraphs(), !window.isBusy {
                window.startResumableTaskGraphOffer()
            }
            return window
        } catch {
            // The host shuts the slot's runner down with the slot.
            await sessionHost.closeSlot(slotID)
            throw error
        }
    }

    /// Prepares the selection of the first session of a window and creates its
    /// runtime session: with `agent` and `modelID`, or with the defaults.
    @ChatSessionActor
    private static func startSession(
        of controller: ChatSessionController,
        agent: AgentProfile?,
        modelID: String?
    ) async throws {
        await controller.applyInitialAgentSelectionIfNeeded()
        try controller.applyInitialSkillSelectionIfNeeded()
        var isStarted = false
        if let agent {
            _ = try await controller.selectAgent(agent)
            isStarted = true
        }
        if let modelID {
            // The model the session has already creates no session.
            let change = try await controller.selectModel(id: modelID).change
            isStarted = isStarted || change == .sessionRecreated
        }
        guard !isStarted else { return }
        // As the terminal does before its startup summary, create the
        // runtime session and load the model. Reading the tool descriptors
        // then uses the live backend, including runtime-discovered feature
        // tools such as Xcode, whose discovery may request authorization.
        // The hooks start the first session's task-graph observer when
        // the session is created (`sessionDidCreate(reason:)`) and move
        // it with the session from now on.
        try await controller.startInitialSession()
    }

    private func start() async {
        await ZenWindowSteps.setHandlers(
            presenter: presenter,
            hooks: hooks,
            fileMutation: { [weak self] in
                Task { @MainActor in self?.refreshGitStatus() }
            },
            statusFacts: { [weak self] in
                Task { @MainActor in self?.statusFactsDidChange() }
            },
            savedSessionLoadStep: { [weak self] step in
                Task { @MainActor in self?.savedSessionLoadDidReach(step) }
            },
            voiceHost: voiceHost
        )
        observeSnapshots(of: current)
        startSharedChat()
        await followSharedChat(of: current)
        let incarnations = await sessionHost.incarnations(in: slotID)
        incarnationTask = Task { [weak self] in
            for await incarnation in incarnations {
                guard let self else { return }
                await self.follow(incarnation)
            }
        }
        await refreshStatus()
        refreshGitStatus()
    }
}
