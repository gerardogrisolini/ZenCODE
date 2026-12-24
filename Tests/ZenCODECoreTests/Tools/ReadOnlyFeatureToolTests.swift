//
//  ReadOnlyFeatureToolTests.swift
//  ZenCODECoreTests
//
//  The tools of features under the grant of a read-only profile. The feature of
//  `Fixtures/contract-feature.sh` classifies its tools: only `fixture.plain`
//  declares an effect.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ReadOnlyFeatureToolTests {
    private static let reader = AgentProfile(id: "reader", name: "Reader", readOnly: true, role: .reviewer)
    private static let planner = AgentProfile(id: "planning", name: "Planning", role: .planner)
    private static let writer = AgentProfile(id: "writer", name: "Writer", role: .developer)
    private static let marker = ReadOnlyToolGrant.marker

    @Test("A read-only profile and the planner list and run only the reading tools of a classifying feature")
    func classifyingFeature() async throws {
        try await ConsentGateFixture.run { fixture in
            let executor = fixture.executor(answering: true)
            for profile in [Self.reader, Self.planner] {
                let grant = profile.resolvedAllowedToolNames(["fixture."])
                #expect(grant == ["fixture.", Self.marker])
                #expect(await Self.featureToolNames(executor, grant) == ["fixture.plain"])
                #expect(await fixture.runtime.knownDescriptors(allowedToolNames: grant).map(\.name) == ["fixture.plain"])
            }
            let grant = Self.reader.resolvedAllowedToolNames(["fixture."])
            #expect(await fixture.call("fixture.plain", answering: true, allowedToolNames: grant).result.status == .completed)

            // Not listed, and refused as not granted when called all the same:
            // without a contract, with a preflight only, or under another name.
            for name in ["fixture.verified", "fixture.gated", "fixture.alias"] {
                let outcome = await fixture.call(name, answering: true, allowedToolNames: grant)
                Self.expectNotGranted(outcome)
            }
            // An exact name in the grant does not bring a refused tool back: it
            // makes the whole feature relevant, restricted as before.
            let exact = Self.reader.resolvedAllowedToolNames(["fixture.verified"])
            #expect(await Self.featureToolNames(executor, exact) == ["fixture.plain"])
            Self.expectNotGranted(await fixture.call("fixture.verified", answering: true, allowedToolNames: exact))
            // Neither a preflight nor an invocation reached the feature for them.
            #expect(fixture.requests().allSatisfy { $0.hasPrefix("invoke|fixture.plain|") })
            #expect(fixture.invocations().count == 1)

            let unrestricted = Self.writer.resolvedAllowedToolNames(["fixture."])
            #expect(unrestricted == ["fixture."])
            #expect(await Self.featureToolNames(executor, unrestricted).count == 11)
            #expect(await fixture.call("fixture.verified", answering: true, allowedToolNames: unrestricted).result.status == .completed)
        }
    }

    @Test("A feature that classifies no tool keeps them all under a read-only grant")
    func unclassifiedFeature() async throws {
        try await ConsentGateFixture.run(tools: ["fixture.first", "fixture.second"]) { fixture in
            let grant = Self.reader.resolvedAllowedToolNames(["fixture.first"])
            #expect(await Self.featureToolNames(fixture.executor(answering: true), grant) == ["fixture.first", "fixture.second"])
            #expect(await fixture.call("fixture.second", answering: true, allowedToolNames: grant).result.status == .completed)
        }
    }

    @Test("A tool that declares file edits is refused, whatever its effect and in any feature")
    func toolsThatEditFiles() async throws {
        let contracts: [(String, ToolHostContract?)] = [
            ("fixture.read", nil),
            ("fixture.write", ToolHostContract(fileAccess: ToolFileAccess(editsFilesWhen: []))),
            ("fixture.restore", ToolHostContract(fileAccess: ToolFileAccess(editsFilesWhen: ["worktree"]))),
            ("fixture.locate", ToolHostContract(fileAccess: ToolFileAccess(locations: [])))
        ]
        let descriptors = contracts.map { name, contract in
            ToolDescriptor(name: name, description: "D", inputSchema: "{}", hostContract: contract)
        }
        try await ConsentGateFixture.run(descriptors: descriptors) { fixture in
            let grant = Self.reader.resolvedAllowedToolNames(["fixture.read"])
            #expect(await Self.featureToolNames(fixture.executor(answering: true), grant) == ["fixture.locate", "fixture.read"])
            for name in ["fixture.write", "fixture.restore"] {
                Self.expectNotGranted(await fixture.call(name, answering: true, allowedToolNames: grant))
            }
            #expect(fixture.invocations() == [])
        }
        let observingEditor = SwiftFeatureRuntime.ToolListing(
            tools: [ToolDescriptor(
                name: "fixture.write",
                description: "D",
                inputSchema: "{}",
                hostContract: ToolHostContract(effect: .observation, fileAccess: ToolFileAccess(editsFilesWhen: []))
            )],
            isComplete: true
        )
        #expect(!observingEditor.isAdmittedByReadOnlyGrant("fixture.write"))
    }

    @Test("A read-only grant offers and runs nothing of a feature whose tools cannot be read")
    func unreadableListing() async throws {
        let runtime = SwiftFeatureRuntime(features: [SwiftFeatureBundle(
            id: "unlisted-feature",
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            tools: [ToolDescriptor(
                name: "fixture.declared",
                description: "D",
                inputSchema: "{}",
                hostContract: ToolHostContract(effect: .observation)
            )],
            discoversToolsAtRuntime: true
        )])
        let fixture = ConsentGateFixture(root: FileManager.default.temporaryDirectory, runtime: runtime)
        let grant = Self.reader.resolvedAllowedToolNames(["fixture.declared"])

        #expect(await Self.featureToolNames(fixture.executor(answering: true), grant) == [])
        Self.expectNotGranted(await fixture.call("fixture.declared", answering: true, allowedToolNames: grant))
        // Without the restriction the declared tool is offered and reaches its feature.
        #expect(await Self.featureToolNames(fixture.executor(answering: true), ["fixture.declared"]) == ["fixture.declared"])
        #expect(await fixture.call("fixture.declared", answering: true, allowedToolNames: ["fixture.declared"]).result.status == .failed)
        await runtime.shutdown()
    }

    @Test("Sub-agents are restricted by their own profile, or by the one they inherit")
    func subAgentGrants() async throws {
        try await ConsentGateFixture.run { fixture in
            let reader = AgentProfile(id: "reader", name: "Reader", readOnly: true, role: .reviewer, tools: ["fixture."])
            let writer = AgentProfile(id: "writer", name: "Writer", role: .developer, tools: ["fixture."])
            let executor = fixture.executor(answering: true)
            func grant(of profile: AgentProfile, under parent: AgentProfile, _ names: Set<String>) -> Set<String>? {
                SubAgentToolGrant.resolve(
                    parentAllowedToolNames: parent.resolvedAllowedToolNames(names),
                    parentProfileID: parent.id,
                    parentProfileName: parent.name,
                    profile: profile,
                    isTaskBound: false
                )
            }

            let readingChild = try #require(grant(of: reader, under: writer, ["fixture."]))
            #expect(readingChild.contains(Self.marker))
            #expect(await Self.featureToolNames(executor, readingChild) == ["fixture.plain"])

            // Inherited: what the coordinator was granted beyond its profile too.
            let inheriting = try #require(grant(of: reader, under: reader, ["fixture.", "other.tool"]))
            #expect(inheriting.isSuperset(of: ["other.tool", Self.marker]))
            #expect(await Self.featureToolNames(executor, inheriting) == ["fixture.plain"])

            let writingChild = try #require(grant(of: writer, under: reader, ["fixture."]))
            #expect(!writingChild.contains(Self.marker))
            #expect(await Self.featureToolNames(executor, writingChild).count == 11)
        }
    }

    @Test("The marker leaves with the read-only profile, names no tool, and is never shown")
    func marker() async throws {
        let restricted = Self.reader.resolvedAllowedToolNames(["local.read", "local.write"])
        #expect(restricted == ["local.read", Self.marker])
        #expect(Self.reader.resolvedAllowedToolNames(restricted) == restricted)
        #expect(Self.writer.resolvedAllowedToolNames(restricted) == ["local.read"])
        // An empty grant grants nothing, and so it stays.
        #expect(Self.reader.resolvedAllowedToolNames([]) == [])
        #expect(Self.reader.resolvedAllowedToolNames([Self.marker]) == [])
        #expect(!DirectToolExecutor.isAllowed(Self.marker, allowedToolNames: restricted))

        // No prefix of a feature matches it.
        let lookalike = SwiftFeatureBundle(
            id: "lookalike",
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            tools: [],
            toolNamePrefixes: ["policy"]
        )
        #expect(!lookalike.isRelevant(allowedToolNames: restricted))

        try await ChatFixture.run { chat in
            try await ConsentGateFixture.run(tools: ["fixture.plain"]) { fixture in
                let controller = try chat.makeController(featureRuntime: fixture.runtime)
                await controller.selectForTesting(
                    Self.reader,
                    toolKeys: [TerminalToolSelectionCatalog.featurePackageKey(id: "contract-feature")]
                )
                let granted = await controller.selectedAllowedToolNames()
                #expect(granted.contains(Self.marker))
                let shown = await controller.resolvedActiveToolNames(fallbackAllowedToolNames: granted)
                #expect(shown.contains("fixture.plain"))
                #expect(!shown.contains(Self.marker))
                let summary = await controller.activeToolsSummary()
                #expect(summary.groups.map(\.toolCount).reduce(0, +) == shown.count)
                #expect(await controller.toolChoices().items.allSatisfy { $0.id != Self.marker })
            }
        }
    }

    @Test("Only what the read-only grant offers is named as a tool of the session")
    func presentableNames() async throws {
        try await ConsentGateFixture.run { fixture in
            let grant = Self.reader.resolvedAllowedToolNames(["fixture.", "fixture.plain", "fixture.verified", "other.tool"])
            // Its tools are not listed yet: none can be named. A prefix is not one.
            #expect(await fixture.runtime.presentableToolNames(in: grant) == ["fixture.", "other.tool"])
            _ = await fixture.runtime.descriptors(allowedToolNames: grant)
            #expect(await fixture.runtime.presentableToolNames(in: grant) == ["fixture.", "fixture.plain", "other.tool"])
        }
    }

    @Test("A feature exposed to the session by a Builder is restricted as a granted one")
    func exposedFeature() async throws {
        try await ConsentGateFixture.run { fixture in
            // Not relevant to the grant: only the exposure lists it.
            let grant = Self.reader.resolvedAllowedToolNames(["local.read"])
            await fixture.runtime.registerBuilderExposure(
                featureID: "contract-feature",
                executableURL: fixture.root.appendingPathComponent("contract-feature"),
                sessionID: "session"
            )
            let executor = fixture.executor(answering: true)
            #expect(await Self.featureToolNames(executor, grant, sessionID: "session") == ["fixture.plain"])
            #expect(await fixture.call("fixture.plain", answering: true, allowedToolNames: grant).result.status == .completed)
            Self.expectNotGranted(await fixture.call("fixture.verified", answering: true, allowedToolNames: grant))

            let announced = await fixture.runtime.takeUnannouncedExposures(sessionID: "session", allowedToolNames: grant)
            #expect(announced.map(\.toolNames) == [["fixture.plain"]])
            #expect(announced.map(\.toolNamePrefixes) == [[]])
        }
    }

    /// The tools of the fixture feature `executor` offers under `allowedToolNames`.
    private static func featureToolNames(
        _ executor: DirectToolExecutor,
        _ allowedToolNames: Set<String>,
        sessionID: String? = nil
    ) async -> [String] {
        await executor.descriptors(allowedToolNames: allowedToolNames, sessionID: sessionID)
            .map(\.name)
            .filter { $0.hasPrefix("fixture.") }
            .sorted()
    }

    private static func expectNotGranted(
        _ outcome: ConsentGateFixture.Outcome,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(outcome.result.status == .permissionDenied, sourceLocation: sourceLocation)
        #expect(
            outcome.result.output.contains("is not enabled for this agent session"),
            sourceLocation: sourceLocation
        )
        #expect(outcome.requests.isEmpty, sourceLocation: sourceLocation)
    }
}

extension ChatSessionController {
    fileprivate func selectForTesting(_ agent: AgentProfile, toolKeys: Set<String>) {
        selection.agent = agent
        selection.toolKeys = toolKeys
    }
}
