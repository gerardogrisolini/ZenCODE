//
//  SwiftFeaturePreflightTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The host side of the tool contract: which contract the runtime reads, when a
//  preflight is sent, what stops a call, and how the verification evidence of an
//  invocation reaches its result.
//

import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite
struct SwiftFeaturePreflightTests {
    /// A feature that runs `Fixtures/contract-feature.sh` through a link in its
    /// own folder: the test never executes a file it has just written.
    private struct Fixture {
        let root: URL
        let runtime: SwiftFeatureRuntime

        init(persistent: Bool, timeout: TimeInterval? = nil, tools: [ToolDescriptor] = []) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("contract-feature-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let executable = root.appendingPathComponent("contract-feature")
            let script = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/contract-feature.sh")
            try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: script)
            runtime = SwiftFeatureRuntime(features: [
                SwiftFeatureBundle(
                    id: "contract-feature",
                    executableURL: executable,
                    tools: tools,
                    toolNamePrefixes: ["fixture."],
                    discoversToolsAtRuntime: true,
                    supportsPersistentSession: persistent,
                    invocationTimeoutSeconds: timeout
                )
            ])
        }

        func requests() -> [String] {
            let log = root.appendingPathComponent("requests.log")
            return ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        func preflight(_ toolName: String, _ arguments: [String: Any] = [:]) async throws -> FeatureToolPreflight? {
            guard let declaration = await runtime.toolDeclaration(forToolNamed: toolName),
                  declaration.requiresPreflight else { return nil }
            return try await runtime.preflight(
                toolCall: DirectAgentToolCall(id: "1", name: toolName, argumentsObject: arguments, argumentsJSON: ""),
                workingDirectory: root,
                from: declaration
            )
        }

        func contract(_ toolName: String) async -> ToolHostContract? {
            await runtime.toolDeclaration(forToolNamed: toolName)?.contract
        }

        /// Makes the feature wait before it lists its tools, until the hold is
        /// released.
        func holdTheListing() throws {
            try Data().write(to: root.appendingPathComponent("hold"))
        }

        func releaseTheListing() throws {
            try FileManager.default.removeItem(at: root.appendingPathComponent("hold"))
        }

        func waitForTheListing() async throws {
            try await eventually("the discovery to start") {
                FileManager.default.fileExists(atPath: root.appendingPathComponent("listing").path)
            }
        }
    }

    private static func withFixture(
        persistent: Bool,
        timeout: TimeInterval? = nil,
        tools: [ToolDescriptor] = [],
        _ body: (Fixture) async throws -> Void
    ) async throws {
        let fixture = try Fixture(persistent: persistent, timeout: timeout, tools: tools)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        do {
            try await body(fixture)
        } catch {
            await fixture.runtime.shutdown()
            throw error
        }
        await fixture.runtime.shutdown()
    }

    // MARK: - Contract

    @Test(arguments: [false, true])
    func theContractIsDiscoveredWhenTheToolsAreNotKnownYet(persistent: Bool) async throws {
        try await Self.withFixture(persistent: persistent) { fixture in
            #expect(await fixture.runtime.knownDescriptors().isEmpty)
            #expect(await fixture.contract("fixture.gated") == ToolHostContract(requiresPreflight: true))
            #expect(await fixture.contract("fixture.plain") == ToolHostContract(effect: .observation))
            #expect(await fixture.contract("fixture.verified") == nil)
            #expect(await fixture.contract("fixture.unlisted") == nil)
            #expect(await fixture.contract("other.tool") == nil)
            let descriptor = await fixture.runtime.descriptors().first { $0.name == "fixture.gated" }
            #expect(descriptor?.hostContract == ToolHostContract(requiresPreflight: true))
        }
    }

    /// The two are different: without a contract the feature said that the tool
    /// needs nothing, after a failed discovery it said nothing.
    @Test
    func aFailedDiscoveryIsNoContractAndIsUncertain() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("missing")
        let runtime = SwiftFeatureRuntime(features: [
            SwiftFeatureBundle(
                id: "missing", executableURL: missing, tools: [],
                toolNamePrefixes: ["fixture."], discoversToolsAtRuntime: true
            )
        ])
        let declaration = try #require(await runtime.toolDeclaration(forToolNamed: "fixture.gated"))
        #expect(declaration.contract == nil)
        #expect(declaration.isUncertain && !declaration.isListingComplete)
        #expect(!declaration.requiresPreflight)
    }

    /// A name the feature serves without listing it may be another name of a
    /// gated tool, so the feature must answer for it.
    @Test
    func anUnlistedNameOfAFeatureWithPreflightsIsUncertain() async throws {
        try await Self.withFixture(persistent: false) { fixture in
            let unlisted = try #require(await fixture.runtime.toolDeclaration(forToolNamed: "fixture.alias"))
            #expect(unlisted.contract == nil)
            #expect(unlisted.requiresPreflight && unlisted.isUncertain)
            for (name, requiresPreflight) in [("fixture.gated", true), ("fixture.plain", false)] {
                let listed = try #require(await fixture.runtime.toolDeclaration(forToolNamed: name))
                #expect(listed.requiresPreflight == requiresPreflight)
                #expect(!listed.isUncertain && listed.isListingComplete)
            }
            #expect(await fixture.runtime.toolDeclaration(forToolNamed: "other.tool") == nil)
        }
    }

    /// A discovery that a reload overtakes may come from the replaced
    /// executable: it is not remembered.
    @Test
    func aDiscoveryOvertakenByAReloadIsNotCached() async throws {
        try await Self.withFixture(persistent: false) { fixture in
            let runtime = fixture.runtime
            try fixture.holdTheListing()
            async let overtaken = runtime.toolDeclaration(forToolNamed: "fixture.plain")
            try await fixture.waitForTheListing()
            await runtime.reloadFeatureBundles()
            try fixture.releaseTheListing()

            #expect(await overtaken?.isUncertain == true)
            #expect(await runtime.runtimeDiscoveredToolsByFeatureID.isEmpty)
            #expect(await runtime.toolDeclaration(forToolNamed: "fixture.plain")?.isUncertain == false)
        }
    }

    /// A manifest that promises less than the executable does not win.
    @Test
    func theDeclarationThatRequiresAPreflightWins() async throws {
        let declared = ToolDescriptor(
            name: "fixture.gated", description: "A", inputSchema: "{}", hostContract: ToolHostContract(effect: .observation)
        )
        try await Self.withFixture(persistent: false, tools: [declared]) { fixture in
            #expect(await fixture.contract("fixture.gated")?.requiresPreflight == true)
        }
    }

    // MARK: - A feature that does not list its tools in time

    /// The gate waits for the tools of a feature as long as for one of its calls:
    /// then the discovery failed, and a persistent process that is still busy with
    /// it does not hold the next call.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aDiscoveryThatOutlastsTheInvocationTimeoutFailed(persistent: Bool) async throws {
        try await Self.withFixture(persistent: persistent, timeout: 1) { fixture in
            try fixture.holdTheListing()
            let declaration = try #require(await fixture.runtime.toolDeclaration(forToolNamed: "fixture.plain"))
            #expect(declaration.isUncertain && !declaration.isListingComplete)
            #expect(await fixture.runtime.runtimeDiscoveredToolsByFeatureID.isEmpty)

            if persistent {
                // The feature still does not list its tools, but it runs a call.
                let answer = try await fixture.runtime.persistentResponse(
                    for: declaration.feature,
                    request: FeaturePersistentRequest(operation: .invoke, toolName: "fixture.plain", inputData: Data("{}".utf8)),
                    timeout: 30
                )
                #expect(String(decoding: answer, as: UTF8.self).contains("done"))
            }
            // What the session lists has no such limit: a feature may be asking its
            // user something.
            async let descriptors = fixture.runtime.descriptors()
            try fixture.releaseTheListing()
            #expect(await descriptors.contains { $0.name == "fixture.plain" })
        }
    }

    /// The session is listing the tools, for as long as the feature needs, on the
    /// process a call would use: neither the gate nor the call waits forever, and
    /// the list goes on.
    @Test(.timeLimit(.minutes(1)))
    func aCallDoesNotWaitForeverBehindAnUnlimitedDiscovery() async throws {
        try await Self.withFixture(persistent: true, timeout: 1) { fixture in
            try fixture.holdTheListing()
            async let descriptors = fixture.runtime.descriptors()
            try await fixture.waitForTheListing()

            let declaration = try #require(await fixture.runtime.toolDeclaration(forToolNamed: "fixture.plain"))
            #expect(!declaration.isListingComplete)
            await #expect {
                try await fixture.runtime.executeResultIfAvailable(
                    toolCall: DirectAgentToolCall(
                        id: "1", name: "fixture.plain", argumentsObject: [:], argumentsJSON: "{}"
                    ),
                    workingDirectory: fixture.root,
                    declaration: declaration
                )
            } throws: { error in
                guard case .timedOut = error as? DirectToolError else { return false }
                return true
            }

            try fixture.releaseTheListing()
            #expect(await descriptors.contains { $0.name == "fixture.plain" })
            #expect(fixture.requests().isEmpty)
        }
    }

    // MARK: - A feature replaced after its declaration was read

    @Test(arguments: [false, true])
    func aReplacedFeatureIsNeverAskedForAPreflight(persistent: Bool) async throws {
        try await Self.withFixture(persistent: persistent) { fixture in
            let runtime = fixture.runtime
            let declaration = try #require(await runtime.toolDeclaration(forToolNamed: "fixture.gated"))
            await runtime.reloadFeatureBundles()

            await #expect {
                try await runtime.preflight(
                    toolCall: DirectAgentToolCall(
                        id: "1", name: "fixture.gated", argumentsObject: [:], argumentsJSON: "{}"
                    ),
                    workingDirectory: fixture.root,
                    from: declaration
                )
            } throws: { error in
                error.localizedDescription == SwiftFeatureRuntime.catalogChangedMessage
            }
            // The reload itself asks a running process to shut down.
            #expect(!fixture.requests().contains { $0.hasPrefix("preflight|") })
            #expect(await runtime.persistentProcessesByFeatureID.isEmpty)
        }
    }

    /// Whoever still holds the bundle: the list of the tools goes through every
    /// feature it found when it began.
    @Test
    func aReplacedBundleStartsNoPersistentProcess() async throws {
        try await Self.withFixture(persistent: true) { fixture in
            let runtime = fixture.runtime
            let replaced = try #require(await runtime.features.first)
            await runtime.replaceFeatures([
                SwiftFeatureBundle(
                    id: replaced.id, executableURL: fixture.root.appendingPathComponent("other"), tools: [],
                    toolNamePrefixes: ["fixture."], discoversToolsAtRuntime: true, supportsPersistentSession: true
                )
            ])

            let listing = await runtime.toolListing(for: replaced)
            #expect(!listing.isComplete)
            #expect(await runtime.persistentProcessesByFeatureID.isEmpty)
        }
    }

    // MARK: - Names that need consent

    /// The names are computed once for each revision of the catalog, and again
    /// after a reload that brought another feature.
    @Test
    func theNamesThatNeedConsentFollowTheRevisionOfTheCatalog() async throws {
        func feature(_ name: String) -> SwiftFeatureBundle {
            SwiftFeatureBundle(
                id: "sample", executableURL: URL(fileURLWithPath: "/sample"),
                tools: [ToolDescriptor(name: name, description: "D", inputSchema: "{}")],
                manifestHost: SwiftFeatureHostDeclaration(consentRequiredTools: [name])
            )
        }
        let runtime = SwiftFeatureRuntime(features: [feature("sample.old")])
        #expect(await runtime.gateFacts(forToolNamed: "sample.old", servedByFeature: true).nameNeedsConsent)
        #expect(await runtime.knownConsentRequiredToolNames?.catalogRevision == runtime.catalogRevision)

        await runtime.replaceFeatures([feature("sample.new")])
        let new = await runtime.gateFacts(forToolNamed: "sample.new", servedByFeature: true)
        #expect(new.nameNeedsConsent && new.declaration?.feature.id == "sample")
        // The name needs consent whoever serves it.
        let elsewhere = await runtime.gateFacts(forToolNamed: "sample.new", servedByFeature: false)
        #expect(elsewhere.nameNeedsConsent && elsewhere.declaration == nil)
        #expect(await !runtime.gateFacts(forToolNamed: "sample.old", servedByFeature: true).nameNeedsConsent)
    }

    // MARK: - Preflight

    @Test(arguments: [false, true])
    func thePreflightCarriesTheCallAndReturnsWhatTheFeatureAnswers(persistent: Bool) async throws {
        try await Self.withFixture(persistent: persistent) { fixture in
            let gated = try await fixture.preflight("fixture.gated", ["path": "a b"])
            #expect(
                gated == FeatureToolPreflight(
                    authorization: .operation(title: "Fixture", command: "fixture gated", destructive: true),
                    liveFrames: FeatureLiveFrameUse(requiresActiveCapture: false, mayChangeFrames: true)
                )
            )
            let allowed = try await fixture.preflight("fixture.allowed")
            #expect(allowed == FeatureToolPreflight())
            #expect(fixture.requests() == [
                #"preflight|fixture.gated|\#(fixture.root.path)|{"path":"a b"}"#,
                "preflight|fixture.allowed|\(fixture.root.path)|{}"
            ])
        }
    }

    @Test(arguments: [false, true])
    func aToolThatDoesNotRequireAPreflightIsNeverAsked(persistent: Bool) async throws {
        try await Self.withFixture(persistent: persistent) { fixture in
            for name in ["fixture.plain", "fixture.verified", "other.tool"] {
                let preflight = try await fixture.preflight(name)
                #expect(preflight == nil)
            }
            #expect(fixture.requests().isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func theErrorOfTheFeatureReachesTheCaller(persistent: Bool) async throws {
        try await Self.withFixture(persistent: persistent) { fixture in
            await #expect {
                try await fixture.preflight("fixture.refused")
            } throws: { error in
                guard case let .toolFailed(message) = error as? DirectToolError else { return false }
                return message == "Invalid argument: path."
            }
        }
    }

    @Test(arguments: [false, true], ["fixture.future", "fixture.missing", "fixture.garbage"])
    func anAnswerThatIsNotAPreflightStopsTheCall(persistent: Bool, toolName: String) async throws {
        try await Self.withFixture(persistent: persistent) { fixture in
            await #expect {
                try await fixture.preflight(toolName)
            } throws: { error in
                guard case .invalidResponse = error as? DirectToolError else { return false }
                return true
            }
        }
    }

    @Test(arguments: [false, true])
    func aFeatureThatDoesNotAnswerStopsTheCall(persistent: Bool) async throws {
        try await Self.withFixture(persistent: persistent, timeout: 1) { fixture in
            // The timeout also limits the discovery the consent gate starts, which
            // a loaded machine may not finish in time: only the preflight must
            // time out, so the tools are discovered before, without a limit.
            #expect(await !fixture.runtime.descriptors().isEmpty)
            await #expect {
                try await fixture.preflight("fixture.silent")
            } throws: { error in
                guard case .timedOut = error as? DirectToolError else { return false }
                return true
            }
        }
    }

    @Test(arguments: [
        (nil, 30), (5, 5), (600, 30), (0, 30)
    ] as [(TimeInterval?, TimeInterval)])
    func thePreflightTimeoutNeverExceedsTheInvocationOne(invocation: TimeInterval?, expected: TimeInterval) {
        let feature = SwiftFeatureBundle(
            id: "f", executableURL: URL(fileURLWithPath: "/f"), tools: [], invocationTimeoutSeconds: invocation
        )
        #expect(SwiftFeatureRuntime.preflightTimeout(for: feature) == expected)
    }

    // MARK: - Verification

    @Test(arguments: [false, true])
    func theVerificationReachesTheResultOfTheCallAndAMalformedOneIsIgnored(persistent: Bool) async throws {
        try await withIsolatedSupportDirectory {
            try await Self.withFixture(persistent: persistent) { fixture in
                let executor = DirectToolExecutor(
                    swiftFeatureRuntime: fixture.runtime,
                    subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
                )
                func result(_ toolName: String) async -> DirectAgentToolResult {
                    await executor.execute(
                        sessionID: "session",
                        toolCall: DirectAgentToolCall(id: "1", name: toolName, argumentsObject: [:], argumentsJSON: "{}"),
                        workingDirectory: fixture.root
                    )
                }
                let verified = await result("fixture.verified")
                #expect(verified.output == "done")
                #expect(
                    verified.verification
                        == FeatureInvocationVerification(invocation: "check all", succeeded: true, summary: "passed")
                )
                for name in ["fixture.malformed", "fixture.plain"] {
                    let other = await result(name)
                    #expect(other.status == .completed)
                    #expect(other.output == "done")
                    #expect(other.verification == nil)
                }
            }
        }
    }
}

private extension SwiftFeatureRuntime {
    /// What a reload that finds other bundles does.
    func replaceFeatures(_ replacements: [SwiftFeatureBundle]) {
        features = replacements
        runtimeDiscoveredToolsByFeatureID.removeAll()
        advanceCatalogRevision()
    }
}
