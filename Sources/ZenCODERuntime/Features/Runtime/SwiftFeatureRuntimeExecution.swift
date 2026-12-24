//
//  SwiftFeatureRuntimeExecution.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import FeatureKit
import Foundation
import Synchronization
import ToolCore

extension SwiftFeatureRuntime {
    /// The descriptors of the loaded features relevant to `allowedToolNames`
    /// (see ``SwiftFeatureBundle/isRelevant(allowedToolNames:)``) or exposed
    /// to `sessionID` (see ``isExposed(_:sessionID:)``). An exposed
    /// feature that is not relevant contributes only its exposable tools: no
    /// kernel feature-management or core catalog name. Without a session ID,
    /// or with a nil or empty allowlist, the result is the relevance alone.
    /// Under a read-only grant each feature contributes only the tools that
    /// ``SwiftFeatureRuntime/ToolListing/isAdmittedByReadOnlyGrant(_:)`` admits.
    public func descriptors(
        allowedToolNames: Set<String>? = nil,
        excludingFeatureIDs: Set<String> = [],
        sessionID: String? = nil
    ) async -> [DirectToolDescriptor] {
        var resolvedTools: [ToolDescriptor] = []
        var seenToolNames = Set<String>()
        for feature in features {
            guard let listing = listing(
                of: feature,
                allowedToolNames: allowedToolNames,
                excludingFeatureIDs: excludingFeatureIDs,
                sessionID: sessionID
            ) else {
                continue
            }
            // Runtime discovery invokes the `--list-tools` subprocess and waits
            // for completion, including any feature-owned consent. Only a
            // successful discovery is cached per-feature in
            // `runtimeDiscoveredToolsByFeatureID`, so only the first successful
            // call for each feature incurs the cost; a failed discovery is
            // retried on the next call. When the SwiftFeatureRuntime is shared
            // (parent → subagent), the cache is reused across all sessions.
            let toolList = await toolListing(for: feature)
            appendOwnedTools(
                offered(listing.tools(toolList.tools), from: toolList, allowedToolNames: allowedToolNames),
                of: feature,
                to: &resolvedTools,
                seenToolNames: &seenToolNames
            )
        }

        return ToolDescriptor.canonicalized(resolvedTools).map(DirectToolDescriptor.init)
    }

    /// The descriptors
    /// ``descriptors(allowedToolNames:excludingFeatureIDs:sessionID:)``
    /// resolves, from the tools already known only: it never starts a
    /// feature's tool discovery (`--list-tools`) or the consent it can ask
    /// for. A feature that discovers its tools at runtime contributes the
    /// tools its last successful discovery cached, or only its declared tools
    /// when it has no successful discovery since the runtime was created or
    /// its bundles were reloaded (a failed discovery is not cached).
    public func knownDescriptors(
        allowedToolNames: Set<String>? = nil,
        excludingFeatureIDs: Set<String> = [],
        sessionID: String? = nil
    ) -> [DirectToolDescriptor] {
        var resolvedTools: [ToolDescriptor] = []
        var seenToolNames = Set<String>()
        for feature in features {
            guard let listing = listing(
                of: feature,
                allowedToolNames: allowedToolNames,
                excludingFeatureIDs: excludingFeatureIDs,
                sessionID: sessionID
            ) else {
                continue
            }
            let toolList = knownListing(for: feature)
            appendOwnedTools(
                offered(listing.tools(toolList.tools), from: toolList, allowedToolNames: allowedToolNames),
                of: feature,
                to: &resolvedTools,
                seenToolNames: &seenToolNames
            )
        }

        return ToolDescriptor.canonicalized(resolvedTools).map(DirectToolDescriptor.init)
    }

    /// The IDs of the loaded features whose tools a session allowed
    /// `allowedToolNames` lists: the features
    /// ``descriptors(allowedToolNames:excludingFeatureIDs:sessionID:)``
    /// resolves without a session ID, and discovers when they discover their
    /// tools at runtime. Never starts a feature's tool discovery.
    public func featureIDs(relevantTo allowedToolNames: Set<String>?) -> Set<String> {
        Set(
            features
                .filter { $0.isRelevant(allowedToolNames: allowedToolNames) }
                .map(\.id)
        )
    }

    /// Whether the exposure of `feature` to `sessionID` grants its tools
    /// under `allowedToolNames`: never for an empty allowlist, which grants
    /// nothing (as in `DirectToolExecutor.descriptors`).
    private func exposureGrants(
        _ feature: SwiftFeatureBundle,
        sessionID: String?,
        allowedToolNames: Set<String>?
    ) -> Bool {
        allowedToolNames.map(ReadOnlyToolGrant.toolNames(in:))?.isEmpty != true
            && isExposed(feature, sessionID: sessionID)
    }

    /// How a feature is listed: because it is relevant to the allowlist (all
    /// its tools), or only because it is exposed (its exposable tools).
    private enum FeatureListing {
        case relevant
        case exposed

        func tools(_ featureTools: [ToolDescriptor]) -> [ToolDescriptor] {
            switch self {
            case .relevant:
                return featureTools
            case .exposed:
                return featureTools.filter {
                    SwiftFeatureRuntime.isExposableToolName($0.name)
                }
            }
        }
    }

    private func listing(
        of feature: SwiftFeatureBundle,
        allowedToolNames: Set<String>?,
        excludingFeatureIDs: Set<String>,
        sessionID: String?
    ) -> FeatureListing? {
        guard !excludingFeatureIDs.contains(feature.id) else {
            return nil
        }
        if feature.isRelevant(allowedToolNames: allowedToolNames) {
            return .relevant
        }
        return exposureGrants(
            feature,
            sessionID: sessionID,
            allowedToolNames: allowedToolNames
        ) ? .exposed : nil
    }

    /// Appends the tools of `featureTools` whose name is not listed yet and
    /// that `feature` executes (``owns(_:toolName:)``).
    private func appendOwnedTools(
        _ featureTools: [ToolDescriptor],
        of feature: SwiftFeatureBundle,
        to resolvedTools: inout [ToolDescriptor],
        seenToolNames: inout Set<String>
    ) {
        for tool in ToolDescriptor.canonicalized(featureTools)
        where seenToolNames.insert(tool.name).inserted
            && owns(feature, toolName: tool.name) {
            // Execution resolves the first feature containing a name, even
            // when only a later duplicate is relevant to the allowlist. Do
            // not publish that later descriptor with an owner that cannot
            // execute it.
            resolvedTools.append(tool)
        }
    }

    /// Whether `feature` executes `toolName`: execution resolves the first
    /// loaded feature that contains the name.
    func owns(_ feature: SwiftFeatureBundle, toolName: String) -> Bool {
        features.first(where: { $0.contains(toolName: toolName) })?.id == feature.id
    }

    /// Whether `toolName` is a tool of a loaded feature that is relevant to
    /// `allowedToolNames` or exposed to `sessionID`. A tool allowed only
    /// through the exposure must be an exposable name, and an empty allowlist
    /// allows nothing through it (see
    /// ``descriptors(allowedToolNames:excludingFeatureIDs:sessionID:)``).
    ///
    /// The restriction of a read-only grant is not applied here: it needs the
    /// tools of the feature, so the consent gate applies it once they are read.
    public func featureToolIsAllowed(
        toolName: String,
        allowedToolNames: Set<String>?,
        sessionID: String? = nil
    ) -> Bool {
        // Kernel feature-management commands are never feature-owned, even if
        // an invalid manifest advertises the broad `feature.` prefix.
        guard !Self.isFeatureManagementToolName(toolName) else {
            return false
        }
        guard let feature = features.first(where: { $0.contains(toolName: toolName) }) else {
            return false
        }
        if feature.isRelevant(allowedToolNames: allowedToolNames) {
            return true
        }
        return exposureGrants(
            feature,
            sessionID: sessionID,
            allowedToolNames: allowedToolNames
        ) && Self.isExposableToolName(toolName)
    }

    /// What the model reads when a call is stopped because the tools changed
    /// after its consent was decided.
    static let catalogChangedMessage =
        "The available tools changed before this call could start, so it was not run. Try again."

    /// Runs `toolCall` with the feature that executes its name; `nil` when no
    /// feature does. `declaration` is what the consent of the call was decided
    /// on: when the catalog changed since, the call does not run, because
    /// another feature, or another version of the same one, could now serve it.
    /// `acceptsEvents` tells the feature that the host takes the events of the
    /// call, and `eventStreamID` names the capture they belong to.
    func executeResultIfAvailable(
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        declaration: SwiftFeatureToolDeclaration? = nil,
        hostGatedToolName: String? = nil,
        acceptsEvents: Bool = false,
        eventStreamID: UUID? = nil
    ) async throws -> SwiftFeatureInvocationResult? {
        if let declaration, declaration.catalogRevision != catalogRevision {
            throw DirectToolError.toolFailed(Self.catalogChangedMessage)
        }
        guard let feature = features.first(where: { $0.contains(toolName: toolCall.name) }) else {
            return nil
        }

        if feature.supportsPersistentSession {
            let responseData: Data
            do {
                responseData = try await persistentResponse(
                    for: feature,
                    request: FeaturePersistentRequest(
                        operation: .invoke,
                        toolName: toolCall.name,
                        workingDirectoryPath: workingDirectory.path,
                        inputData: Data(toolCall.argumentsJSON.utf8),
                        hostGatedToolName: hostGatedToolName,
                        hostAcceptsEvents: acceptsEvents ? true : nil,
                        eventStreamID: eventStreamID
                    ),
                    timeout: feature.invocationTimeoutSeconds ?? 60
                )
            } catch let error as FeaturePersistentProcessError where error.kind == .timedOut {
                throw DirectToolError.timedOut(
                    "Swift feature '\(feature.id)' timed out.\n\(error.localizedDescription)"
                )
            }
            return try Self.invocationResult(responseData, feature: feature)
        }

        let result = try await AsyncProcessRunner.run(
            executableURL: feature.executableURL,
            arguments: [
                "--invoke",
                toolCall.name,
                "--working-directory",
                workingDirectory.path
            ],
            workingDirectory: workingDirectory,
            environment: DeveloperToolEnvironment.processEnvironment(),
            stdinData: Data(toolCall.argumentsJSON.utf8),
            timeout: feature.invocationTimeoutSeconds ?? 60
        )
        return try Self.invocationResult(result, feature: feature)
    }

    /// Asks the feature that serves `capture` to stop capturing the screen, through
    /// the tool that started it, for a share the host has just closed (the session
    /// ended, the executor shut down, or a start failed): the capture would
    /// otherwise run to its own deadline with nobody reading it.
    ///
    /// It never starts the feature: the request is sent only to a persistent
    /// process that is running at that moment
    /// (``FeaturePersistentProcess/response(to:timeout:startingProcess:)`` with
    /// `startingProcess: false`, so a child that exited between the check of the
    /// runtime and the request is not started again either). A process that was
    /// never started, or already exited, has no capture to stop. A delayed stop
    /// targets only the retired capture, even if a new share is already open.
    /// The feature ignores a mismatched ID. Errors are ignored: the feature
    /// ends the capture on its deadline anyway.
    func stopScreenCaptureIfRunning(_ capture: SwiftFeatureScreenShare.Capture) async {
        screenCaptureStopRequestCounter.withLock { $0 += 1 }
        guard acceptsPersistentProcessRequests,
              let process = persistentProcessesByFeatureID[capture.source.featureID]
        else {
            return
        }
        _ = try? await process.response(
            to: FeaturePersistentRequest(
                operation: .invoke,
                toolName: capture.source.toolName,
                inputData: Data(#"{"action":"stop"}"#.utf8),
                hostGatedToolName: nil,
                hostAcceptsEvents: true,
                eventStreamID: capture.id
            ),
            timeout: 10,
            startingProcess: false
        )
    }

    public func featureStatuses(
        includeTools: Bool = true,
        includeDisabled: Bool = true,
        discoverRuntimeTools: Bool = false
    ) async -> [SwiftFeatureStatus] {
        var statuses = explicitFeatures == nil
            ? Self.defaultFeatureRecords(
                searchRoots: featureSearchRoots,
                fileManager: fileManager
            ).map { Self.status(from: $0, tools: includeTools ? $0.tools.map(\.name) : []) }
            : features.map {
                Self.status(
                    from: $0,
                    available: fileManager.isExecutableFile(atPath: $0.executableURL.path),
                    tools: includeTools ? $0.tools.map(\.name) : []
                )
            }

        if includeTools && discoverRuntimeTools {
            for feature in features {
                let tools = await tools(for: feature).map(\.name)
                guard let index = statuses.firstIndex(where: { $0.id == feature.id }) else {
                    continue
                }
                let current = statuses[index]
                statuses[index] = SwiftFeatureStatus(
                    id: current.id,
                    displayName: current.displayName,
                    description: current.description,
                    source: current.source,
                    isCore: current.isCore,
                    adoptedFrom: current.adoptedFrom,
                    editable: current.editable,
                    adoptable: current.adoptable,
                    enabled: current.enabled,
                    available: current.available,
                    executablePath: current.executablePath,
                    manifestPath: current.manifestPath,
                    tools: tools,
                    toolNamePrefixes: current.toolNamePrefixes,
                    toolNameAliases: current.toolNameAliases,
                    discoversToolsAtRuntime: current.discoversToolsAtRuntime,
                    build: current.build,
                    generated: current.generated,
                    issue: current.issue
                )
                statuses[index].hostDeclaration = current.hostDeclaration
            }
        }

        if !includeDisabled {
            statuses = statuses.filter(\.enabled)
        }
        return statuses.sorted { lhs, rhs in
            lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }
}
