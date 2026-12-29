//
//  AgentCoreSessionRunner+Backends.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension AgentCoreSessionRunner {
    /// Returns the runner-owned backend, creating it at most once even when
    /// several prompts, preloads, or session updates race: concurrent callers
    /// join the in-flight creation instead of starting a second one.
    func ensureBackend(
        configuration: AgentCoreSessionConfiguration
    ) async throws -> AgentCoreBackend {
        // Snapshot the shutdown epoch on entry. A `reset` (model or agent
        // switch) is a legitimate reason to loop and rebuild; a `shutdown` is
        // not, so a caller that was suspended across one must fail instead of
        // resurrecting a backend behind the closed runtime.
        let entryShutdownGeneration = shutdownGeneration

        func ensureNotShutDownSinceEntry() throws {
            guard shutdownGeneration == entryShutdownGeneration else {
                throw BackendInvalidatedError()
            }
        }

        while true {
            try ensureNotShutDownSinceEntry()
            if let preparation = backendPreparation {
                // Single-flight: wait for the in-flight creation, then
                // re-evaluate because a reset may have happened meanwhile.
                _ = try? await preparation.value
                if backendPreparation == preparation {
                    backendPreparation = nil
                }
                try ensureNotShutDownSinceEntry()
                continue
            }

            if let activeRuntimeConfiguration,
               !activeRuntimeConfiguration.matchesRuntime(configuration) {
                await resetBackend()
                try ensureNotShutDownSinceEntry()
                continue
            }

            if let backend {
                return backend
            }

            let generation = backendGeneration
            let preparation = Task(name: "Agent backend preparation") { [weak self] () throws -> AgentCoreBackend in
                guard let self else {
                    throw BackendInvalidatedError()
                }
                return try await self.makeBackend(
                    configuration: configuration,
                    generation: generation
                )
            }
            backendPreparation = preparation
            do {
                let backend = try await preparation.value
                if backendPreparation == preparation {
                    backendPreparation = nil
                }
                try ensureNotShutDownSinceEntry()
                return backend
            } catch {
                if backendPreparation == preparation {
                    backendPreparation = nil
                }
                // A shutdown fences this caller for good; only a reset earns a
                // retry against the current generation.
                try ensureNotShutDownSinceEntry()
                if error is BackendInvalidatedError {
                    continue
                }
                throw error
            }
        }
    }

    private func makeBackend(
        configuration: AgentCoreSessionConfiguration,
        generation: UInt64
    ) async throws -> AgentCoreBackend {
        let runtimeConfiguration = configuration.runtimeConfiguration
            .withToolAuthorizationHandler { request in
                await self.authorizeTool(request)
            }
            // The runner's own history, when it records one: a backend
            // rebuilt later records in it too.
            .withToolCallHistory(toolCallHistoryStore)
            .withExecJobRegistry(execJobRegistry)
            .withSessionToolHost(sessionToolHost)
        let backend = AgentCoreBackend(
            configuration: runtimeConfiguration,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            backendFactory: backendFactory,
            ds4EngineRegistry: ds4EngineRegistry
        )
        await backend.installTaskOrchestrator(taskOrchestrator)
        await backend.updateSubAgentToolEventHandler(
            subAgentToolEventHandler
        )
        await backend.updateSubAgentStreamEventHandler(
            subAgentStreamEventHandler
        )
        guard isCurrentBackendGeneration(generation) else {
            // Reset or shutdown ran while this backend was being prepared:
            // discard the orphan instead of installing stale state.
            await backend.shutdown()
            throw BackendInvalidatedError()
        }
        self.backend = backend
        activeRuntimeConfiguration = configuration
        ZenLogger.debug(
            .viewModelRuntime,
            "agent core session runner initialized model=\(configuration.modelID ?? "default") workingDirectory=\(configuration.workingDirectoryPath)."
        )
        return backend
    }

    private func resetBackend() async {
        // Rotate fences, retaining the logical-session budget for subsequent turns.
        memoryLearningPermits = memoryLearningPermits.mapValues { $0.renewed() }
        cancelAllMemoryConsolidations()
        let backendToShutdown = backendManager.invalidateBackend()
        // A runtime mismatch (for example another ACP session selecting a
        // different model or cwd) replaces the single backend, not the logical
        // sessions owned by this runner. Their configurations and snapshots are
        // the source used to rehydrate each session when its runtime becomes
        // active again, so dropping the whole store here loses unrelated
        // session history on every A -> B -> A hand-off. Full shutdown and
        // logical reset still discard the store in their dedicated paths.
        await backendToShutdown?.shutdown()
    }

    func verifyBackendGeneration(_ generation: UInt64) throws {
        try backendManager.verify(generation: generation)
    }

    func isCurrentBackendGeneration(_ generation: UInt64) -> Bool {
        backendManager.isCurrent(generation: generation)
    }

    @discardableResult
    func beginSessionGeneration(for sessionID: String) -> SessionGeneration {
        guard let configuration = sessions[sessionID] else {
            preconditionFailure("A session generation requires its configuration")
        }
        return snapshotStore.begin(configuration)
    }

    public func currentSessionGeneration(for sessionID: String) -> SessionGeneration? {
        snapshotStore.currentGeneration(for: sessionID)
    }

    func invalidateSessionGeneration(for sessionID: String, preservingLearningBudget: Bool = false) {
        if !preservingLearningBudget {
            memoryLearningPermits.removeValue(forKey: sessionID)?.invalidate()
        }
        snapshotStore.discard(sessionID)
    }

    /// `true` while the captured incarnation is still the live one. A closed,
    /// rebuilt, reset, or shut-down session never matches again.
    func isCurrentSessionGeneration(
        _ generation: SessionGeneration?,
        for sessionID: String
    ) -> Bool {
        snapshotStore.isCurrent(generation, sessionID: sessionID)
    }

    /// Whether the backend and the session `sessionID` are still the ones the two generations name.
    func isStillCurrent(_ generation: UInt64, _ sessionGeneration: SessionGeneration?, for sessionID: String) -> Bool {
        isCurrentBackendGeneration(generation) && isCurrentSessionGeneration(sessionGeneration, for: sessionID)
    }
}
