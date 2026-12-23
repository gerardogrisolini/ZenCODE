//
//  ZenCODESetupRunner+RemoteModelPicking.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    /// Reads the models of a new provider, from its `/models` endpoint or by
    /// hand. `loadsModelListWithoutAsking` (Quick setup) skips the question
    /// whether to load the list and says so; a failed request still offers
    /// the manual entry. `write`, `confirm` and `fetchModels` replace the
    /// terminal and the network in tests.
    static func readModels(
        providerID: String,
        providerName: String,
        baseURL: String,
        chatEndpoint: AgentRemoteChatEndpoint,
        apiKey: String?,
        loadsModelListWithoutAsking: Bool = false,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        confirm: (String, Bool) throws -> Bool = { try promptYesNo($0, defaultValue: $1) },
        fetchModels: (String, String?) async throws -> [OpenRouterModelInfo] = {
            try await RemoteModelCatalogClient().fetchModels(baseURL: $0, apiKey: $1)
        }
    ) async throws -> [AgentSettingsModelManifest] {
        if loadsModelListWithoutAsking {
            write(quickSetupModelListNotice)
        }
        if try loadsModelListWithoutAsking
            || confirm("Load the model list from the server /models endpoint?", true) {
            // Narrow the recoverable catch to the remote request only: a
            // cancellation or an error raised later (model selection, metadata
            // prompts) must not be swallowed as "could not load models".
            let catalogModels: [OpenRouterModelInfo]
            do {
                catalogModels = try await fetchModels(baseURL, apiKey)
                    .sorted(by: remoteModelSort)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                write("Unable to load /models: \(error.localizedDescription)\n")
                guard try confirm("Enter models manually?", true) else {
                    throw error
                }
                catalogModels = []
            }

            if !catalogModels.isEmpty {
                return try await selectedModelManifests(
                    from: catalogModels,
                    providerID: providerID,
                    providerName: providerName,
                    baseURL: baseURL,
                    apiKey: apiKey,
                    chatEndpoint: chatEndpoint
                )
            }
        }

        var models: [AgentSettingsModelManifest] = []
        repeat {
            models.append(
                try readModel(
                    providerID: providerID,
                    providerName: providerName,
                    baseURL: baseURL,
                    chatEndpoint: chatEndpoint,
                    modelIndex: models.count
                )
            )
        } while try confirm("Add another model for \(providerName)?", false)

        return models
    }

    static func selectRemoteModels(
        from models: [OpenRouterModelInfo]
    ) throws -> [OpenRouterModelInfo] {
        let items = models.enumerated().map { index, model in
            TerminalCheckboxMenuItem(
                value: index,
                title: remoteModelListTitle(model),
                detail: nil
            )
        }
        let selectedIndexes = try promptMenuSelection(
            title: "Models available from /models",
            items: items,
            selected: models.isEmpty ? [] : [0]
        )
        return selectedIndexes.sorted().compactMap { index in
            models.indices.contains(index) ? models[index] : nil
        }
    }

    static func selectSubscriptionModelCandidates(
        _ candidates: [SubscriptionModelCandidate],
        title: String,
        defaultModels: [AgentSettingsModelManifest] = []
    ) throws -> [SubscriptionModelCandidate] {
        let items = candidates.enumerated().map { index, candidate in
            TerminalCheckboxMenuItem(
                value: index,
                title: candidate.title,
                detail: candidate.detail
            )
        }
        let selectedIndexes = try promptMenuSelection(
            title: title,
            items: items,
            selected: subscriptionModelSelectionDefaultIndexes(
                candidates: candidates,
                defaultModels: defaultModels
            )
        )
        return selectedIndexes.sorted().compactMap { index in
            candidates.indices.contains(index) ? candidates[index] : nil
        }
    }

    static func subscriptionModelSelectionDefaultIndexes(
        candidates: [SubscriptionModelCandidate],
        defaultModels: [AgentSettingsModelManifest]
    ) -> Set<Int> {
        guard !defaultModels.isEmpty else {
            return candidates.isEmpty ? [] : [0]
        }
        let selectedIndexes = defaultModels.compactMap { defaultModel in
            candidates.firstIndex { candidate in
                candidate.modelID == defaultModel.modelID
                    || candidate.manifestID == defaultModel.id
            }
        }
        guard !selectedIndexes.isEmpty else {
            return candidates.isEmpty ? [] : [0]
        }
        return Set(selectedIndexes)
    }
}
