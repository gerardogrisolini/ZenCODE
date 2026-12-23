//
//  AgentCoreBackend+SessionSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension AgentCoreBackend {
    /// The live source of the response-language section installed once on
    /// every backend incarnation: delegated agents read the root session's
    /// current section when they are created, so no per-turn update and no
    /// language-change check is needed.
    func subAgentResponseLanguageSectionProvider() -> DirectSubAgentResponseLanguageSectionProvider {
        { [weak self] rootSessionID in
            await self?.responseLanguageSection(forSessionID: rootSessionID)
        }
    }

    func responseLanguageSection(forSessionID sessionID: String) -> String? {
        responseLanguageSectionsBySessionID[sessionID]
    }

    func applyToolProviders(
        to backend: (any AgentRuntimeBackend)?
    ) async {
        guard let backend else {
            return
        }
        for (sessionID, providers) in toolProvidersBySessionID {
            await backend.updateToolProviders(providers, sessionID: sessionID)
        }
    }

    func normalizedAllowedToolNames(
        _ allowedToolNames: Set<String>?
    ) -> Set<String>? {
        guard configuration.appMode else {
            return allowedToolNames
        }
        return allowedToolNames ?? []
    }

    func seedSnapshot(
        id sessionID: String,
        seed: SessionSeed
    ) -> AgentRuntimeSessionSnapshot {
        AgentRuntimeSessionSnapshot(
            sessionID: sessionID,
            modelID: configuration.modelID,
            workingDirectoryPath: seed.cwd,
            systemPrompt: seed.systemPrompt,
            dynamicContext: seed.dynamicContext,
            cacheKey: seed.cacheKey,
            history: seed.history,
            allowedToolNames: seed.allowedToolNames,
            thinkingSelection: seed.thinkingSelection,
            preserveThinking: seed.preserveThinking
        )
    }

    func compactSnapshot(
        _ snapshot: AgentRuntimeSessionSnapshot,
        maxTokens: Int?,
        force: Bool
    ) -> AgentRuntimeSessionCompactionResult? {
        let result = AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            snapshot.compactionInputMessages,
            budget: AgentConversationCompactionBudget(
                contextWindowTokens: maxTokens,
                maxOutputTokens: configuration.maxOutputTokens
            ),
            force: force
        )
        guard result.wasCompacted else {
            return nil
        }

        return AgentRuntimeSessionCompactionResult(
            snapshot: snapshot.applyingCompaction(result),
            compactionResult: result
        )
    }

    func updateSessionSeed(from snapshot: AgentRuntimeSessionSnapshot) {
        sessions[snapshot.sessionID] = SessionSeed(
            cwd: snapshot.workingDirectoryPath,
            systemPrompt: snapshot.systemPrompt,
            dynamicContext: snapshot.dynamicContext,
            history: snapshot.history,
            cacheKey: snapshot.cacheKey,
            allowedToolNames: normalizedAllowedToolNames(snapshot.allowedToolNames),
            thinkingSelection: snapshot.thinkingSelection,
            preserveThinking: snapshot.preserveThinking
        )
    }

    func runtimeHistory(for seed: SessionSeed) -> [AgentRuntimeMessage] {
        AgentRuntimeDynamicContext.inserting(seed.dynamicContext, into: seed.history)
    }
}
