//
//  ToolCallHistoryTests+Propagation.swift
//  ZenCODE
//
//  How the history reaches the executors: only the terminal's runner owns one,
//  the backends it builds and the delegated agents of those backends record in
//  it, and every other runner and executor records nothing.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ToolCallHistoryTests {
    private static func temporaryDirectory(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: - The executors

    @Test
    func theExecutorRecordsItsCallsAndASubAgentsUnderTheRootEvenOnceItEnded() async throws {
        let history = ToolCallHistory()
        let root = Self.newSessionID()
        let workingDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        func executor(senderID: String?, rootSessionID: String?) -> DirectToolExecutor {
            DirectToolExecutor(
                swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
                sharedChatSenderID: senderID,
                sharedChatRootSessionID: rootSessionID,
                toolCallHistory: history,
                subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
            )
        }
        // Calls that no grant allows fail before running: nothing is touched.
        let coordinator = executor(senderID: nil, rootSessionID: nil)
        _ = await coordinator.execute(
            sessionID: root,
            toolCall: Self.call("local.read", id: "coordinator-call", arguments: ["path": "a.swift"]),
            workingDirectory: workingDirectory,
            allowedToolNames: []
        )
        var agent: DirectToolExecutor? = executor(senderID: "agent-1", rootSessionID: root)
        _ = await agent?.execute(
            sessionID: "agent-1_session",
            toolCall: Self.call("local.read", id: "agent-call", arguments: ["path": "b.swift", "apiKey": "abc"]),
            workingDirectory: workingDirectory,
            allowedToolNames: []
        )
        await agent?.shutdown()
        agent = nil

        let entries = history.entries(sessionID: root)
        #expect(entries.map(\.toolCallID) == ["coordinator-call", "agent-call"])
        #expect(history.entries(sessionID: "agent-1_session").isEmpty)
        let coordinatorEntry = try #require(entries.first)
        #expect(!coordinatorEntry.isSubAgent)
        #expect(coordinatorEntry.agentID == "coordinator")
        #expect(coordinatorEntry.rootSessionID == nil)
        let agentEntry = try #require(entries.last)
        #expect(agentEntry.isSubAgent)
        #expect(agentEntry.agentID == "agent-1")
        #expect(agentEntry.sessionID == "agent-1_session")
        #expect(agentEntry.rootSessionID == root)
        #expect(agentEntry.status != .completed)
        #expect(agentEntry.error != nil)
        #expect(agentEntry.errorDescription?.contains("not enabled") == true)
        #expect(agentEntry.arguments == .object([
            "path": .string("b.swift"),
            "apiKey": .string(ZenSecretRedactor.placeholder),
        ]))
        await coordinator.shutdown()
    }

    @Test
    func anExecutorWithoutAHistoryRecordsNothingAndCreatesNone() async {
        let executor = DirectToolExecutor(
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        let explicit = DirectToolExecutor(
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            toolCallHistory: nil,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )

        #expect(executor.toolCallHistory == nil)
        #expect(explicit.toolCallHistory == nil)
        // A call still runs, and ends as it would anywhere else.
        let result = await executor.execute(
            sessionID: Self.newSessionID(),
            toolCall: Self.call("local.read", arguments: ["path": "a.swift"]),
            workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
            allowedToolNames: []
        )
        #expect(result.status != .completed)
        await executor.shutdown()
        await explicit.shutdown()
    }

    @Test
    func anIsolatedRequestRecordsNothing() async {
        let history = ToolCallHistory()
        let session = Self.newSessionID()
        let workingDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let executor = DirectToolExecutor(
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            toolCallHistory: history,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        let call = Self.call("local.read", id: "isolated-call", arguments: ["path": "a.swift"])

        let denied = await MemoryConsolidationContext.$isIsolated.withValue(true) {
            await executor.execute(
                sessionID: session,
                toolCall: call,
                workingDirectory: workingDirectory,
                allowedToolNames: ["local.read"]
            )
        }

        #expect(denied.status == .permissionDenied)
        #expect(denied.output == "Tools unavailable.")
        #expect(history.entries(sessionID: session).isEmpty)
        // The same call out of the isolation is recorded: the history works.
        _ = await executor.execute(
            sessionID: session,
            toolCall: call,
            workingDirectory: workingDirectory,
            allowedToolNames: []
        )
        #expect(history.entries(sessionID: session).map(\.toolCallID) == ["isolated-call"])
        await executor.shutdown()
    }

    // MARK: - The delegated agents

    /// The history reaches a child through the configuration of its backend
    /// alone: the real backend factory of a root backend built with the
    /// history makes the backends of a delegated coordinator, of its
    /// sub-agent, and of an agent nested below, and the call each of their
    /// executors runs ends under the root session.
    @Test
    func theCallOfADelegatedCoordinatorsSubAgentEndsUnderTheRootThroughTheRealBackendFactory() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let history = ToolCallHistory()
            let root = Self.newSessionID()
            // The contexts a runtime hands to its backend factory: the delegated
            // coordinator's, then the one of the sub-agent it creates.
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            let coordinator = try await createDelegatedCoordinator(in: fixture, rootSessionID: root)
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": "worker", "profileRole": "developer", "complexity": 3]]],
                as: coordinator.id,
                in: fixture,
                rootSessionID: root
            )
            let contexts = fixture.recorder.contexts
            let coordinatorContext = try #require(contexts.first { $0.isDelegatedCoordinator })
            let workerContext = try #require(contexts.first { $0.requestedName == "worker" })
            #expect(coordinatorContext.sharedChatRoomID == root)
            #expect(workerContext.sharedChatRoomID == root)
            #expect(workerContext.delegatingSessionID == "\(coordinator.id)_session")

            // The root backend, made as the runner makes it, with its history.
            let rootBackend = try AgentRemoteBackendFactory.makeRemoteBackend(
                configuration: AgentRuntimeConfiguration(
                    modelID: "gpt-history-propagation",
                    workingDirectory: workingDirectory,
                    maxToolRounds: 1,
                    toolAuthorizationHandler: nil
                ).withToolCallHistory(history),
                mcpRuntime: DirectMCPToolRuntime(),
                resolvedModelSelection: Self.remoteSelection(modelID: "gpt-history-propagation"),
                swiftFeatureRuntime: SwiftFeatureRuntime(features: [])
            )
            let rootClient = try #require(rootBackend as? RemoteGenerationClient)
            let rootExecutor = await rootClient.toolExecutor
            #expect(rootExecutor.toolCallHistory === history)

            // Every child backend its factory makes: the coordinator, the
            // sub-agent, and one nested in the coordinator's backend.
            func childClient(
                of executor: DirectToolExecutor,
                context: DirectSubAgentRuntime.BackendContext
            ) async throws -> RemoteGenerationClient {
                let backend = try await executor.subAgentRuntime.backendFactory(context)
                return try #require(backend as? RemoteGenerationClient)
            }
            let coordinatorClient = try await childClient(of: rootExecutor, context: coordinatorContext)
            let workerClient = try await childClient(of: rootExecutor, context: workerContext)
            let nestedClient = try await childClient(
                of: await coordinatorClient.toolExecutor,
                context: workerContext
            )

            var expectedCalls: [String] = []
            for (name, client, context) in [
                ("coordinator", coordinatorClient, coordinatorContext),
                ("worker", workerClient, workerContext),
                ("nested", nestedClient, workerContext),
            ] {
                let executor = await client.toolExecutor
                #expect(executor.toolCallHistory === history)
                let agentID = try #require(context.sharedChatSenderID)
                let id = "\(name)-call"
                _ = await executor.execute(
                    sessionID: "\(agentID)_session",
                    toolCall: Self.call("local.read", id: id),
                    workingDirectory: workingDirectory,
                    allowedToolNames: []
                )
                expectedCalls.append(id)
                #expect(history.entries(sessionID: "\(agentID)_session").isEmpty)
            }

            let entries = history.entries(sessionID: root)
            #expect(entries.map(\.toolCallID) == expectedCalls)
            #expect(entries.allSatisfy { $0.isSubAgent && $0.rootSessionID == root })
            for client in [nestedClient, workerClient, coordinatorClient, rootClient] {
                await client.shutdown()
            }
            await fixture.runtime.shutdown()
        }
    }

    private static func remoteSelection(modelID: String) -> AgentModelSelection {
        AgentModelSelection(
            providerKind: .remoteAPI,
            modelID: modelID,
            remoteProvider: AgentRemoteProvider(
                name: "OpenAI API",
                baseURL: "https://api.openai.com/v1",
                modelID: modelID,
                chatEndpoint: .chatCompletions,
                providerProfileID: .openAI,
                protocolProfileID: .openAIChatCompletions,
                authPolicy: .apiKeyRequired
            ),
            apiKey: "unit-test-key",
            configuredContextWindowLimit: nil,
            generationParameterOverrides: nil,
            thinkingOptions: nil,
            thinkingSelection: nil
        )
    }

    // MARK: - The runners

    @Test
    func theRunnersHistoryReachesEveryBackendItBuildsAndSurvivesModelAgentAndFolderChanges() async throws {
        let support = try Self.temporaryDirectory("ToolCallHistoryTests")
        defer { try? FileManager.default.removeItem(at: support) }
        let firstDirectory = support.appendingPathComponent("first", isDirectory: true).resolvingSymlinksInPath()
        let secondDirectory = support.appendingPathComponent("second", isDirectory: true).resolvingSymlinksInPath()
        for directory in [firstDirectory, secondDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            let recorder = ToolCallHistoryConfigurationRecorder()
            let history = ToolCallHistory()
            let runner = AgentCoreSessionRunner(
                swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
                backendFactory: { configuration, _ in
                    recorder.record(configuration)
                    return CapturingAgentRuntimeBackend()
                },
                taskGraphStore: nil,
                sessionTurnLease: AgentSessionTurnLease(),
                memoryGraphStoreRegistry: MemoryGraphStoreRegistry(),
                toolCallHistory: history
            )
            let firstSession = Self.newSessionID()
            let secondSession = Self.newSessionID()

            // Each change rebuilds the backend: a model, then an agent, then
            // a working directory (a session of its own, as a session keeps its
            // directory). The calls recorded before it stay.
            let changes: [(sessionID: String, modelID: String, agentID: String?, directory: URL)] = [
                (firstSession, "model-a", nil, firstDirectory),
                (firstSession, "model-b", nil, firstDirectory),
                (firstSession, "model-b", "developer", firstDirectory),
                (secondSession, "model-b", "developer", secondDirectory),
            ]
            for (index, change) in changes.enumerated() {
                _ = try await runner.sendPrompt(
                    configuration: AgentCoreSessionConfiguration(
                        sessionID: change.sessionID,
                        modelID: change.modelID,
                        agentID: change.agentID,
                        agentName: change.agentID.map { _ in "Developer" },
                        workingDirectory: change.directory,
                        systemPrompt: nil,
                        cacheKey: nil,
                        history: [],
                        allowedToolNames: []
                    ),
                    prompt: "hello \(index)",
                    attachments: [],
                    onEvent: { _ in }
                )
                let kept = [firstSession, secondSession].map { runner.toolCallHistory(sessionID: $0).count }
                #expect(kept.reduce(0, +) == index)
                history.append(
                    Self.entry(Self.call(id: "call-\(index)"), sessionID: change.sessionID),
                    owner: change.sessionID
                )
            }

            let constructions = recorder.configurations
            try #require(constructions.count == changes.count)
            for construction in constructions {
                #expect(construction.toolCallHistory === history)
            }
            #expect(runner.toolCallHistoryStore === history)
            #expect(runner.toolCallHistory(sessionID: firstSession).map(\.toolCallID)
                == ["call-0", "call-1", "call-2"])
            #expect(runner.toolCallHistory(sessionID: secondSession).map(\.toolCallID) == ["call-3"])
            #expect(runner.toolCallHistory(sessionID: Self.newSessionID()).isEmpty)
            // A sibling runner of a recording runner records in a history of its own.
            let sibling = runner.makeSiblingRunner()
            let siblingHistory = try #require(sibling.toolCallHistoryStore)
            #expect(siblingHistory !== history)
            #expect(sibling.toolCallHistory(sessionID: firstSession).isEmpty)
            await sibling.shutdown(keepingExternalTools: true)
            await runner.shutdown()
        }
    }

    @Test
    func onlyTheTerminalsRunnerRecordsEveryOtherRunnerAndItsBackendsDoNot() async throws {
        let support = try Self.temporaryDirectory("ToolCallHistoryTests")
        defer { try? FileManager.default.removeItem(at: support) }
        let workingDirectory = support.resolvingSymlinksInPath()

        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            let featureRuntime = SwiftFeatureRuntime(features: [])
            // The public factory of the embedders, the headless, Telegram and
            // ACP runners, and a runner built directly: none records.
            let embedded = ChatSessionRuntimeFactory.makeSessionRunner(
                toolAuthorizationHandler: nil,
                featureRuntime: featureRuntime
            )
            let recorder = ToolCallHistoryConfigurationRecorder()
            let direct = AgentCoreSessionRunner(
                swiftFeatureRuntime: featureRuntime,
                backendFactory: { configuration, _ in
                    recorder.record(configuration)
                    return CapturingAgentRuntimeBackend()
                },
                taskGraphStore: nil,
                sessionTurnLease: AgentSessionTurnLease(),
                memoryGraphStoreRegistry: MemoryGraphStoreRegistry()
            )
            let terminal = ChatSessionRuntimeFactory.makeTerminalSessionRunner(
                toolAuthorizationHandler: nil,
                featureRuntime: featureRuntime
            )

            #expect(embedded.toolCallHistoryStore == nil)
            #expect(direct.toolCallHistoryStore == nil)
            let terminalHistory = try #require(terminal.toolCallHistoryStore)
            #expect(embedded.makeSiblingRunner().toolCallHistoryStore == nil)
            let terminalSibling = try #require(terminal.makeSiblingRunner().toolCallHistoryStore)
            #expect(terminalSibling !== terminalHistory)

            // What a runner that does not record serves and reads.
            let sessionID = Self.newSessionID()
            _ = try await direct.sendPrompt(
                configuration: AgentCoreSessionConfiguration(
                    sessionID: sessionID,
                    modelID: "model-a",
                    workingDirectory: workingDirectory,
                    systemPrompt: nil,
                    cacheKey: nil,
                    history: [],
                    allowedToolNames: []
                ),
                prompt: "hello",
                attachments: [],
                onEvent: { _ in }
            )
            let configuration = try #require(recorder.configurations.first)
            #expect(configuration.toolCallHistory == nil)
            #expect(direct.toolCallHistory(sessionID: sessionID).isEmpty)
            #expect(embedded.toolCallHistory(sessionID: sessionID).isEmpty)

            // The executor of a backend built from that configuration holds none.
            let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
                configuration: configuration,
                mcpRuntime: DirectMCPToolRuntime(),
                resolvedModelSelection: Self.remoteSelection(modelID: "gpt-no-history"),
                swiftFeatureRuntime: featureRuntime
            )
            let client = try #require(backend as? RemoteGenerationClient)
            #expect(await client.toolExecutor.toolCallHistory == nil)
            await client.shutdown()
            await direct.shutdown()
            await embedded.shutdown()
            await terminal.shutdown()
        }
    }

    @ChatSessionActor
    @Test
    func theTerminalChatRecordsOnItsOwnRunnerAndKeepsTheChoiceOfAGivenOne() async throws {
        let support = try Self.temporaryDirectory("ToolCallHistoryTests")
        defer { try? FileManager.default.removeItem(at: support) }
        let configuration = try AgentConfiguration(
            hostedModelID: "remote-community/test",
            availableAgents: AgentProfileStore.defaultProfiles(),
            workingDirectory: support.resolvingSymlinksInPath()
        )

        let (own, given) = AppStorageDirectory.withSupportDirectoryURL(support) {
            (
                TerminalChat(configuration: configuration, stdinIsTerminal: false, telegramTransportFactory: nil),
                TerminalChat(
                    configuration: configuration,
                    stdinIsTerminal: false,
                    sessionRunner: AgentCoreSessionRunner(taskGraphStore: nil),
                    telegramTransportFactory: nil
                )
            )
        }

        #expect(own.sessionRunner.toolCallHistoryStore != nil)
        #expect(given.sessionRunner.toolCallHistoryStore == nil)
        await own.sessionHost.shutdown()
        await given.sessionHost.shutdown()
    }
}

/// The configurations a runner's backend factory receives.
private final class ToolCallHistoryConfigurationRecorder: Sendable {
    private let recorded = Mutex<[AgentRuntimeConfiguration]>([])

    func record(_ configuration: AgentRuntimeConfiguration) {
        recorded.withLock { $0.append(configuration) }
    }

    var configurations: [AgentRuntimeConfiguration] {
        recorded.withLock { $0 }
    }
}
