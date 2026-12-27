//
//  ZenLiveModels.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The live (realtime voice) models the app can talk with: the configured
//  models the Core runs live, checked on a runner of their own so that no
//  session's backend is replaced.
//

import Foundation
import Observation
import ZenCODECore

/// The usable live models of the app, one list per process
/// (``ZenAppRuntime/liveModels``).
///
/// ``refresh()`` reads the settings again each time, so a model added with
/// `zen --setup` appears without a restart. A model is usable when the Core
/// builds a live backend for it, which it refuses while the provider misses a
/// required API key. The check builds those backends on a runner of its own,
/// without features and refusing every tool, and shuts that runner down when
/// it ends: nothing connects and no feature process starts. Building them can
/// free a loaded local engine that no session uses, so the check runs again
/// only when the settings it depends on changed.
@MainActor
@Observable
public final class ZenLiveModels {
    /// A usable live model.
    public struct Model: Identifiable, Equatable, Sendable {
        /// The ID of its ``AgentSettingsModelManifest``, the one
        /// `ChatSessionController.applyModelSelection(id:)` takes.
        public let id: String
        public let title: String
    }

    /// What one check read.
    private struct CheckResult: Sendable {
        /// A value derived from the settings that decide which models run
        /// live, so that no API key is kept; `nil` when they could not be read.
        let settingsDigest: Int?
        let models: [Model]
        let assistantModelID: Model.ID?
    }

    /// The usable live models, in the order of
    /// ``ChatModelCatalog/sortedModels()``.
    public private(set) var models: [Model] = []

    /// The model Live starts with: the one chosen from the menu while it is
    /// listed, else the default model of the configured Assistant when listed,
    /// else the first one; `nil` while the list is empty.
    public var current: Model? {
        listedModel(chosenID) ?? listedModel(assistantModelID) ?? models.first
    }

    /// The menu choice, kept until the app quits and never saved.
    private(set) var chosenID: Model.ID?
    /// The Assistant's default model, as of the last check.
    private var assistantModelID: Model.ID?

    @ObservationIgnored private let environment: ChatSessionEnvironment
    @ObservationIgnored private var lastCheck: CheckResult?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    /// A ``refresh()`` not served by a check yet.
    @ObservationIgnored private var isCheckRequested = false
    @ObservationIgnored private var isShutDown = false

    init(environment: ChatSessionEnvironment) {
        self.environment = environment
    }

    /// Chooses the model of the menu. An ID that is not listed is ignored.
    public func choose(_ id: Model.ID) {
        guard listedModel(id) != nil, chosenID != id else { return }
        chosenID = id
    }

    /// Takes the choice of `id`, which failed, back to `previous`, unless
    /// another model was chosen since.
    func withdraw(_ id: Model.ID, restoring previous: Model.ID?) {
        guard chosenID == id else { return }
        chosenID = previous
    }

    /// Reads the list again in the background and returns at once. One check
    /// runs at a time: the requests that arrive during one start a single
    /// other one after it. Nothing happens after ``shutdown()``.
    public func refresh() {
        guard !isShutDown else { return }
        isCheckRequested = true
        guard checkTask == nil else { return }
        checkTask = Task { await runRequestedChecks() }
    }

    /// Stops the check and returns once its runner is shut down. A second
    /// call does nothing more.
    func shutdown() async {
        isShutDown = true
        checkTask?.cancel()
        await checkTask?.value
    }

    private func runRequestedChecks() async {
        defer { checkTask = nil }
        while isCheckRequested, !Task.isCancelled {
            isCheckRequested = false
            let result = await Self.check(environment, after: lastCheck)
            // A cancelled check stopped before the end of the list.
            guard !Task.isCancelled else { return }
            lastCheck = result
            if models != result.models {
                models = result.models
            }
            if assistantModelID != result.assistantModelID {
                assistantModelID = result.assistantModelID
            }
        }
    }

    private func listedModel(_ id: Model.ID?) -> Model? {
        models.first { $0.id == id }
    }

    /// Reads the configured models and the Assistant's default one, off the
    /// main actor, and keeps the models that run live: those of `previous`
    /// while the settings are the same.
    @concurrent
    private nonisolated static func check(
        _ environment: ChatSessionEnvironment,
        after previous: CheckResult?
    ) async -> CheckResult {
        let settingsDigest = AgentSettingsManifestStore.load().map {
            var hasher = Hasher()
            hasher.combine($0.providers)
            hasher.combine($0.models)
            hasher.combine($0.remoteAPIKeysByProviderID)
            return hasher.finalize()
        }
        let catalog = ChatModelCatalog(environment: environment)
        let candidates = catalog.sortedModels().filter { $0.kind == .remoteAPI }
        var models: [Model] = []
        if let previous, let settingsDigest, previous.settingsDigest == settingsDigest {
            models = previous.models
        } else if !candidates.isEmpty {
            // A runner has one backend, which each check of a model replaces.
            let runner = ChatSessionRuntimeFactory.makeSessionRunner(
                toolAuthorizationHandler: { _ in false },
                featureRuntime: SwiftFeatureRuntime(features: [])
            )
            for candidate in candidates {
                guard !Task.isCancelled else { break }
                let configuration = AgentCoreSessionConfiguration(
                    sessionID: "zen-app-live-models",
                    modelID: candidate.id,
                    workingDirectory: environment.launchWorkingDirectory,
                    systemPrompt: nil,
                    cacheKey: nil,
                    history: []
                )
                if await runner.supportsRealtimeVoice(configuration: configuration) {
                    models.append(Model(id: candidate.id, title: candidate.displayTitle))
                }
            }
            await runner.shutdown()
        }
        let assistant = try? ZenLiveRuntime.configuredAssistant()
        let assistantModel = catalog.model(matching: assistant?.defaultModelBinding?.modelID)
        return CheckResult(settingsDigest: settingsDigest, models: models, assistantModelID: assistantModel?.id)
    }
}
