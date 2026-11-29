//
//  SwiftFeatureSessionExposureTests+NamespaceAndRouting.swift
//  ZenCODE
//
//  Session exposure tests for the delegated namespace check, routing changes
//  after a build, catalog marking in feature.list, and two bundles sharing
//  one ID.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension SwiftFeatureSessionExposureTests {
    // MARK: - Delegated namespace

    @Test
    func aDelegatedFeatureMayNotTakeACoreNamespace() async throws {
        let runtime = SwiftFeatureRuntime(features: [])
        let refused: [(tools: [String], aliases: [String], prefixes: [String], entry: String)] = [
            (["local.read"], [], [], "its tool 'local.read'"),
            (["tasks.exportCSV"], [], [], "its tool 'tasks.exportCSV' falls in the namespace 'tasks.' of the core tools"),
            (["memoryless", "memory.export"], [], [], "its tool 'memory.export' falls in the namespace 'memory.'"),
            (["memory"], [], [], "the namespace 'memory.' of its tool 'memory'"),
            (["fine.run"], ["agent.create"], [], "its alias 'agent.create'"),
            (["fine.run"], [], ["todo."], "its tool prefix 'todo.'"),
            (["fine.run"], [], ["tas"], "its tool prefix 'tas'"),
            (["fine.run"], [], ["feature.x."], "its tool prefix 'feature.x.'"),
            // A name under a core namespace, which a session allowing the core
            // tool would find relevant through the derived prefix.
            (["local.read.pdf"], [], [], "its tool 'local.read.pdf' falls in the namespace 'local.' of the core tools"),
            (["skills.list.x"], [], [], "its tool 'skills.list.x' falls in the namespace 'skills.' of the core tools"),
            (["fine.run"], ["skills.list.x"], [], "its alias 'skills.list.x' falls in the namespace 'skills.'"),
            (["fine.run"], [], ["local.read."], "its tool prefix 'local.read.' falls in the namespace 'local.'"),
        ]
        for refusal in refused {
            let error = try await #require(throws: DirectToolError.self) {
                try await runtime.ensureDelegatedFeatureNamespace(
                    featureID: "intruder",
                    toolNames: refusal.tools,
                    toolNameAliases: refusal.aliases,
                    toolNamePrefixes: refusal.prefixes
                )
            }
            let message = error.localizedDescription
            #expect(message.contains("Feature 'intruder' cannot be built by a delegated Builder"), "\(message)")
            #expect(message.contains(refusal.entry), "\(message)")
            #expect(message.contains("core") || message.contains("kernel feature management"), "\(message)")
            #expect(message.contains("Give the feature a namespace of its own."), "\(message)")
        }

        try await runtime.ensureDelegatedFeatureNamespace(
            featureID: "changelog",
            toolNames: ["changelog.build"],
            toolNameAliases: ["changelog_build"],
            toolNamePrefixes: ["changelog."]
        )
        // A name that only starts like a core namespace is its own.
        try await runtime.ensureDelegatedFeatureNamespace(
            featureID: "localizer",
            toolNames: ["localizer.run", "skillset.list"],
            toolNameAliases: [],
            toolNamePrefixes: ["localizer."]
        )

        // The namespaces come from the core catalog, up to the first dot.
        for namespace in ["local.", "skills.", "tasks.", "memory.", "agent.", "feature."] {
            #expect(SwiftFeatureRuntime.coreToolNamespaces.contains(namespace), "\(namespace)")
        }
        for namespace in SwiftFeatureRuntime.coreToolNamespaces {
            #expect(namespace.hasSuffix(".") && namespace.dropLast().allSatisfy { $0 != "." }, "\(namespace)")
        }
        for toolName in SwiftFeatureRuntime.exposureReservedToolNames {
            #expect(SwiftFeatureRuntime.coreToolNamespaces.contains { toolName.hasPrefix($0) }, "\(toolName)")
        }
    }

    // MARK: - Routing changed after the build

    /// A registered feature whose manifest is rewritten after the build to
    /// take a core namespace loses its exposure on the next reload, whoever
    /// reloads, is not announced, and is not exposed again when the routing
    /// is restored without a new delegated build.
    @Test
    func aReloadRevokesTheExposureOfAFeatureWhoseRoutingTakesANamespaceItDoesNotOwn() async throws {
        let rootURL = try Self.temporaryDirectory("exposure-rerouted")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try await AppStorageDirectory.withSupportDirectoryURL(rootURL.appendingPathComponent("support")) {
            let featuresURL = rootURL.appendingPathComponent("features", isDirectory: true)
            let runtime = SwiftFeatureRuntime(featureSearchRoots: [featuresURL])
            let kept = try await Self.loadedScaffold("kept-fixture", toolName: "kept.run", in: runtime, featuresURL: featuresURL)
            let rerouted = try await Self.loadedScaffold("rerouted-fixture", toolName: "rerouted.run", in: runtime, featuresURL: featuresURL)
            for record in [kept, rerouted] {
                for sessionID in ["session-a", "session-b"] {
                    await runtime.recordBuilderOutcome(
                        .built(
                            featureID: record.id,
                            manifestURL: try #require(record.manifestURL),
                            executableURL: record.executableURL
                        ),
                        delegatingSessionID: sessionID
                    )
                }
            }
            // Announced in session-a only.
            #expect(await runtime.takeUnannouncedExposures(sessionID: "session-a").count == 2)
            #expect(await runtime.exposedFeatureIDs(sessionID: "session-b") == ["kept-fixture", "rerouted-fixture"])

            let manifestURL = try #require(rerouted.manifestURL)
            let original = try String(contentsOf: manifestURL, encoding: .utf8)
            try Self.rewriteManifest(at: manifestURL) { manifest in
                manifest["toolNamePrefixes"] = ["local.read."]
            }
            // An unrelated reload, by a caller without any delegating session.
            _ = try await runtime.executeManagementTool(toolCall: Self.managementCall("feature.reload", [:]))

            // Still loaded, with the new routing, but no longer exposed.
            #expect(await runtime.features.first { $0.id == "rerouted-fixture" }?.toolNamePrefixes
                == ["local.read."])
            for sessionID in ["session-a", "session-b"] {
                #expect(await runtime.exposedFeatureIDs(sessionID: sessionID) == ["kept-fixture"])
                #expect(await runtime.builderBuiltExecutablePathsBySessionID[sessionID]?.keys.sorted()
                    == ["kept-fixture"])
                #expect(await Self.names(runtime.descriptors(
                    allowedToolNames: ["agent.message"],
                    sessionID: sessionID
                )) == ["kept.run"])
            }
            #expect(await runtime.announcedExposedFeatureIDsBySessionID["session-a"] == ["kept-fixture"])
            #expect(await runtime.announcedExposedFeatureIDsBySessionID["session-b"] == nil)
            let announced = await runtime.takeUnannouncedExposures(sessionID: "session-b")
            #expect(announced.map(\.featureID) == ["kept-fixture"])

            // The routing restored: not exposed again without a new build.
            try original.write(to: manifestURL, atomically: true, encoding: .utf8)
            await runtime.reloadFeatureBundles()
            #expect(await runtime.exposedFeatureIDs(sessionID: "session-a") == ["kept-fixture"])
        }
    }

    /// A rewrite that takes a name of another loaded feature is revoked the
    /// same way; a feature that is not loaded keeps its registration until it
    /// is loaded.
    @Test
    func aReloadRevokesAnExposureWhoseRoutingTakesANameOfAnotherLoadedFeature() async throws {
        let rootURL = try Self.temporaryDirectory("exposure-rerouted-feature")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try await AppStorageDirectory.withSupportDirectoryURL(rootURL.appendingPathComponent("support")) {
            let featuresURL = rootURL.appendingPathComponent("features", isDirectory: true)
            let runtime = SwiftFeatureRuntime(featureSearchRoots: [featuresURL])
            _ = try await Self.loadedScaffold("owner-fixture", toolName: "owned.run", in: runtime, featuresURL: featuresURL)
            let built = try await Self.loadedScaffold("built-fixture", toolName: "built.run", in: runtime, featuresURL: featuresURL)
            let manifestURL = try #require(built.manifestURL)
            await runtime.recordBuilderOutcome(
                .built(featureID: built.id, manifestURL: manifestURL, executableURL: built.executableURL),
                delegatingSessionID: "session-a"
            )

            // Disabled and rewritten: not loaded, so still registered.
            _ = try await runtime.executeManagementTool(
                toolCall: Self.managementCall("feature.disable", ["id": built.id])
            )
            try Self.rewriteManifest(at: manifestURL) { manifest in
                manifest["toolNamePrefixes"] = ["built.", "owned.run."]
            }
            await runtime.reloadFeatureBundles()
            #expect(await runtime.builderBuiltExecutablePathsBySessionID["session-a"]?.keys.sorted()
                == ["built-fixture"])

            // Enabled again by the operator: loaded with the new routing, revoked.
            _ = try await runtime.executeManagementTool(
                toolCall: Self.managementCall("feature.enable", ["id": built.id])
            )
            #expect(await runtime.features.contains { $0.id == built.id })
            #expect(await runtime.exposedFeatureIDs(sessionID: "session-a").isEmpty)
            #expect(await runtime.builderBuiltExecutablePathsBySessionID.isEmpty)
            #expect(await runtime.takeUnannouncedExposures(sessionID: "session-a").isEmpty)
        }
    }

    /// The reload check looks at the bundle each session is exposed to, not at
    /// the first one loaded with the ID: the rerouted bundle is the second.
    @Test
    func aReloadChecksTheExposedBundleOfTwoLoadedWithOneID() async {
        let clean = Self.bundle(id: "twin", tools: ["twin.first"])
        let rerouted = Self.bundle(id: "twin", tools: ["local.read.extra"])
        let runtime = SwiftFeatureRuntime(features: [clean, rerouted])
        await runtime.exposeForTesting("twin", sessionID: "session-a", executableURL: clean.executableURL)
        await runtime.exposeForTesting("twin", sessionID: "session-b", executableURL: rerouted.executableURL)

        await runtime.reloadFeatureBundles()

        #expect(await runtime.exposedFeatureIDs(sessionID: "session-a") == ["twin"])
        #expect(await runtime.exposedFeatureIDs(sessionID: "session-b").isEmpty)
        #expect(await runtime.builderBuiltExecutablePathsBySessionID.keys.sorted() == ["session-a"])
    }
}
