//
//  SwiftBundledFeatureCatalog+Host.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  What the bundled features ask of the host: the single place that reads the
//  `host` blocks of the catalog and combines them with those of the installed
//  manifests.
//

import Foundation
import ToolCore
import ZenPackageMetadata

extension SwiftBundledFeatureCatalog {
    /// The declaration in force for a feature: that of its installed manifest,
    /// or else that of the catalog, so that a feature installed before the
    /// `host` block existed uses the catalog's.
    ///
    /// Profiles, services, usage descriptions, support directories and the
    /// file access of the tools always come from the catalog: an installed
    /// manifest cannot change an agent's instructions, what the host calls on
    /// its own, the application's permissions, what a cleanup deletes, or how
    /// calls are presented.
    package static func host(
        forFeatureID id: String,
        manifestHost: SwiftFeatureHostDeclaration? = nil
    ) -> SwiftFeatureHostDeclaration? {
        let catalogHost = entries.first { $0.metadata.id == id }?.host
        guard let manifestHost else {
            return catalogHost
        }
        return SwiftFeatureHostDeclaration(
            selectionAliases: manifestHost.selectionAliases,
            legacyIDs: manifestHost.legacyIDs,
            consentRequiredTools: manifestHost.consentRequiredTools,
            liveFrameTools: manifestHost.liveFrameTools,
            services: catalogHost?.services ?? [],
            profiles: catalogHost?.profiles ?? [],
            applicationUsageDescriptions: catalogHost?.applicationUsageDescriptions ?? [:],
            supportDirectories: catalogHost?.supportDirectories ?? [],
            toolFileAccess: catalogHost?.toolFileAccess ?? [:]
        )
    }

    // MARK: - Consent

    /// Every tool the catalog wants the user's consent for, whether or not its
    /// feature is installed and whoever provides a tool with that name.
    package static let consentRequiredToolNames = Set(
        entries.flatMap { $0.host?.consentRequiredTools ?? [] }
    )

    /// ``consentRequiredToolNames`` and the tools that `bundles` declare. The
    /// union is fail-closed: a manifest can add a tool, never take out one of
    /// the catalog. A manifest adds only a tool its own feature serves, so a
    /// misspelled or foreign name gates no other feature's tool.
    package static func consentRequiredToolNames(including bundles: [SwiftFeatureBundle]) -> Set<String> {
        consentRequiredToolNames.union(bundles.flatMap { bundle in
            (bundle.host?.consentRequiredTools ?? []).filter(bundle.contains(toolName:))
        })
    }

    // MARK: - Presentation

    /// The file access of the tools the catalog declares one for, by tool name.
    ///
    /// Presentation only: it stands in for the contract of a call that carries
    /// none, such as a replayed one or one of a feature installed before the
    /// contracts. Consent and memory read the contract alone.
    package static let toolFileAccess: [String: ToolFileAccess] = entries.reduce(into: [:]) { result, entry in
        result.merge(entry.host?.toolFileAccess ?? [:]) { first, _ in first }
    }

    // MARK: - Profiles

    /// What one feature adds to the recommended profile of a role.
    package struct ProfileContribution: Hashable, Sendable {
        package let featureID: String
        package let section: String?
        package let instructions: String?
    }

    /// The features in the default tools of the recommended profile of `role`,
    /// sorted by id, with the instructions they add to it.
    ///
    /// By default only the features that run on this platform are listed,
    /// which is what the default tools need. The recommended instructions are
    /// the same on every platform: compose them with
    /// `includingUnsupportedPlatforms: true`.
    package static func profileContributions(
        for role: AgentProfileRole,
        includingUnsupportedPlatforms: Bool = false
    ) -> [ProfileContribution] {
        entries.flatMap { entry -> [ProfileContribution] in
            guard includingUnsupportedPlatforms
                || SwiftFeatureRuntime.isOptionalFeatureSupportedOnCurrentPlatform(metadata: entry.metadata) else {
                return []
            }
            return (entry.host?.profiles ?? [])
                .filter { $0.role == role.rawValue }
                .map {
                    ProfileContribution(
                        featureID: entry.metadata.id,
                        section: $0.section,
                        instructions: $0.instructions
                    )
                }
        }
    }

    // MARK: - Application and support directory

    /// The `Info.plist` usage descriptions the features need, by key. The
    /// first feature by id wins when two declare the same key.
    package static let applicationUsageDescriptions: [String: String] = entries.reduce(into: [:]) { result, entry in
        result.merge(entry.host?.applicationUsageDescriptions ?? [:]) { first, _ in first }
    }

    /// The directories the features keep in the support directory. They are
    /// listed whether or not the feature is installed: its data outlives it.
    package static let supportDirectories: [SwiftFeatureHostDeclaration.SupportDirectory] =
        entries.flatMap { $0.host?.supportDirectories ?? [] }

    // MARK: - Services

    /// A service and the feature that provides it.
    package struct ServiceProvider: Hashable, Sendable {
        package let featureID: String
        package let service: SwiftFeatureHostDeclaration.Service
    }

    /// The services of `kind` offered by `bundles`.
    /// `SwiftFeatureRuntime.defaultFeatureBundles()`, the default, holds only
    /// the features that are installed, built and enabled. Each one offers what
    /// its declaration in force says, whose services are those of the catalog;
    /// `declaredBy` replaces it.
    package static func serviceProviders(
        ofKind kind: String,
        in bundles: [SwiftFeatureBundle] = SwiftFeatureRuntime.defaultFeatureBundles(),
        declaredBy declaration: (SwiftFeatureBundle) -> SwiftFeatureHostDeclaration? = { $0.host }
    ) -> [ServiceProvider] {
        bundles.flatMap { serviceProviders(ofKind: kind, featureID: $0.id, host: declaration($0)) }
    }

    /// The services of `kind` the catalog knows, installed or not: what a
    /// message can suggest installing when no feature provides one.
    package static func catalogServiceProviders(ofKind kind: String) -> [ServiceProvider] {
        entries.flatMap { serviceProviders(ofKind: kind, featureID: $0.metadata.id, host: $0.host) }
    }

    private static func serviceProviders(
        ofKind kind: String,
        featureID: String,
        host: SwiftFeatureHostDeclaration?
    ) -> [ServiceProvider] {
        (host?.services ?? [])
            .filter { $0.kind == kind }
            .map { ServiceProvider(featureID: featureID, service: $0) }
    }
}
