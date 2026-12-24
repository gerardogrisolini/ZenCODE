//
//  DirectToolConsentGateTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  When a call asks the user's consent before it runs, and what it asks. The
//  core knows only what a feature declares, so the feature here is a fixture: the
//  gates of a real feature are tested in its own package.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
import ToolCore
import ZenPackageMetadata
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct DirectToolConsentGateTests {
    // MARK: - A tool with a preflight

    @Test(arguments: [false, true])
    func theFeatureDescribesTheRequestAndTheCallRunsOnlyWhenApproved(persistent: Bool) async throws {
        try await ConsentGateFixture.run(persistent: persistent) { fixture in
            let refused = await fixture.call("fixture.gated", ["path": "a b"], answering: false)
            #expect(refused.result.status == .permissionDenied)
            #expect(refused.result.output.contains("Operation cancelled."))
            #expect(refused.result.output.contains("fixture gated"))
            #expect(fixture.invocations().isEmpty)

            let approved = await fixture.call("fixture.gated", ["path": "a b"], answering: true)
            #expect(approved.result.output == "done")
            // The gate is reported on the persistent channel, the only one that
            // carries it.
            #expect(fixture.invocations() == [
                #"invoke|fixture.gated|\#(fixture.root.path)|{"path":"a b"}"# + (persistent ? "|gated:fixture.gated" : "")
            ])

            for request in refused.requests + approved.requests {
                #expect(request.toolName == "fixture.gated")
                #expect(request.title == "Fixture")
                #expect(request.command == "fixture gated")
                #expect(request.kind == "destructive")
                #expect(request.workingDirectory == fixture.root.path)
                #expect(request.sessionID == "session")
            }
            #expect(refused.requests.count == 1 && approved.requests.count == 1)
        }
    }

    /// The feature's word is enough for a tool it lists: nothing to authorize is
    /// no request, even for a name that otherwise always asks.
    @Test
    func aPreflightWithNothingToAuthorizeAsksNothing() async throws {
        try await ConsentGateFixture.run(consentRequiredTools: ["fixture.allowed"]) { fixture in
            let outcome = await fixture.call("fixture.allowed", answering: false)
            #expect(outcome.requests.isEmpty)
            #expect(outcome.result.output == "done")
        }
    }

    /// A shell command follows the policy of `local.exec`: its name, its kind, and
    /// the approvals it already has.
    @Test
    func aShellCommandFollowsThePolicyOfLocalExec() async throws {
        try await ConsentGateFixture.run { fixture in
            let command = await fixture.call("fixture.shell", answering: false)
            let request = try #require(command.requests.first)
            #expect(request.toolName == "local.exec")
            #expect(request.kind == "execute")
            #expect(request.command == "rm -rf x")
            #expect(request.title == "Run rm")
            #expect(command.result.status == .permissionDenied)
            #expect(command.result.output.contains("`fixture.shell`"))
            #expect(fixture.invocations().isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aFailedPreflightStopsTheCallWithoutAsking(hasHandler: Bool) async throws {
        try await ConsentGateFixture.run { fixture in
            for name in ["fixture.refused", "fixture.future", "fixture.missing", "fixture.garbage"] {
                let outcome = await fixture.call(name, answering: hasHandler ? true : nil)
                #expect(outcome.result.status == .failed, "\(name)")
                #expect(outcome.requests.isEmpty, "\(name)")
            }
            let refused = await fixture.call("fixture.refused", answering: true)
            #expect(refused.result.output.contains("Invalid argument: path."))
            #expect(fixture.invocations().isEmpty)
        }
    }

    /// Without anyone to ask the call goes on, as it always did, but the feature
    /// still hears of it first.
    @Test
    func withoutAHandlerThePreflightStillRuns() async throws {
        try await ConsentGateFixture.run(persistent: true) { fixture in
            let outcome = await fixture.call("fixture.gated", answering: nil)
            #expect(outcome.result.output == "done")
            #expect(fixture.requests().map { $0.prefix { $0 != "|" } } == ["preflight", "invoke"])
            #expect(fixture.invocations().first?.hasSuffix("|gated:fixture.gated") == true)
        }
    }

    /// What the steps after the gate receive.
    @Test
    func theGateHandsOnWhatTheFeatureAnswered() async throws {
        try await ConsentGateFixture.run { fixture in
            let gate = try await fixture.executor(answering: true).passConsentGate(
                sessionID: "session", toolCall: ConsentGateFixture.toolCall("fixture.gated"),
                workingDirectory: fixture.root, directlyAllowed: true, featureAllowed: true, readOnlyGrant: false
            )
            #expect(gate.preflight?.liveFrames == FeatureLiveFrameUse(requiresActiveCapture: false, mayChangeFrames: true))
            #expect(gate.declaration?.contract == ToolHostContract(requiresPreflight: true))
            #expect(gate.hostGatedToolName == "fixture.gated")

            let plain = try await fixture.executor(answering: false).passConsentGate(
                sessionID: "session", toolCall: ConsentGateFixture.toolCall("fixture.plain"),
                workingDirectory: fixture.root, directlyAllowed: true, featureAllowed: true, readOnlyGrant: false
            )
            #expect(plain.preflight == nil)
            #expect(plain.declaration?.contract == ToolHostContract(effect: .observation))
            #expect(plain.hostGatedToolName == nil)
        }
    }

    // MARK: - A tool that always asks

    @Test(arguments: [false, true])
    func aToolWithoutAPreflightAsksForEveryCallWithItsArguments(persistent: Bool) async throws {
        try await ConsentGateFixture.run(persistent: persistent, consentRequiredTools: ["fixture.plain"]) { fixture in
            let refused = await fixture.call("fixture.plain", ["dryRun": true, "remote": "origin"], answering: false)
            let request = try #require(refused.requests.first)
            #expect(request.toolName == "fixture.plain")
            #expect(request.title == "Run fixture.plain")
            #expect(request.command == #"fixture.plain {"dryRun":true,"remote":"origin"}"#)
            #expect(refused.result.status == .permissionDenied)
            #expect(fixture.invocations().isEmpty)

            let approved = await fixture.call("fixture.plain", answering: true)
            #expect(approved.requests.count == 1)
            #expect(approved.result.output == "done")
            #expect(fixture.invocations().first?.hasSuffix("|gated:fixture.plain") == persistent)
        }
    }

    /// Only a feature of the catalog can be updated with the setup.
    @Test
    func theRequestOfAnOutdatedCatalogFeatureSaysHowToUpdateIt() async throws {
        let feature = try #require(
            SwiftBundledFeatureCatalog.entries.first { $0.host?.consentRequiredTools.isEmpty == false }
        )
        let name = try #require(feature.host?.consentRequiredTools.first)
        try await ConsentGateFixture.run(id: feature.metadata.id, tools: [name]) { fixture in
            let outcome = await fixture.call(name, answering: false)
            #expect(outcome.requests.map(\.command) == [
                "\(name) {} # update this feature with zen --setup for a clearer request"
            ])
        }
        // The same name keeps asking when another feature provides it.
        try await ConsentGateFixture.run(tools: [name]) { fixture in
            let outcome = await fixture.call(name, answering: false)
            #expect(outcome.requests.map(\.command) == ["\(name) {}"])
            #expect(outcome.result.status == .permissionDenied)
        }
    }

    /// The names of the catalog need consent before anything looks for who serves
    /// them, so an MCP server is gated like a feature.
    @Test
    func aNameOfTheCatalogAsksEvenWithoutItsFeature() async throws {
        #expect(!SwiftBundledFeatureCatalog.consentRequiredToolNames.isEmpty)
        for name in SwiftBundledFeatureCatalog.consentRequiredToolNames {
            let recorder = ConsentRequestRecorder(answer: false)
            let result = await ConsentGateFixture.executor(
                runtime: SwiftFeatureRuntime(features: []), recorder: recorder
            ).execute(
                sessionID: "session",
                toolCall: ConsentGateFixture.toolCall(name, ["a": 1]),
                workingDirectory: FileManager.default.temporaryDirectory
            )
            #expect(result.status == .permissionDenied)
            #expect(recorder.requests.map(\.command) == [#"\#(name) {"a":1}"#])
        }
    }

    /// The tool of a provider runs before the feature that has the same name, so
    /// what the feature says about the call must not exempt it.
    @Test
    func aProviderIsGatedByNameWhateverTheFeatureDeclares() async throws {
        try await ConsentGateFixture.run(consentRequiredTools: ["fixture.allowed"]) { fixture in
            let ran = Mutex(0)
            let provider = ConsentGateFixture.provider("fixture.allowed") { ran.withLock { $0 += 1 } }
            for (answer, expectedRuns) in [(false, 0), (true, 1)] {
                let outcome = await fixture.call("fixture.allowed", answering: answer, providers: [provider])
                #expect(outcome.requests.map(\.command) == ["fixture.allowed {}"])
                #expect(ran.withLock { $0 } == expectedRuns)
            }
            #expect(fixture.requests().isEmpty)
        }
    }

    // MARK: - Names the host cannot match to a tool

    @Test
    func aToolOfAFeatureThatCannotListItsToolsAsks() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("missing")
        let runtime = SwiftFeatureRuntime(features: [
            SwiftFeatureBundle(
                id: "missing", executableURL: missing, tools: [],
                toolNamePrefixes: ["fixture."], discoversToolsAtRuntime: true
            )
        ])
        let recorder = ConsentRequestRecorder(answer: false)
        let result = await ConsentGateFixture.executor(runtime: runtime, recorder: recorder).execute(
            sessionID: "session",
            toolCall: ConsentGateFixture.toolCall("fixture.anything"),
            workingDirectory: FileManager.default.temporaryDirectory
        )
        #expect(result.status == .permissionDenied)
        #expect(recorder.requests.map(\.command) == [Self.unreadableToolsCommand("fixture.anything")])
    }

    /// Even a feature of the catalog: that its tools could not be read does not
    /// mean that it is outdated.
    @Test
    func aCatalogFeatureThatCannotListItsToolsIsNotCalledOutdated() async throws {
        let feature = try #require(
            SwiftBundledFeatureCatalog.entries.first { $0.host?.consentRequiredTools.isEmpty == false }
        )
        let name = try #require(feature.host?.consentRequiredTools.first)
        let runtime = SwiftFeatureRuntime(features: [
            SwiftFeatureBundle(
                id: feature.metadata.id, executableURL: URL(fileURLWithPath: "/missing-\(UUID().uuidString)"),
                tools: [], toolNameAliases: [name], discoversToolsAtRuntime: true
            )
        ])
        let recorder = ConsentRequestRecorder(answer: false)
        _ = await ConsentGateFixture.executor(runtime: runtime, recorder: recorder).execute(
            sessionID: "session",
            toolCall: ConsentGateFixture.toolCall(name),
            workingDirectory: FileManager.default.temporaryDirectory
        )
        #expect(recorder.requests.map(\.command) == [Self.unreadableToolsCommand(name)])
    }

    private static func unreadableToolsCommand(_ name: String) -> String {
        "\(name) {} # the tools of this feature could not be read: try again later, or check that the feature works"
    }

    /// A tool that declares something is not outdated, whatever makes it ask.
    @Test
    func aToolWithAContractIsNotCalledOutdated() async throws {
        let feature = try #require(SwiftBundledFeatureCatalog.entries.first)
        try await ConsentGateFixture.run(
            id: feature.metadata.id, consentRequiredTools: ["fixture.plain", "fixture.verified"]
        ) { fixture in
            let declared = await fixture.call("fixture.plain", answering: false)
            #expect(declared.requests.map(\.command) == ["fixture.plain {}"])
            let undeclared = await fixture.call("fixture.verified", answering: false)
            #expect(undeclared.requests.first?.command.hasSuffix("zen --setup for a clearer request") == true)
        }
    }

    /// The feature answers for a name it does not list: an error stops the call,
    /// and an answer without an authorization does not exempt it.
    @Test
    func anUnlistedNameDoesNotBypassThePreflight() async throws {
        try await ConsentGateFixture.run { fixture in
            let alias = await fixture.call("fixture.alias", answering: false)
            #expect(alias.requests.map(\.command) == ["fixture.alias {}"])
            #expect(alias.result.status == .permissionDenied)

            let unknown = await fixture.call("fixture.unknown", answering: true)
            #expect(unknown.requests.isEmpty)
            #expect(unknown.result.output.contains("Unknown feature tool: fixture.unknown"))
            #expect(fixture.invocations().isEmpty)
        }
    }

    /// An alias of a feature that answers no preflight asks when the feature has a
    /// tool that always asks, and only then.
    @Test
    func anAliasOfAFeatureWithoutPreflightsAsksOnlyIfTheFeatureHasGatedTools() async throws {
        for (consentRequiredTools, asks) in [(["fixture.push"], true), ([], false)] {
            try await ConsentGateFixture.run(
                consentRequiredTools: consentRequiredTools, tools: ["fixture.push"], aliases: ["publish"]
            ) { fixture in
                let outcome = await fixture.call("publish", answering: false)
                #expect(outcome.requests.map(\.toolName) == (asks ? ["publish"] : []))
                #expect(fixture.invocations().isEmpty == asks)
            }
        }
    }

    // MARK: - The decision and the execution

    /// The features are reloaded while the user reads the request: what then
    /// serves the name is not what the request described.
    @Test
    func aReloadDuringTheRequestStopsTheCall() async throws {
        try await ConsentGateFixture.run { fixture in
            let outcome = await fixture.call("fixture.gated", answering: true) {
                await fixture.runtime.reloadFeatureBundles()
            }
            #expect(outcome.requests.count == 1)
            #expect(outcome.result.status == .failed)
            #expect(outcome.result.output.contains(SwiftFeatureRuntime.catalogChangedMessage))
            #expect(fixture.invocations().isEmpty)
        }
    }

    @Test
    func aProviderRegisteredDuringTheRequestDoesNotRunTheCall() async throws {
        try await ConsentGateFixture.run { fixture in
            let ran = Mutex(false)
            let provider = ConsentGateFixture.provider("fixture.gated") { ran.withLock { $0 = true } }
            let holder = Mutex<DirectToolExecutor?>(nil)
            let recorder = ConsentRequestRecorder(answer: true) {
                await holder.withLock { $0 }?.updateToolProviders([provider], sessionID: "session")
            }
            let executor = ConsentGateFixture.executor(runtime: fixture.runtime, recorder: recorder)
            holder.withLock { $0 = executor }
            let result = await executor.execute(
                sessionID: "session", toolCall: ConsentGateFixture.toolCall("fixture.gated"), workingDirectory: fixture.root
            )
            holder.withLock { $0 = nil }
            #expect(result.status == .failed)
            #expect(!ran.withLock { $0 })
            #expect(fixture.invocations().isEmpty)
        }
    }

    // MARK: - What a generic request shows

    /// Long arguments are shown whole, and two calls that differ only at their end
    /// are two different requests, also for "always".
    @Test
    func longArgumentsAreShownWholeAndTellCallsApart() async throws {
        let shared = String(repeating: "x", count: 100_000)
        func request(_ value: String) -> AgentToolAuthorizationRequest {
            DirectToolExecutor.genericAuthorizationRequest(
                sessionID: "session",
                toolCall: ConsentGateFixture.toolCall("sample.push", ["value": shared + value]),
                workingDirectory: FileManager.default.temporaryDirectory
            )
        }
        #expect(request("1").command == #"sample.push {"value":"\#(shared)1"}"#)

        try await withIsolatedSupportDirectory {
            let host = AnsweringConsentHost(.allowAlways)
            let authorizer = ChatToolConsentAuthorizer(host: host)
            #expect(await authorizer.authorizationOutcome(for: request("1")) == .allowedAlways)
            #expect(await authorizer.isAlreadyAuthorized(request("1")))
            #expect(await !authorizer.isAlreadyAuthorized(request("2")))
        }
    }

    // MARK: - local.delete

    @Test
    func aDeleteThroughASymlinkedParentOutsideTheWorkspaceAsks() async throws {
        try await ConsentGateFixture.run { fixture in
            let workspace = fixture.root.appendingPathComponent("workspace", isDirectory: true)
            let outside = fixture.root.appendingPathComponent("outside", isDirectory: true)
            for directory in [workspace, outside] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            try FileManager.default.createSymbolicLink(
                at: workspace.appendingPathComponent("link"), withDestinationURL: outside
            )
            func request(_ path: String, _ name: String = "local.delete") throws -> AgentToolAuthorizationRequest? {
                try DirectToolExecutor.fileMutationAuthorizationRequest(
                    sessionID: "s",
                    toolCall: ConsentGateFixture.toolCall(name, ["path": path, "recursive": true]),
                    workingDirectory: workspace
                )
            }
            // The request names the file that goes, not the way to it.
            let target = outside.resolvingSymlinksInPath().path + "/a file.txt"
            #expect(try request("link/a file.txt")?.command == "delete -r '\(target)'")
            #expect(try request("link/a file.txt")?.title == "Delete '\(target)'")
            #expect(try request("link/a file.txt")?.kind == "destructive")
            // Deleting the symlink itself only removes the link.
            #expect(try request("link") == nil)
            #expect(try request("link/a file.txt", "sample.delete") == nil)

            let victim = outside.appendingPathComponent("keep.txt")
            try Data("keep".utf8).write(to: victim)
            let denied = await fixture.call(
                "local.delete", ["path": victim.path], answering: false, in: workspace
            )
            #expect(denied.result.status == .permissionDenied)
            #expect(denied.result.output.contains("Operation cancelled."))
            #expect(denied.requests.map(\.toolName) == ["local.delete"])
            #expect(FileManager.default.fileExists(atPath: victim.path))
        }
    }

    /// A feature may take a core name as an alias: when it is the one that runs
    /// the call, the gate of the core name holds too.
    @Test
    func aFeatureAliasDoesNotBypassTheGateOfLocalDelete() async throws {
        try await ConsentGateFixture.run(tools: ["fixture.push"], aliases: ["local.delete"]) { fixture in
            let outcome = await fixture.call(
                "local.delete", ["path": "/tmp/elsewhere"], answering: false,
                allowedToolNames: [SwiftFeatureRuntime.featurePackageToolsAllowedName]
            )
            #expect(outcome.requests.map(\.command) == ["delete /tmp/elsewhere"])
            #expect(outcome.result.status == .permissionDenied)
            #expect(fixture.invocations().isEmpty)
        }
    }
}

// MARK: - Fixture

/// The feature of `Fixtures/contract-feature.sh` behind an executor, reached
/// through a link in its own folder: the test never executes a file it has just
/// written.
struct ConsentGateFixture {
    let root: URL
    let runtime: SwiftFeatureRuntime

    struct Outcome {
        let result: DirectAgentToolResult
        let requests: [AgentToolAuthorizationRequest]
    }

    /// `tools`, when given, are the only tools of the feature, declared by its
    /// manifest without a contract; `descriptors` are the same with their
    /// contracts. Otherwise the feature lists its own.
    static func run(
        id: String = "contract-feature",
        persistent: Bool = false,
        consentRequiredTools: [String] = [],
        tools: [String]? = nil,
        descriptors: [ToolDescriptor]? = nil,
        aliases: [String] = [],
        _ body: (ConsentGateFixture) async throws -> Void
    ) async throws {
        let declared = descriptors ?? tools?.map { ToolDescriptor(name: $0, description: "D", inputSchema: "{}") }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("consent-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("contract-feature")
        try FileManager.default.createSymbolicLink(
            at: executable,
            withDestinationURL: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/contract-feature.sh")
        )
        let fixture = ConsentGateFixture(root: root, runtime: SwiftFeatureRuntime(features: [
            SwiftFeatureBundle(
                id: id,
                executableURL: executable,
                tools: declared ?? [],
                toolNamePrefixes: declared == nil ? ["fixture."] : [],
                toolNameAliases: aliases,
                discoversToolsAtRuntime: declared == nil,
                supportsPersistentSession: persistent,
                manifestHost: consentRequiredTools.isEmpty
                    ? nil
                    : SwiftFeatureHostDeclaration(consentRequiredTools: consentRequiredTools)
            )
        ]))
        try await AppStorageDirectory.withSupportDirectoryURL(root.appendingPathComponent("support")) {
            do {
                try await body(fixture)
            } catch {
                await fixture.runtime.shutdown()
                throw error
            }
            await fixture.runtime.shutdown()
        }
    }

    /// What the feature was asked, tool lists excluded.
    func requests() -> [String] {
        ((try? String(contentsOf: root.appendingPathComponent("requests.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func invocations() -> [String] {
        requests().filter { $0.hasPrefix("invoke|") }
    }

    func executor(answering answer: Bool) -> DirectToolExecutor {
        Self.executor(runtime: runtime, recorder: ConsentRequestRecorder(answer: answer))
    }

    /// Runs a call whose requests are all answered `answer`, after `whileAsking`;
    /// `nil` is an executor without an authorization handler.
    func call(
        _ name: String,
        _ arguments: [String: Any] = [:],
        answering answer: Bool?,
        in workingDirectory: URL? = nil,
        allowedToolNames: Set<String>? = nil,
        providers: [AgentToolProvider] = [],
        whileAsking: @escaping @Sendable () async -> Void = {}
    ) async -> Outcome {
        let recorder = answer.map { ConsentRequestRecorder(answer: $0, whileAsking: whileAsking) }
        let executor = Self.executor(runtime: runtime, recorder: recorder)
        if !providers.isEmpty {
            await executor.updateToolProviders(providers, sessionID: "session")
        }
        let result = await executor.execute(
            sessionID: "session",
            toolCall: Self.toolCall(name, arguments),
            workingDirectory: workingDirectory ?? root,
            allowedToolNames: allowedToolNames
        )
        return Outcome(result: result, requests: recorder?.requests ?? [])
    }

    static func executor(runtime: SwiftFeatureRuntime, recorder: ConsentRequestRecorder?) -> DirectToolExecutor {
        DirectToolExecutor(
            authorizationHandler: recorder?.handler,
            swiftFeatureRuntime: runtime,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    static func toolCall(_ name: String, _ arguments: [String: Any] = [:]) -> DirectAgentToolCall {
        DirectAgentToolCall(id: "call", name: name, argumentsObject: arguments, argumentsJSON: "")
    }

    static func provider(_ toolName: String, _ run: @escaping @Sendable () -> Void) -> AgentToolProvider {
        AgentToolProvider(
            tools: [ToolDescriptor(name: toolName, description: "D", inputSchema: "{}")],
            executor: { _ in
                run()
                return "provider"
            }
        )
    }
}

/// An authorization handler that keeps what it is asked.
final class ConsentRequestRecorder: Sendable {
    private let recorded = Mutex<[AgentToolAuthorizationRequest]>([])
    private let answer: Bool
    private let whileAsking: @Sendable () async -> Void

    init(answer: Bool, whileAsking: @escaping @Sendable () async -> Void = {}) {
        self.answer = answer
        self.whileAsking = whileAsking
    }

    var requests: [AgentToolAuthorizationRequest] { recorded.withLock { $0 } }

    var handler: AgentToolAuthorizationHandler {
        { request in
            self.recorded.withLock { $0.append(request) }
            await self.whileAsking()
            return self.answer
        }
    }
}

/// A consent host that gives every request the same answer, and keeps them.
final class AnsweringConsentHost: ChatInteractionHost {
    private let recorded = Mutex<[AgentToolAuthorizationRequest]>([])
    private let decision: ChatConsentDecision

    init(_ decision: ChatConsentDecision) { self.decision = decision }

    var capabilities: ChatChannelCapabilities { [.toolConsent] }
    var requests: [AgentToolAuthorizationRequest] { recorded.withLock { $0 } }

    func requestToolConsent(_ request: AgentToolAuthorizationRequest) async -> ChatConsentDecision? {
        recorded.withLock { $0.append(request) }
        return decision
    }
}
