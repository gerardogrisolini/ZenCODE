//
//  SwiftFeatureRuntimeToolDiscovery.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import Foundation
import FeatureKit
import ToolCore

extension SwiftFeatureRuntime {
    /// The tools of a feature and whether the list is the feature's own.
    struct ToolListing {
        let tools: [ToolDescriptor]
        /// `false` when the discovery failed: `tools` are then only those the
        /// manifest declares, and nothing can be concluded from a tool, or a
        /// contract, that is not among them.
        let isComplete: Bool
    }

    func tools(for feature: SwiftFeatureBundle) async -> [ToolDescriptor] {
        await toolListing(for: feature).tools
    }

    /// The tools of `feature`, discovered when they are not known yet. A
    /// discovery that takes longer than `timeout` failed; without a timeout it
    /// has no limit, because a feature may ask for the user's consent while
    /// listing its tools.
    func toolListing(for feature: SwiftFeatureBundle, timeout: TimeInterval? = nil) async -> ToolListing {
        guard feature.discoversToolsAtRuntime else {
            return ToolListing(tools: feature.tools, isComplete: true)
        }

        if let cachedTools = runtimeDiscoveredToolsByFeatureID[feature.id] {
            return ToolListing(tools: cachedTools, isComplete: true)
        }

        // Only a successful discovery is cached (even an empty one: a valid
        // empty response is a success). A failed one (feature unavailable,
        // consent declined, process exited) is not remembered, so it is
        // retried on the next request until it succeeds. Neither is one that a
        // reload overtook, even if it has not finished: the answer may come from
        // the replaced executable.
        let revision = catalogRevision
        guard let discoveredTools = try? await discoverRuntimeTools(feature: feature, timeout: timeout),
              catalogRevision == revision, persistentProcessReloadCount == 0 else {
            return ToolListing(tools: ToolDescriptor.canonicalized(feature.tools), isComplete: false)
        }
        let canonicalTools = ToolDescriptor.canonicalized(feature.tools + discoveredTools)
        runtimeDiscoveredToolsByFeatureID[feature.id] = canonicalTools
        return ToolListing(tools: canonicalTools, isComplete: true)
    }

    /// The tools of `feature` already known, without discovering them: its
    /// cached discovery when it discovers its tools at runtime and has one,
    /// otherwise its declared tools. Never starts a process.
    func knownTools(for feature: SwiftFeatureBundle) -> [ToolDescriptor] {
        guard feature.discoversToolsAtRuntime else {
            return feature.tools
        }
        return runtimeDiscoveredToolsByFeatureID[feature.id] ?? feature.tools
    }

    /// The tools `feature` lists, or `nil` when its one-shot `--list-tools`
    /// exits with a failure status or takes longer than `timeout`.
    /// Persistent-session errors, a timeout included, error frames, and
    /// undecodable responses throw.
    private func discoverRuntimeTools(
        feature: SwiftFeatureBundle,
        timeout: TimeInterval?
    ) async throws -> [ToolDescriptor]? {
        let responseData: Data
        if feature.supportsPersistentSession {
            responseData = try await persistentResponse(
                for: feature,
                request: FeaturePersistentRequest(operation: .listTools),
                timeout: timeout
            )
        } else {
            let result = try await AsyncProcessRunner.run(
                executableURL: feature.executableURL,
                arguments: ["--list-tools"],
                workingDirectory: feature.executableURL.deletingLastPathComponent(),
                environment: DeveloperToolEnvironment.processEnvironment(),
                timeout: timeout
            )
            guard result.exitCode == 0, !result.timedOut else {
                return nil
            }
            responseData = result.stdoutData
        }

        let response = try JSONDecoder().decode(
            FeatureListToolsResponse.self,
            from: responseData
        )
        return response.tools.map(\.toolDescriptor)
    }
}
