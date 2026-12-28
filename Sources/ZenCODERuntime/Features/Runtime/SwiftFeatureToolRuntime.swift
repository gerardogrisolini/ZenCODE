//
//  SwiftFeatureToolRuntime.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import FeatureKit
import Foundation
import Synchronization
import ToolCore

public actor SwiftFeatureRuntime {
    public static let featurePackageToolsAllowedName = "feature.tools"
    public static let generatedSwiftToolsVersion = "6.4"

    public static func isFeatureManagementToolName(_ toolName: String) -> Bool {
        switch toolName {
        case "feature.list",
             "feature.enable",
             "feature.disable",
             "feature.delete",
             "feature.edit",
             "feature.update",
             "feature.reload",
             "feature.validate",
             "feature.build",
             "feature.scaffold",
             "feature.promote",
             "feature.install":
            return true
        default:
            return false
        }
    }

    let explicitFeatures: [SwiftFeatureBundle]?
    let featureSearchRoots: [URL]?
    let fileManager: FileManager
    var features: [SwiftFeatureBundle]
    var runtimeDiscoveredToolsByFeatureID: [String: [ToolDescriptor]] = [:]
    /// ``consentRequiredToolNames`` and the revision it was computed for.
    var knownConsentRequiredToolNames: (catalogRevision: UInt64, names: Set<String>)?
    /// Child processes are owned by this actor, so a runtime injected into a
    /// sub-agent retains the same feature connection for the entire root
    /// session. Only bundles that explicitly opt in create an entry here.
    var persistentProcessesByFeatureID: [String: FeaturePersistentProcess] = [:]
    /// Actor methods are reentrant while a child shuts down. Gate process
    /// creation so a concurrent invocation cannot resurrect a session during
    /// reload or after terminal runtime shutdown.
    var acceptsPersistentProcessRequests = true
    var persistentProcessesWereShutDown = false
    var persistentProcessReloadCount = 0
    /// Feature IDs whose installation is currently in progress. Because actor
    /// methods are reentrant at suspension points, two concurrent calls for the
    /// same feature ID could race on staging directories and publication. The
    /// second concurrent call is rejected with a clear error instead.
    var inProgressInstallations: Set<String> = []
    /// Builder exposures, keyed by the ID of the session that delegated the
    /// Builder sub-agent with `agent.create`: for each feature those
    /// sub-agents built successfully, the standardized path of the executable
    /// the build produced. A bundle is exposed to the session only while it is
    /// generated and runs that executable (``isExposed(_:sessionID:)``), which
    /// is evaluated on read. Transient: never persisted and
    /// never part of a session snapshot.
    var builderBuiltExecutablePathsBySessionID: [String: [String: String]] = [:]
    /// The exposed feature IDs already announced to each delegating session.
    var announcedExposedFeatureIDsBySessionID: [String: Set<String>] = [:]
    /// Counts the reloads of the feature bundles (``catalogRevision``).
    private nonisolated let catalogRevisionCounter = Mutex<UInt64>(0)
    /// The screen share the features send their frames to. Every persistent
    /// process reports its events here (``persistentProcess(for:)``), where only
    /// those of the feature that serves the open share count, and
    /// ``shutdown()`` closes the share. Read
    /// by the tool executors and the backends that share this runtime, so it is
    /// not isolated to the actor.
    package nonisolated let screenShare = SwiftFeatureScreenShare()
    /// How many times the host asked the feature to stop the capture
    /// (``stopScreenCaptureIfRunning(_:)``), counted when the request is made,
    /// whether or not the feature is running. Internal seam: a test that has no
    /// feature process to run reads it to know the host asked.
    nonisolated let screenCaptureStopRequestCounter = Mutex<Int>(0)
    nonisolated var screenCaptureStopRequestCount: Int {
        screenCaptureStopRequestCounter.withLock { $0 }
    }

    public init(
        features explicitFeatures: [SwiftFeatureBundle]? = nil,
        featureSearchRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) {
        self.explicitFeatures = explicitFeatures
        self.featureSearchRoots = featureSearchRoots
        self.fileManager = fileManager
        if let explicitFeatures {
            self.features = explicitFeatures
        } else {
            self.features = Self.defaultFeatureBundles(
                searchRoots: featureSearchRoots,
                fileManager: fileManager
            )
        }
    }

    deinit {
        let processes = Array(persistentProcessesByFeatureID.values)
        Task(name: "Swift feature runtime deinit shutdown") {
            for process in processes {
                await process.shutdown()
            }
        }
    }

    /// The revision of the feature catalog this runtime loaded: it advances on
    /// every reload of the feature bundles, so every catalog change made in this
    /// process (not by another process) moves it. A chat session reads it
    /// without reaching the actor or the disk, and composes its tools again
    /// when it changed.
    package nonisolated var catalogRevision: UInt64 {
        catalogRevisionCounter.withLock { $0 }
    }

    /// Advances ``catalogRevision``, once the reloaded bundles are in place.
    func advanceCatalogRevision() {
        catalogRevisionCounter.withLock { $0 &+= 1 }
    }

    /// Releases all opt-in feature processes owned by this runtime. Hosts that
    /// manage their own session lifecycle may call this explicitly; deinit also
    /// performs a best-effort shutdown when the shared runtime is released.
    public func shutdown() async {
        persistentProcessesWereShutDown = true
        acceptsPersistentProcessRequests = false
        screenShare.endAll()
        let processes = Array(persistentProcessesByFeatureID.values)
        persistentProcessesByFeatureID.removeAll()
        for process in processes {
            await process.shutdown()
        }
    }

    func persistentProcess(for feature: SwiftFeatureBundle) throws -> FeaturePersistentProcess {
        guard acceptsPersistentProcessRequests else {
            throw FeaturePersistentProcessError(
                kind: .closed,
                message: "Swift feature runtime is not accepting persistent requests."
            )
        }
        if let existing = persistentProcessesByFeatureID[feature.id] {
            return existing
        }
        // A caller may still hold a bundle that a reload replaced: a process of
        // the old executable would then serve the calls of the new one.
        guard features.contains(feature) else {
            throw FeaturePersistentProcessError(
                kind: .unavailable,
                message: "Swift feature '\(feature.id)' changed before it could start."
            )
        }
        // The first request is often the discovery of the tools, before the host
        // knows whether one of them sends events: the handler is always there,
        // and the share drops what does not come from the feature that serves it.
        // It runs synchronously on the process actor and returns at once.
        let screenShare = screenShare
        let featureID = feature.id
        let process = FeaturePersistentProcess(
            executableURL: feature.executableURL,
            workingDirectory: feature.executableURL.deletingLastPathComponent(),
            environment: DeveloperToolEnvironment.processEnvironment(),
            eventHandler: { screenShare.receive($0, from: featureID) }
        )
        persistentProcessesByFeatureID[feature.id] = process
        return process
    }

    /// Whether the process `processID` is the persistent one that runs the
    /// feature `featureID` now: `false` before its first request starts it,
    /// once it exited, and for the process a restart or a reload replaced. A
    /// host that takes connections from its feature can tell it by this from
    /// any other child. It starts nothing and waits for no request: it answers
    /// also while that process serves one.
    public func isPersistentProcess(_ processID: Int32, ofFeature featureID: String) async -> Bool {
        await persistentProcessesByFeatureID[featureID]?.processIdentifier == processID
    }

    func persistentResponse(
        for feature: SwiftFeatureBundle,
        request: FeaturePersistentRequest,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        try await persistentProcess(for: feature).response(to: request, timeout: timeout)
    }
}
