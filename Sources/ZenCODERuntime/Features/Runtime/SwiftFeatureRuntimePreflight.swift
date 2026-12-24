//
//  SwiftFeatureRuntimePreflight.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  What the feature that serves a tool declares about it, and the preflight of
//  a call.
//

import FeatureKit
import Foundation
import ToolCore

/// The feature that executes the name of a call, and what the host knows about
/// the tool that name stands for.
struct SwiftFeatureToolDeclaration: Sendable {
    let feature: SwiftFeatureBundle
    /// What the feature declares about the tool; `nil` when it declares nothing
    /// or does not list the name.
    let contract: ToolHostContract?
    /// The feature must answer a preflight before the call: the tool declares it,
    /// or the feature has tools that declare it and does not list this name.
    let requiresPreflight: Bool
    /// The host cannot tell which tool the name stands for, so a call that no
    /// preflight authorizes needs the generic request for consent: the discovery
    /// of the tools failed, or the feature has tools that need consent and does
    /// not list this name, which may be another name of one of them.
    let isUncertain: Bool
    /// The host read the tools of the feature. When it did not, nothing can be
    /// concluded from a missing ``contract``.
    let isListingComplete: Bool
    /// A read-only grant can run the tool
    /// (``SwiftFeatureRuntime/ToolListing/isAdmittedByReadOnlyGrant(_:)``).
    let isAdmittedByReadOnlyGrant: Bool
    /// The revision of the feature catalog this was read from. What it says
    /// holds for a call only while the revision is the same.
    let catalogRevision: UInt64
}

extension SwiftFeatureRuntime {
    /// How long a call of `feature` may take, and how long the consent gate waits
    /// for the feature to list its tools: not less, because it may have to wait
    /// for the user to answer a dialog of the system.
    static func invocationTimeout(for feature: SwiftFeatureBundle) -> TimeInterval {
        let timeout = feature.invocationTimeoutSeconds ?? 60
        return timeout > 0 ? timeout : 60
    }

    /// How long a preflight may take: it has no effects to wait for. The
    /// invocation timeout of the feature applies instead when it is shorter.
    static let maximumPreflightSeconds: TimeInterval = 30

    static func preflightTimeout(for feature: SwiftFeatureBundle) -> TimeInterval {
        min(maximumPreflightSeconds, invocationTimeout(for: feature))
    }

    /// The names of the tools that need the user's consent whoever provides them:
    /// those of the catalog and those the loaded features declare. Computed once
    /// for each ``catalogRevision``.
    var consentRequiredToolNames: Set<String> {
        if let known = knownConsentRequiredToolNames, known.catalogRevision == catalogRevision {
            return known.names
        }
        let names = SwiftBundledFeatureCatalog.consentRequiredToolNames(including: features)
        knownConsentRequiredToolNames = (catalogRevision, names)
        return names
    }

    /// What the consent gate needs to know about a call of `toolName`, read in
    /// one step: what the feature that serves it declares (`nil` when
    /// `servedByFeature` is `false`, or no feature has the name), and whether the
    /// name alone needs the user's consent (``consentRequiredToolNames``).
    func gateFacts(
        forToolNamed toolName: String,
        servedByFeature: Bool
    ) async -> (declaration: SwiftFeatureToolDeclaration?, nameNeedsConsent: Bool) {
        let nameNeedsConsent = consentRequiredToolNames.contains(toolName)
        return (servedByFeature ? await toolDeclaration(forToolNamed: toolName) : nil, nameNeedsConsent)
    }

    /// The declaration of `toolName` by the feature that executes that name (the
    /// first loaded one that contains it), or `nil` when no feature does. It
    /// discovers the feature's tools when they are not known yet, like
    /// ``descriptors(allowedToolNames:excludingFeatureIDs:sessionID:)``, but for
    /// at most ``invocationTimeout(for:)``: a call must not wait forever.
    func toolDeclaration(forToolNamed toolName: String) async -> SwiftFeatureToolDeclaration? {
        guard let feature = features.first(where: { $0.contains(toolName: toolName) }) else {
            return nil
        }
        let catalogRevision = catalogRevision
        let consentRequired = consentRequiredToolNames
        let listing = await toolListing(for: feature, timeout: Self.invocationTimeout(for: feature))
        // A tool can be both declared in the manifest and listed by the
        // executable. The declaration that requires a preflight wins.
        let named = listing.tools.filter { $0.name == toolName }
        let contracts = named.compactMap(\.hostContract)
        let contract = contracts.first(where: \.requiresPreflight) ?? contracts.first
        let isListed = !named.isEmpty
        let hasPreflights = listing.tools.contains { $0.hostContract?.requiresPreflight == true }
        let hasGatedTools = hasPreflights || consentRequired.contains { feature.contains(toolName: $0) }
        let requiresPreflight = contract?.requiresPreflight == true || (!isListed && hasPreflights)
        return SwiftFeatureToolDeclaration(
            feature: feature,
            contract: contract,
            requiresPreflight: requiresPreflight,
            isUncertain: contract?.requiresPreflight != true
                && (!listing.isComplete || (!isListed && hasGatedTools)),
            isListingComplete: listing.isComplete,
            isAdmittedByReadOnlyGrant: listing.isAdmittedByReadOnlyGrant(toolName),
            catalogRevision: catalogRevision
        )
    }

    /// The preflight of `toolCall`, which the feature of `declaration` must answer
    /// before the call may run in `workingDirectory`.
    ///
    /// Throws when the catalog changed since the declaration was read, because the
    /// feature may have been replaced, and when the feature reports an error, does
    /// not answer in time, or answers with something that is not a preflight; the
    /// call must then not run.
    func preflight(
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        from declaration: SwiftFeatureToolDeclaration
    ) async throws -> FeatureToolPreflight {
        guard declaration.catalogRevision == catalogRevision else {
            throw DirectToolError.toolFailed(Self.catalogChangedMessage)
        }
        let feature = declaration.feature
        let timeout = Self.preflightTimeout(for: feature)
        guard feature.supportsPersistentSession else {
            return try Self.preflight(
                from: try await AsyncProcessRunner.run(
                    executableURL: feature.executableURL,
                    arguments: ["--preflight", toolCall.name, "--working-directory", workingDirectory.path],
                    workingDirectory: workingDirectory,
                    environment: DeveloperToolEnvironment.processEnvironment(),
                    stdinData: Data(toolCall.argumentsJSON.utf8),
                    timeout: timeout
                ),
                feature: feature
            )
        }
        let responseData: Data
        do {
            responseData = try await persistentResponse(
                for: feature,
                request: FeaturePersistentRequest(
                    operation: .preflight,
                    toolName: toolCall.name,
                    workingDirectoryPath: workingDirectory.path,
                    inputData: Data(toolCall.argumentsJSON.utf8)
                ),
                timeout: timeout
            )
        } catch let error as FeaturePersistentProcessError where error.kind == .timedOut {
            throw Self.preflightTimedOut(feature, detail: error.localizedDescription)
        }
        return try Self.preflight(from: responseData, feature: feature)
    }

    private static func preflight(
        from result: AsyncProcessResult,
        feature: SwiftFeatureBundle
    ) throws -> FeatureToolPreflight {
        guard !result.timedOut else {
            throw preflightTimedOut(feature)
        }
        guard result.exitCode == 0 else {
            // A feature that refuses the call prints its error envelope before
            // it exits with a failure status.
            if let response = try? JSONDecoder().decode(FeaturePreflightResponse.self, from: result.stdoutData),
               !response.ok, let message = response.error?.nilIfBlank {
                throw DirectToolError.toolFailed(message)
            }
            throw DirectToolError.processFailed(processFailureMessage(result, feature: feature))
        }
        return try preflight(from: result.stdoutData, feature: feature)
    }

    private static func preflight(
        from responseData: Data,
        feature: SwiftFeatureBundle
    ) throws -> FeatureToolPreflight {
        let response: FeaturePreflightResponse
        do {
            response = try JSONDecoder().decode(FeaturePreflightResponse.self, from: responseData)
        } catch {
            throw DirectToolError.invalidResponse(
                "Swift feature '\(feature.id)' returned an invalid preflight: \(error.localizedDescription)"
            )
        }
        guard response.ok else {
            throw DirectToolError.toolFailed(
                response.error?.nilIfBlank ?? "Swift feature '\(feature.id)' returned an error."
            )
        }
        guard let preflight = response.preflight else {
            throw DirectToolError.invalidResponse(
                "Swift feature '\(feature.id)' returned an invalid preflight: it is missing."
            )
        }
        return preflight
    }

    private static func preflightTimedOut(
        _ feature: SwiftFeatureBundle,
        detail: String? = nil
    ) -> DirectToolError {
        .timedOut(
            (["Swift feature '\(feature.id)' timed out before the call could start."] + [detail].compactMap(\.self))
                .joined(separator: "\n")
        )
    }
}
