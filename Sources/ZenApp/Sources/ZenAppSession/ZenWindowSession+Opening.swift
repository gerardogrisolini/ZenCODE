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
    static func open(
        runtime: ZenAppRuntime,
        workspace: URL
    ) async throws -> ZenWindowSession {
        let id = UUID()
        let hooks = ZenWindowHooks()
        let presenter = ZenWindowPresenter()
        let sessionHost = runtime.sessionHost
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
            usesDedicatedRunner: true
        )
        let slotID = try await sessionHost.openSlot(descriptor)
        await ZenWindowSteps.bind(hooks: hooks, presenter: presenter, to: sessionHost, slotID: slotID)
        do {
            guard let runner = await sessionHost.runner(in: slotID) else {
                throw ChatSessionHostError.unknownSlot
            }
            // The app's access mode, before the slot's first session starts.
            let accessMode = runtime.localExecAccessMode
            await runner.setLocalExecAccessMode(accessMode)
            let sessionID = "\(ChatSlotDescriptor.defaultSessionIDPrefix)-\(UUID().uuidString.lowercased())"
            let incarnation = try await sessionHost.newSession(in: slotID, sessionID: sessionID)
            await incarnation.controller.applyInitialAgentSelectionIfNeeded()
            try await incarnation.controller.applyInitialSkillSelectionIfNeeded()
            let controller = incarnation.controller
            // As the terminal does before its startup summary, create the
            // runtime session and load the model. Reading the tool descriptors
            // then uses the live backend, including runtime-discovered feature
            // tools such as Xcode, whose discovery may request authorization.
            // The hooks start the first session's task-graph observer when
            // the session is created (`sessionDidCreate(reason:)`) and move
            // it with the session from now on.
            try await controller.startInitialSession()
            let window = ZenWindowSession(
                id: id,
                workspace: workspace,
                runtime: runtime,
                hooks: hooks,
                presenter: presenter,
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
                window.startExclusive { [weak window] _ in
                    await window?.runResumableTaskGraphOffer()
                }
            }
            return window
        } catch {
            // The host shuts the slot's runner down with the slot.
            await sessionHost.closeSlot(slotID)
            throw error
        }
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
