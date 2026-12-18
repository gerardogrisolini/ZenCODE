//
//  ZenCODESetupRunner+MemoryEmbedding.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    enum MemoryEmbeddingSetupChoice: Hashable {
        case bm25Only
        case configureEndpoint
        case removeConfiguration
        case openRouter
        /// llama.cpp on this machine, with a model of the local catalog.
        case local
    }

    /// The precompiled OpenRouter embedding proposal produced only when at least
    /// one configured provider in `settings.json` is OpenRouter. `model` is the
    /// default preselected in the model submenu. `providerID` pins the provider
    /// whose API key the resolver reuses at runtime; it is a non-secret provider key
    /// reference, never a duplicated credential.
    struct MemoryEmbeddingOpenRouterProposal: Equatable, Sendable {
        let endpoint: String
        let model: String
        let providerID: String
    }

    /// The endpoint/model/provider reference, or the local model, chosen by
    /// setup. A `nil` endpoint and a `nil` `localModelID` disable embeddings
    /// (BM25 only); a `localModelID` selects a model of the local catalog and
    /// comes without an endpoint.
    struct MemoryEmbeddingSetupSelection: Equatable, Sendable {
        var endpoint: String?
        var model: String?
        var providerID: String?
        var localModelID: String?

        init(
            endpoint: String?,
            model: String? = nil,
            providerID: String? = nil,
            localModelID: String? = nil
        ) {
            self.endpoint = endpoint
            self.model = model
            self.providerID = providerID
            self.localModelID = localModelID
        }
    }

    /// Disclosure shown before the embedding menu: with an endpoint configured,
    /// the full text of prompts and memory entries is sent to that endpoint.
    static let memoryEmbeddingDisclosureNotice =
        "Note: with an embedding endpoint configured, the full text of every prompt (operator and sub-agent turns, for automatic recall) and of every memory entry you write is sent to that endpoint. Without an endpoint, memory retrieval stays local (BM25).\n"

    /// Added to ``memoryEmbeddingDisclosureNotice`` for the local choice: no
    /// text goes to a remote endpoint, only the model files are downloaded.
    static let memoryEmbeddingLocalDisclosureNotice =
        "With local embeddings the text is embedded by llama.cpp on this machine and never leaves it.\n"

    /// Configures optional semantic embeddings for memory retrieval.
    ///
    /// The manual path asks only for an endpoint, validates the URL locally,
    /// and never contacts it or asks for credentials. Only the OpenRouter
    /// preset loads the public OpenRouter embedding catalog (no API key) to
    /// offer a model submenu, falling back to a built-in list when offline.
    /// Before the menu it shows ``memoryEmbeddingDisclosureNotice``, which states
    /// that prompt and memory entry text is sent to a configured endpoint.
    /// Choosing no endpoint leaves retrieval on pure BM25. The local choice
    /// builds llama.cpp and downloads a model on this machine after a
    /// confirmation, and stages `local` only when both are installed (see
    /// ``prepareLocalEmbedding(_:options:)``). `localEmbeddings` holds the
    /// seams of that choice.
    static func configureMemoryEmbedding(
        in manifest: AgentSettingsManifest?,
        localEmbeddings: LocalEmbeddingSetupOptions = LocalEmbeddingSetupOptions()
    ) async throws -> AgentSettingsManifest {
        let selection = try await promptMemoryEmbeddingSettings(
            existingSettings: manifest?.memoryEmbedding,
            openRouterProposal: openRouterEmbeddingProposal(in: manifest),
            localEmbeddings: localEmbeddings
        )
        return try manifestByUpdatingMemoryEmbedding(
            manifest,
            endpoint: selection.endpoint,
            model: selection.model,
            providerID: selection.providerID,
            localModelID: selection.localModelID
        )
    }

    /// Pure, I/O-free detection of the OpenRouter embedding preset. Returns a
    /// precompiled proposal (endpoint, model, referenced provider ID) only when
    /// a provider configured in `manifest.providers` is OpenRouter; `nil`
    /// otherwise. The first OpenRouter provider is the deterministic selection
    /// the user sees in the menu detail.
    static func openRouterEmbeddingProposal(
        in manifest: AgentSettingsManifest?
    ) -> MemoryEmbeddingOpenRouterProposal? {
        guard let manifest,
              let provider = manifest.providers.first(where: {
                  AgentRemoteProvider.isOpenRouterBaseURL($0.baseURL)
              }) else {
            return nil
        }
        return MemoryEmbeddingOpenRouterProposal(
            endpoint: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsEndpoint,
            model: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsModel,
            providerID: provider.id
        )
    }

    /// Pure menu construction used by the interactive prompt and by tests.
    /// The OpenRouter proposal appears as an immediately visible choice only
    /// when non-nil; default selections are unchanged (BM25-only when nothing
    /// is configured, change endpoint when one exists) to preserve existing UX.
    /// "Use local embeddings" is always offered, right after BM25; it is the
    /// preselected entry when a local model is configured. "Remove embedding
    /// configuration" appears with an endpoint or a local model configured.
    static func memoryEmbeddingSetupMenu(
        existingSettings: AgentMemoryEmbeddingSettingsManifest?,
        openRouterProposal: MemoryEmbeddingOpenRouterProposal?
    ) -> (
        items: [TerminalCheckboxMenuItem<MemoryEmbeddingSetupChoice>],
        defaultChoice: MemoryEmbeddingSetupChoice
    ) {
        let hasEndpoint = existingSettings?.isConfigured == true
        let isLocal = existingSettings?.isLocal == true
        let hasEmbeddings = hasEndpoint || isLocal
        var choices: [TerminalCheckboxMenuItem<MemoryEmbeddingSetupChoice>] = [
            TerminalCheckboxMenuItem(
                value: .bm25Only,
                title: "Use BM25 only",
                detail: hasEmbeddings
                    ? "disable embeddings for memory retrieval"
                    : "memory retrieval stays keyword-only"
            ),
            TerminalCheckboxMenuItem(
                value: .local,
                title: localEmbeddingChoiceTitle,
                detail: isLocal
                    ? localEmbeddingDetail(modelID: existingSettings?.localModelID)
                    : "\(localEmbeddingDetailPrefix) · choose a model"
            )
        ]
        if let openRouterProposal {
            choices.append(
                TerminalCheckboxMenuItem(
                    value: .openRouter,
                    title: "Use OpenRouter embeddings",
                    detail: "\(openRouterProposal.endpoint) · choose a model"
                )
            )
        }
        choices.append(
            TerminalCheckboxMenuItem(
                value: .configureEndpoint,
                title: hasEndpoint ? "Change embedding endpoint" : "Add embedding endpoint",
                detail: existingSettings?.endpoint ?? "enter an HTTP(S) endpoint URL"
            )
        )
        if hasEmbeddings {
            choices.append(
                TerminalCheckboxMenuItem(
                    value: .removeConfiguration,
                    title: "Remove embedding configuration",
                    detail: "disable embeddings and use BM25 only"
                )
            )
        }

        let defaultChoice: MemoryEmbeddingSetupChoice
        if hasEndpoint {
            defaultChoice = .configureEndpoint
        } else if isLocal {
            defaultChoice = .local
        } else {
            defaultChoice = .bm25Only
        }
        return (choices, defaultChoice)
    }

    /// The start of every description of the local choice.
    static let localEmbeddingDetailPrefix = "llama.cpp on this machine"

    /// `llama.cpp on this machine · <model>`: the detail of the local choice
    /// and of the setup summary. A model id that is not in the catalog (the
    /// runtime then uses BM25) is shown as it is, marked unknown.
    static func localEmbeddingDetail(modelID: String?) -> String {
        if let model = LocalEmbeddingCatalog.model(id: modelID) {
            return "\(localEmbeddingDetailPrefix) · \(model.displayName)"
        }
        if let modelID = modelID?.trimmingCharacters(in: .whitespacesAndNewlines), !modelID.isEmpty {
            return "\(localEmbeddingDetailPrefix) · \(modelID) (unknown model)"
        }
        return localEmbeddingDetailPrefix
    }

    /// The "Memory embeddings" menu and its follow-up prompts. Esc on the menu
    /// throws `ZenCODESetupError.cancelled` (the section ends with nothing
    /// staged); Esc on the OpenRouter or local model submenu, on a confirmation
    /// of the local choice, or on the endpoint URL prompt returns to the menu,
    /// and so does a local choice that cannot be completed (a missing
    /// prerequisite, a declined confirmation, a failed build or download).
    /// `selectChoice` and `followUp` replace the menu and the prompts after a
    /// choice in tests; `localEmbeddings` holds the seams of the local choice.
    static func promptMemoryEmbeddingSettings(
        existingSettings: AgentMemoryEmbeddingSettingsManifest?,
        openRouterProposal: MemoryEmbeddingOpenRouterProposal?,
        selectChoice: (
            String,
            [TerminalCheckboxMenuItem<MemoryEmbeddingSetupChoice>],
            MemoryEmbeddingSetupChoice
        ) -> MemoryEmbeddingSetupChoice? = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        },
        followUp: ((MemoryEmbeddingSetupChoice) async throws -> MemoryEmbeddingSetupSelection)? = nil,
        localEmbeddings: LocalEmbeddingSetupOptions = LocalEmbeddingSetupOptions()
    ) async throws -> MemoryEmbeddingSetupSelection {
        let menu = memoryEmbeddingSetupMenu(
            existingSettings: existingSettings,
            openRouterProposal: openRouterProposal
        )
        AgentOutput.standardError.writeString(
            memoryEmbeddingDisclosureNotice + memoryEmbeddingLocalDisclosureNotice
        )
        var selectedChoice = menu.defaultChoice
        while true {
            guard let choice = selectChoice(
                "Memory embeddings",
                menu.items,
                selectedChoice
            ) else {
                throw ZenCODESetupError.cancelled
            }
            selectedChoice = choice
            let selection = try await returningToMenuOnCancel(nil) { () async throws -> MemoryEmbeddingSetupSelection in
                // What the chosen entry opens shows it in its top border.
                try await inSetupFrame(for: choice, in: menu.items) { () async throws -> MemoryEmbeddingSetupSelection in
                    if let followUp {
                        return try await followUp(choice)
                    }
                    return try await memoryEmbeddingSelection(
                        for: choice,
                        existingSettings: existingSettings,
                        openRouterProposal: openRouterProposal,
                        localEmbeddings: localEmbeddings
                    )
                }
            }
            if let selection {
                return selection
            }
        }
    }

    /// The prompts that follow one choice of the "Memory embeddings" menu.
    private static func memoryEmbeddingSelection(
        for choice: MemoryEmbeddingSetupChoice,
        existingSettings: AgentMemoryEmbeddingSettingsManifest?,
        openRouterProposal: MemoryEmbeddingOpenRouterProposal?,
        localEmbeddings: LocalEmbeddingSetupOptions
    ) async throws -> MemoryEmbeddingSetupSelection {
        switch choice {
        case .bm25Only, .removeConfiguration:
            return MemoryEmbeddingSetupSelection(endpoint: nil)
        case .local:
            return try await localEmbeddingSelection(
                existingSettings: existingSettings,
                options: localEmbeddings
            )
        case .openRouter:
            guard let openRouterProposal else {
                throw ZenCODESetupError.invalidMemoryEmbeddingEndpoint
            }
            let catalog = await loadOpenRouterEmbeddingModels()
            let modelMenu = openRouterEmbeddingModelMenu(
                models: catalog.models,
                existingSettings: existingSettings,
                defaultModel: openRouterProposal.model
            )
            guard let defaultModel = modelMenu.defaultChoice else {
                throw ZenCODESetupError.invalidMemoryEmbeddingEndpoint
            }
            let model = try promptMenuChoice(
                title: "OpenRouter embedding model",
                items: modelMenu.items,
                selected: defaultModel
            )
            return MemoryEmbeddingSetupSelection(
                endpoint: openRouterProposal.endpoint,
                model: model,
                providerID: openRouterProposal.providerID
            )
        case .configureEndpoint:
            let endpoint = try promptValidatedMemoryEmbeddingEndpoint(
                defaultValue: existingSettings?.endpoint
            )
            // The manual endpoint flow is deliberately endpoint-only: provider
            // presets (model/providerID) are applied only through their
            // dedicated menu choice, so a manual endpoint edit never forwards
            // the referenced provider's API key to a different host. The
            // existing model/provider reference is therefore not carried over.
            return MemoryEmbeddingSetupSelection(endpoint: endpoint)
        }
    }

    static func promptValidatedMemoryEmbeddingEndpoint(
        defaultValue: String?
    ) throws -> String {
        while true {
            let endpoint = try promptString(
                "Embedding endpoint URL",
                defaultValue: defaultValue,
                allowEmpty: false,
                help: "Enter a non-empty absolute http:// or https:// endpoint URL. ZenCODE validates only the URL format here and does not connect to it."
            )
            if let normalized = AgentMemoryEmbeddingSettingsManifest.normalizedEndpoint(endpoint) {
                return normalized
            }
            AgentOutput.standardError.writeString(
                "Embedding endpoint must be a non-empty absolute http:// or https:// URL without embedded credentials.\n"
            )
        }
    }

    /// Pure manifest transition used by setup and tests. Passing `nil` disables
    /// embeddings (persists ``AgentMemoryEmbeddingSettingsManifest/disabled``),
    /// which forces BM25-only retrieval and suppresses the legacy environment
    /// fallback. A non-nil endpoint enables the provider, optionally carrying a
    /// model identifier and a provider ID reference for API-key reuse. A
    /// non-nil `localModelID`, an id of ``LocalEmbeddingCatalog``, persists the
    /// local state (`{"local": {"model": "<id>"}}`) and wins over the other
    /// arguments, which a local selection leaves `nil`; an id that is not in
    /// the catalog throws `ZenCODESetupError.invalidChoice`. No I/O or network
    /// work.
    static func manifestByUpdatingMemoryEmbedding(
        _ manifest: AgentSettingsManifest?,
        endpoint: String?,
        model: String? = nil,
        providerID: String? = nil,
        localModelID: String? = nil
    ) throws -> AgentSettingsManifest {
        let memoryEmbedding: AgentMemoryEmbeddingSettingsManifest
        if let localModelID {
            guard let localModel = LocalEmbeddingCatalog.model(id: localModelID) else {
                throw ZenCODESetupError.invalidChoice(localModelID)
            }
            memoryEmbedding = AgentMemoryEmbeddingSettingsManifest(
                local: AgentMemoryEmbeddingLocalSettingsManifest(model: localModel.id)
            )
        } else if let endpoint {
            guard let settings = AgentMemoryEmbeddingSettingsManifest.validated(
                endpoint: endpoint,
                model: model,
                providerID: providerID
            ) else {
                throw ZenCODESetupError.invalidMemoryEmbeddingEndpoint
            }
            memoryEmbedding = settings
        } else {
            memoryEmbedding = .disabled
        }

        return AgentSettingsManifest(
            version: manifest?.version ?? AgentSettingsManifest.currentVersion,
            providers: manifest?.providers ?? [],
            models: manifest?.models ?? [],
            selectedModelID: manifest?.selectedModelID,
            selectedThinkingSelection: manifest?.selectedThinkingSelection,
            telegram: manifest?.telegram,
            voice: manifest?.voice,
            remoteAPIKeysByProviderID: manifest?.remoteAPIKeysByProviderID ?? [:],
            localExecAllowedCommands: manifest?.localExecAllowedCommands ?? [],
            chatGPTSubscriptionCredentials: manifest?.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: manifest?.anthropicSubscriptionCredentials,
            subscriptionAccounts: manifest?.subscriptionAccounts,
            responseLanguage: manifest?.responseLanguage,
            memoryEmbedding: memoryEmbedding,
            usageStatisticsEnabled: manifest?.usageStatisticsEnabled ?? false,
            diagnosticLogLevel: manifest?.diagnosticLogLevel
        )
    }

    /// What the "Memory embeddings" row of the setup menu and summary shows:
    /// `not configured`, `BM25 only`, the endpoint (with its model), or
    /// ``localEmbeddingDetail(modelID:)`` for a local model.
    static func memoryEmbeddingSetupDetail(
        _ manifest: AgentSettingsManifest?
    ) -> String {
        if let settings = manifest?.memoryEmbedding {
            if settings.isLocal {
                return localEmbeddingDetail(modelID: settings.localModelID)
            }
            if settings.isExplicitlyDisabled {
                return "BM25 only"
            }
            if let endpoint = settings.endpoint {
                if let model = settings.model {
                    return "\(endpoint) · \(model)"
                }
                return endpoint
            }
            return "BM25 only"
        }
        return "not configured"
    }
}
