//
//  DirectSubAgentRuntimeTests+CoordinatorContract.swift
//  ZenCODE
//
//  Characterization of the wire and of the in-memory shape that the delegated
//  coordinator (`coordinator: true` of `agent.create`) builds upon: the exact
//  keys of the `agent.create` item schema, its strictness on the remote wire,
//  the text `renderSnapshots` prints for an ordinary agent, and the arguments
//  `AgentSnapshot.init` requires. They are green before the coordinator exists;
//  a deliberate change of the contract updates them in the same commit.
//
//  The last section covers the identity the delegated coordinator adds to the
//  record, the snapshot, the backend context, the runtime configuration, and the
//  tool execution context: always optional, and absent for an ordinary agent.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {
    // MARK: - Fixtures

    /// The properties of an element of `agents` today: one entry per model-visible
    /// field of an `agent.create` item.
    private static let coordinatorContractItemPropertyKeys: Set<String> = [
        "profile",
        "model",
        "taskID",
        "prompt",
        "name",
        "profileRole",
        "complexity",
        "workingDirectory",
        "coordinator",
    ]

    /// The parts of an `agent.create` input schema that the contract pins,
    /// decoded with `JSONSerialization`: the root object, and the schema of an
    /// element of `agents`.
    private static func coordinatorContractSchemaParts(
        _ schemaJSON: String
    ) throws -> (root: [String: Any], item: [String: Any]) {
        let root = try #require(
            JSONSerialization.jsonObject(with: Data(schemaJSON.utf8)) as? [String: Any]
        )
        let rootProperties = try #require(root["properties"] as? [String: Any])
        let agents = try #require(rootProperties["agents"] as? [String: Any])
        let item = try #require(agents["items"] as? [String: Any])
        return (root, item)
    }

    /// The schema of an element of `agents` inside a function `parameters`
    /// object as a remote payload carries it.
    private static func coordinatorContractPayloadItem(
        in parameters: [String: Any]
    ) throws -> [String: Any] {
        let rootProperties = try #require(parameters["properties"] as? [String: Any])
        let agents = try #require(rootProperties["agents"] as? [String: Any])
        return try #require(agents["items"] as? [String: Any])
    }

    private static func coordinatorContractExpectSchemaShape(
        _ schemaJSON: String,
        label: String
    ) throws {
        let parts = try coordinatorContractSchemaParts(schemaJSON)
        let rootProperties = try #require(parts.root["properties"] as? [String: Any])
        let itemProperties = try #require(parts.item["properties"] as? [String: Any])

        #expect(parts.root["type"] as? String == "object", "\(label)")
        #expect(Set(rootProperties.keys) == ["agents"], "\(label)")
        #expect(parts.root["required"] as? [String] == ["agents"], "\(label)")
        // Both the root and the item reject unknown keys.
        #expect(parts.root["additionalProperties"] as? Bool == false, "\(label)")
        #expect(parts.item["additionalProperties"] as? Bool == false, "\(label)")
        // Neither `profile` nor `profileRole` is schema-required: the runtime
        // enforces that exactly one of them is present.
        #expect(parts.item["required"] == nil, "\(label)")
        #expect(
            Set(itemProperties.keys) == Self.coordinatorContractItemPropertyKeys,
            "\(label)"
        )
    }

    // MARK: - Schema

    @Test
    func agentCreateCatalogSchemaExposesExactlyTheDocumentedItemKeys() throws {
        let descriptor = try #require(
            DirectToolCatalog.subAgentDescriptors.first { $0.name == "agent.create" }
        )

        try Self.coordinatorContractExpectSchemaShape(
            descriptor.inputSchema,
            label: "catalog agent.create"
        )
    }

    @Test
    func agentCreateKnownProjectsSchemaExposesTheSameItemKeysAsTheCatalog() throws {
        let catalog = try #require(
            DirectToolCatalog.subAgentDescriptors.first { $0.name == "agent.create" }
        )

        try Self.coordinatorContractExpectSchemaShape(
            DirectSubAgentRuntime.knownProjectsCreateSchema,
            label: "known projects agent.create"
        )

        let catalogParts = try Self.coordinatorContractSchemaParts(catalog.inputSchema)
        let knownParts = try Self.coordinatorContractSchemaParts(
            DirectSubAgentRuntime.knownProjectsCreateSchema
        )
        let catalogKeys = try #require(catalogParts.item["properties"] as? [String: Any]).keys
        let knownKeys = try #require(knownParts.item["properties"] as? [String: Any]).keys
        #expect(Set(catalogKeys) == Set(knownKeys))
    }

    // MARK: - Remote wire

    @Test
    func agentCreateRemoteWirePayloadsKeepResponsesNonStrictAndTheSchemaProperties() throws {
        let descriptor = try #require(
            DirectToolCatalog.subAgentDescriptors.first { $0.name == "agent.create" }
        )
        let catalog = RemoteToolWireCatalog(descriptors: [descriptor])
        let binding = try #require(catalog.bindings.first { $0.descriptor.name == "agent.create" })
        let schemaItem = try Self.coordinatorContractSchemaParts(descriptor.inputSchema).item
        let schemaItemKeys = Set(
            try #require(schemaItem["properties"] as? [String: Any]).keys
        )
        #expect(schemaItemKeys == Self.coordinatorContractItemPropertyKeys)
        #expect(binding.wireName == "tool_agent_create")

        // Responses API: a flat function tool, explicitly not strict.
        let responses = try #require(binding.responsesToolPayload)
        #expect(Set(responses.keys) == ["type", "name", "description", "parameters", "strict"])
        #expect(responses["type"] as? String == "function")
        #expect(responses["name"] as? String == "tool_agent_create")
        #expect(responses["strict"] as? Bool == false)
        let responsesParameters = try #require(responses["parameters"] as? [String: Any])
        let responsesRootProperties = try #require(
            responsesParameters["properties"] as? [String: Any]
        )
        #expect(Set(responsesRootProperties.keys) == ["agents"])
        #expect(responsesParameters["required"] as? [String] == ["agents"])
        #expect(responsesParameters["additionalProperties"] as? Bool == false)
        let responsesItem = try Self.coordinatorContractPayloadItem(in: responsesParameters)
        #expect(responsesItem["additionalProperties"] as? Bool == false)
        let responsesItemKeys = Set(
            try #require(responsesItem["properties"] as? [String: Any]).keys
        )
        #expect(responsesItemKeys == schemaItemKeys)

        // Chat Completions: a function wrapper without a strict flag, with the
        // same properties as the schema.
        let chat = try #require(binding.chatCompletionToolPayload)
        #expect(Set(chat.keys) == ["type", "function"])
        #expect(chat["type"] as? String == "function")
        let function = try #require(chat["function"] as? [String: Any])
        #expect(Set(function.keys) == ["name", "description", "parameters"])
        #expect(function["name"] as? String == "tool_agent_create")
        let chatParameters = try #require(function["parameters"] as? [String: Any])
        let chatRootProperties = try #require(chatParameters["properties"] as? [String: Any])
        #expect(Set(chatRootProperties.keys) == ["agents"])
        #expect(chatParameters["required"] as? [String] == ["agents"])
        #expect(chatParameters["additionalProperties"] as? Bool == false)
        let chatItem = try Self.coordinatorContractPayloadItem(in: chatParameters)
        #expect(chatItem["additionalProperties"] as? Bool == false)
        let chatItemKeys = Set(
            try #require(chatItem["properties"] as? [String: Any]).keys
        )
        #expect(chatItemKeys == schemaItemKeys)
    }

    // MARK: - renderSnapshots

    private static func coordinatorContractSnapshot(
        id: String = "agent-1",
        name: String = "worker-1",
        status: DirectSubAgentRuntime.Status = .running,
        pending: Bool = true,
        profileName: String? = "Developer",
        taskID: String? = "task-1",
        taskAttemptOrdinal: Int? = 2,
        modelID: String? = "gpt-test",
        currentActivity: String? = "Reading files",
        currentToolName: String? = "local.read",
        latestOutput: String? = "line one\nline two",
        latestError: String? = "boom",
        parentAgentID: String? = nil,
        isDelegatedCoordinator: Bool = false
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: id,
            rootSessionID: "root-session",
            taskID: taskID,
            taskAttemptID: taskID.map { "\($0)-attempt" },
            taskAttemptOrdinal: taskAttemptOrdinal,
            name: name,
            profileID: "developer",
            profileName: profileName,
            profileRole: .developer,
            parentAgentID: parentAgentID,
            isDelegatedCoordinator: isDelegatedCoordinator,
            status: status,
            pending: pending,
            modelID: modelID,
            currentActivity: currentActivity,
            currentToolName: currentToolName,
            latestOutput: latestOutput,
            latestError: latestError,
            createdAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 2_000)
        )
    }

    @Test
    func renderSnapshotsPrintsAnOrdinaryAgentExactly() {
        let snapshot = Self.coordinatorContractSnapshot()

        #expect(
            DirectSubAgentRuntime.renderSnapshots([snapshot])
                == """
                Sub-agents:
                - agent-1 name=worker-1 status=running pending=true profile=Developer task=task-1 attempt=2 model=gpt-test tool=local.read
                  activity: Reading files
                """
        )
        #expect(
            DirectSubAgentRuntime.renderSnapshots([snapshot], includeLatestOutput: true)
                == """
                Sub-agents:
                - agent-1 name=worker-1 status=running pending=true profile=Developer task=task-1 attempt=2 model=gpt-test tool=local.read
                  activity: Reading files
                  latest_error: boom
                  latest_output:
                    line one
                    line two
                """
        )
    }

    @Test
    func renderSnapshotsPrintsOnlyTheAlwaysPresentFieldsForABareAgentAndJoinsSeveral() {
        let bare = Self.coordinatorContractSnapshot(
            id: "agent-2",
            name: "solo",
            status: .idle,
            pending: false,
            profileName: nil,
            taskID: nil,
            taskAttemptOrdinal: nil,
            modelID: nil,
            currentActivity: nil,
            currentToolName: nil,
            latestOutput: nil,
            latestError: nil
        )
        let ordinary = Self.coordinatorContractSnapshot()

        #expect(
            DirectSubAgentRuntime.renderSnapshots([bare], includeLatestOutput: true)
                == """
                Sub-agents:
                - agent-2 name=solo status=idle pending=false
                """
        )
        #expect(
            DirectSubAgentRuntime.renderSnapshots([bare, ordinary])
                == """
                Sub-agents:
                - agent-2 name=solo status=idle pending=false
                - agent-1 name=worker-1 status=running pending=true profile=Developer task=task-1 attempt=2 model=gpt-test tool=local.read
                  activity: Reading files
                """
        )
        #expect(DirectSubAgentRuntime.renderSnapshots([]) == "No delegated sub-agents.")
    }

    // MARK: - AgentSnapshot.init

    @Test
    func agentSnapshotInitializerCompilesWithOnlyTheRequiredArguments() {
        let snapshot = DirectSubAgentRuntime.AgentSnapshot(
            id: "agent-3",
            name: "minimal",
            status: .queued,
            pending: true,
            latestOutput: nil,
            latestError: nil,
            createdAt: Date(timeIntervalSince1970: 10),
            updatedAt: Date(timeIntervalSince1970: 20)
        )

        #expect(snapshot.id == "agent-3")
        #expect(snapshot.name == "minimal")
        #expect(snapshot.status == .queued)
        #expect(snapshot.pending)
        #expect(snapshot.createdAt == Date(timeIntervalSince1970: 10))
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 20))
        // Every optional argument keeps its default.
        #expect(snapshot.rootSessionID == "default")
        #expect(snapshot.taskID == nil)
        #expect(snapshot.profileID == nil)
        #expect(snapshot.profileName == nil)
        #expect(snapshot.profileRole == nil)
        #expect(snapshot.overviewBatchID == nil)
        #expect(!snapshot.isInCurrentOverviewWave)
        #expect(snapshot.latestOutput == nil)
        #expect(snapshot.latestError == nil)
        #expect(
            DirectSubAgentRuntime.renderSnapshots([snapshot])
                == """
                Sub-agents:
                - agent-3 name=minimal status=queued pending=true
                """
        )
    }

    // MARK: - Delegated coordinator identity

    @Test
    func renderSnapshotsPrintsTheCoordinatorAndParentAfterTheProfileAndOnlyWhenPresent() {
        let coordinator = Self.coordinatorContractSnapshot(
            id: "agent-lead",
            name: "lead",
            isDelegatedCoordinator: true
        )
        let child = Self.coordinatorContractSnapshot(
            id: "agent-worker",
            name: "worker",
            parentAgentID: "agent-lead"
        )
        let nestedCoordinator = Self.coordinatorContractSnapshot(
            id: "agent-nested",
            name: "nested",
            status: .idle,
            pending: false,
            profileName: nil,
            taskID: nil,
            taskAttemptOrdinal: nil,
            modelID: nil,
            currentActivity: nil,
            currentToolName: nil,
            latestOutput: nil,
            latestError: nil,
            parentAgentID: "agent-lead",
            isDelegatedCoordinator: true
        )

        #expect(
            DirectSubAgentRuntime.renderSnapshots([coordinator, child, nestedCoordinator])
                == """
                Sub-agents:
                - agent-lead name=lead status=running pending=true profile=Developer coordinator=true task=task-1 attempt=2 model=gpt-test tool=local.read
                  activity: Reading files
                - agent-worker name=worker status=running pending=true profile=Developer parent=agent-lead task=task-1 attempt=2 model=gpt-test tool=local.read
                  activity: Reading files
                - agent-nested name=nested status=idle pending=false coordinator=true parent=agent-lead
                """
        )
        #expect(
            DirectSubAgentRuntime.renderSnapshots([coordinator], includeLatestOutput: true)
                == """
                Sub-agents:
                - agent-lead name=lead status=running pending=true profile=Developer coordinator=true task=task-1 attempt=2 model=gpt-test tool=local.read
                  activity: Reading files
                  latest_error: boom
                  latest_output:
                    line one
                    line two
                """
        )
    }

    @Test
    func renderSnapshotsPrintsAnAgentWithoutCoordinatorOrParentIdentityAsBefore() {
        // `false` and a blank parent are the absence of the identity.
        let blankParent = Self.coordinatorContractSnapshot(
            parentAgentID: "  ",
            isDelegatedCoordinator: false
        )
        let ordinary = Self.coordinatorContractSnapshot()

        #expect(blankParent.parentAgentID == nil)
        #expect(
            DirectSubAgentRuntime.renderSnapshots([blankParent])
                == DirectSubAgentRuntime.renderSnapshots([ordinary])
        )
        let rendered = DirectSubAgentRuntime.renderSnapshots([blankParent], includeLatestOutput: true)
        #expect(!rendered.contains("coordinator="))
        #expect(!rendered.contains("parent="))
    }

    @Test
    func agentSnapshotInitializerDefaultsToAnOrdinaryAgentWithoutAParent() {
        let snapshot = DirectSubAgentRuntime.AgentSnapshot(
            id: "agent-4",
            name: "plain",
            status: .idle,
            pending: false,
            latestOutput: nil,
            latestError: nil,
            createdAt: Date(timeIntervalSince1970: 10),
            updatedAt: Date(timeIntervalSince1970: 20)
        )

        #expect(snapshot.parentAgentID == nil)
        #expect(!snapshot.isDelegatedCoordinator)
    }

    @Test
    func snapshotFromARecordCopiesTheParentAndTheCoordinatorFlag() async throws {
        let runtime = makeDirectSubAgentRuntime(backend: CapturingSubAgentRuntimeBackend())
        let now = Date(timeIntervalSince1970: 1_000)
        let cases: [(parentAgentID: String?, isDelegatedCoordinator: Bool)] = [
            (nil, false), (nil, true), ("agent-lead", false), ("agent-lead", true),
        ]

        for (parentAgentID, isDelegatedCoordinator) in cases {
            let record = DirectSubAgentRuntime.AgentRecord(
                id: "agent-record",
                sessionID: "agent-record_session",
                rootSessionID: "root",
                taskID: nil,
                taskAttemptID: nil,
                taskAttemptOrdinal: nil,
                name: "record",
                profileID: nil,
                profileName: nil,
                profileRole: .developer,
                parentAgentID: parentAgentID,
                isDelegatedCoordinator: isDelegatedCoordinator,
                delegatingSessionID: nil,
                inheritsFeatureExposures: false,
                workingDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true),
                allowedToolNames: nil,
                overviewBatchID: UUID(),
                backend: CapturingSubAgentRuntimeBackend(),
                createdAt: now,
                updatedAt: now,
                status: .idle,
                pendingPrompts: [],
                latestOutput: nil,
                latestError: nil,
                configuredModelID: nil,
                modelID: nil,
                runTask: nil
            )

            let snapshot = await runtime.snapshot(from: record)

            #expect(snapshot.parentAgentID == parentAgentID)
            #expect(snapshot.isDelegatedCoordinator == isDelegatedCoordinator)
        }
        await runtime.shutdown()
    }

    @Test
    func createdAgentRecordIsNeitherACoordinatorNorAChildAndKeepsItsDirectoryAndGrant() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = makeDirectSubAgentRuntime(backend: backend)

            let response = try await runtime.createAgents(
                arguments: ["name": .string("worker"), "profile": .string("Developer")],
                workingDirectory: workingDirectory,
                parentAllowedToolNames: nil,
                rootSessionID: "root"
            )

            let record = try #require(await runtime.agents.values.first)
            let session = try #require(await backend.createdSessions().first)
            #expect(record.parentAgentID == nil)
            #expect(!record.isDelegatedCoordinator)
            #expect(record.workingDirectory == workingDirectory)
            // The record keeps the grant the session was created with.
            #expect(record.allowedToolNames == session.allowedToolNames)
            #expect(record.allowedToolNames != nil)
            // Snapshots and their rendering stay those of an ordinary agent.
            let snapshot = try #require(await runtime.snapshots().first)
            #expect(snapshot.parentAgentID == nil)
            #expect(!snapshot.isDelegatedCoordinator)
            #expect(!response.contains("coordinator="))
            #expect(!response.contains("parent="))

            await runtime.shutdown()
        }
    }

    @Test
    func backendContextCarriesTheCoordinatorFlagThroughItsInitializersAndInjecting() {
        let ordinary = DirectSubAgentRuntime.BackendContext(
            requestedName: "worker",
            profile: nil
        )
        let coordinator = DirectSubAgentRuntime.BackendContext(
            requestedName: "lead",
            profile: nil,
            isDelegatedCoordinator: true
        )

        #expect(!ordinary.isDelegatedCoordinator)
        #expect(coordinator.isDelegatedCoordinator)
        // `injecting` keeps the flag unless it is passed.
        #expect(coordinator.injecting().isDelegatedCoordinator)
        #expect(coordinator.injecting(delegatingSessionID: "root").isDelegatedCoordinator)
        #expect(!ordinary.injecting().isDelegatedCoordinator)
        #expect(ordinary.injecting(isDelegatedCoordinator: true).isDelegatedCoordinator)
        #expect(!coordinator.injecting(isDelegatedCoordinator: false).isDelegatedCoordinator)
        // The internal initializer defaults to an ordinary child as well.
        let internallyBuilt = DirectSubAgentRuntime.BackendContext(
            requestedName: "worker",
            profile: nil,
            modelBinding: nil,
            modelSelection: nil,
            modelID: nil
        )
        #expect(!internallyBuilt.isDelegatedCoordinator)
        // Neither the routing identity nor the coordinator flag changes the
        // other fields of the copy.
        let injected = coordinator.injecting(delegatingSessionID: "root")
        #expect(injected.requestedName == "lead")
        #expect(injected.delegatingSessionID == "root")
    }

    @Test
    func runtimeConfigurationCarriesTheCoordinatorFlagThroughItsCopies() {
        let ordinary = AgentRuntimeConfiguration(
            modelID: "model-a",
            workingDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true),
            maxToolRounds: 4,
            toolAuthorizationHandler: nil
        )
        let coordinator = ordinary.withDelegatedCoordinator(true)

        #expect(!ordinary.isDelegatedCoordinator)
        #expect(coordinator.isDelegatedCoordinator)
        // The copy switches off again.
        #expect(!coordinator.withDelegatedCoordinator(false).isDelegatedCoordinator)
        // Every other `with...` copy keeps it.
        #expect(coordinator.withModelID("model-b").isDelegatedCoordinator)
        #expect(coordinator.withModelSettings(
            configuredContextWindowLimit: 4_096,
            generationParameterOverrides: nil
        ).isDelegatedCoordinator)
        #expect(coordinator.withToolAuthorizationHandler(nil).isDelegatedCoordinator)
        #expect(coordinator.withSwiftFeatureRuntime(nil).isDelegatedCoordinator)
        #expect(coordinator.withToolExecutionIdentity(
            agentID: "agent-lead",
            agentName: "lead"
        ).isDelegatedCoordinator)
        #expect(coordinator.withProfileIdentity(
            profileID: "developer",
            profileName: "Developer",
            profileRole: .developer
        ).isDelegatedCoordinator)
        #expect(coordinator.withDelegatingSessionID(
            "root",
            inheritsFeatureExposures: false
        ).isDelegatedCoordinator)
        // And the other `with...` copies of an ordinary configuration do not
        // switch it on.
        #expect(!ordinary.withModelID("model-b").withDelegatingSessionID(
            "root",
            inheritsFeatureExposures: true
        ).isDelegatedCoordinator)
    }

    @Test
    func applyingTheBackendContextPropagatesTheCoordinatorFlagWhetherOrNotTheModelIsLocked() {
        let profile = AgentProfileStore.defaultProfiles().first { $0.role == .developer }
        for locksModelToSession in [false, true] {
            let configuration = AgentRuntimeConfiguration(
                modelID: "model-a",
                workingDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true),
                maxToolRounds: 4,
                locksModelToSession: locksModelToSession,
                toolAuthorizationHandler: nil
            )

            let ordinary = configuration.applyingSubAgentBackendContext(
                DirectSubAgentRuntime.BackendContext(
                    requestedName: "worker",
                    profile: profile,
                    sharedChatSenderID: "agent-worker"
                )
            )
            let coordinator = configuration.applyingSubAgentBackendContext(
                DirectSubAgentRuntime.BackendContext(
                    requestedName: "lead",
                    profile: profile,
                    sharedChatSenderID: "agent-lead",
                    isDelegatedCoordinator: true
                )
            )

            #expect(!ordinary.isDelegatedCoordinator, "locksModelToSession: \(locksModelToSession)")
            #expect(coordinator.isDelegatedCoordinator, "locksModelToSession: \(locksModelToSession)")
            #expect(coordinator.agentID == "agent-lead")
        }
        // A configuration that was a coordinator is not one for the next
        // ordinary child built from it.
        let reused = AgentRuntimeConfiguration(
            modelID: "model-a",
            workingDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true),
            maxToolRounds: 4,
            toolAuthorizationHandler: nil
        ).withDelegatedCoordinator(true)
        #expect(!reused.applyingSubAgentBackendContext(
            DirectSubAgentRuntime.BackendContext(requestedName: "worker", profile: profile)
        ).isDelegatedCoordinator)
    }

    @Test
    func toolExecutionContextKeepsTheCoordinatorFlagWhenResolved() {
        let ordinary = ToolExecutionContext(isSubAgent: true)
        let coordinator = ToolExecutionContext(isSubAgent: true, isDelegatedCoordinator: true)

        #expect(!ToolExecutionContext().isDelegatedCoordinator)
        #expect(!ordinary.isDelegatedCoordinator)
        #expect(coordinator.isDelegatedCoordinator)
        #expect(ordinary != coordinator)
        #expect(coordinator.resolved(fallbackAgentID: nil).isDelegatedCoordinator)
        #expect(coordinator.resolved(fallbackAgentID: "agent-lead").isDelegatedCoordinator)
        #expect(!ordinary.resolved(fallbackAgentID: nil).isDelegatedCoordinator)
        #expect(!ordinary.resolved(fallbackAgentID: "agent-worker").isDelegatedCoordinator)
        #expect(!ToolExecutionContext().resolved(fallbackAgentID: nil).isDelegatedCoordinator)
        // Everything else of the context is resolved as before.
        let resolved = coordinator.resolved(fallbackAgentID: "agent-lead")
        #expect(resolved.agentID == "agent-lead")
        #expect(resolved.isSubAgent)
    }

    @Test
    func runtimeConfigurationBuildsTheToolExecutionContextWithEveryIdentityAndFlag() {
        let workingDirectory = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let configuration = AgentRuntimeConfiguration(
            modelID: "configured-model",
            workingDirectory: workingDirectory,
            maxToolRounds: 4,
            toolAuthorizationHandler: nil,
            agentID: "agent-lead",
            agentName: "lead",
            profileID: "organizer",
            profileName: "Organizer",
            profileRole: .organizer,
            delegatingSessionID: "root",
            inheritsFeatureExposures: true,
            isDelegatedCoordinator: true
        )

        // Every field of the configuration reaches the context, and the model
        // and the sub-agent flag are the ones the backend passes.
        #expect(
            configuration.toolExecutionContext(modelID: "backend-model", isSubAgent: true)
                == ToolExecutionContext(
                    agentID: "agent-lead",
                    agentName: "lead",
                    profileID: "organizer",
                    profileName: "Organizer",
                    profileRole: .organizer,
                    modelID: "backend-model",
                    isSubAgent: true,
                    delegatingSessionID: "root",
                    inheritsFeatureExposures: true,
                    isDelegatedCoordinator: true
                )
        )
        let withoutModel = configuration.toolExecutionContext(modelID: nil, isSubAgent: false)
        #expect(withoutModel.modelID == nil)
        #expect(!withoutModel.isSubAgent)
        #expect(withoutModel.isDelegatedCoordinator)

        // The two flags are carried independently, and an ordinary
        // configuration produces an ordinary context.
        let inheritsOnly = configuration.withDelegatedCoordinator(false)
            .toolExecutionContext(modelID: "backend-model", isSubAgent: true)
        #expect(inheritsOnly.inheritsFeatureExposures)
        #expect(!inheritsOnly.isDelegatedCoordinator)
        let coordinatorOnly = configuration.withDelegatingSessionID(
            "root",
            inheritsFeatureExposures: false
        ).toolExecutionContext(modelID: "backend-model", isSubAgent: true)
        #expect(!coordinatorOnly.inheritsFeatureExposures)
        #expect(coordinatorOnly.isDelegatedCoordinator)
        #expect(
            AgentRuntimeConfiguration(
                modelID: "configured-model",
                workingDirectory: workingDirectory,
                maxToolRounds: 4,
                toolAuthorizationHandler: nil
            ).toolExecutionContext(modelID: "backend-model", isSubAgent: false)
                == ToolExecutionContext(modelID: "backend-model")
        )
    }

    @Test
    func theCoordinatorFlagReachesTheToolExecutorOfARemoteBackend() async throws {
        for isDelegatedCoordinator in [false, true] {
            let context = DirectSubAgentRuntime.BackendContext(
                requestedName: "lead",
                profile: AgentProfileStore.defaultProfiles().first { $0.role == .developer },
                sharedChatSenderID: "agent-lead",
                sharedChatRoomID: "root",
                delegatingSessionID: "root",
                isDelegatedCoordinator: isDelegatedCoordinator
            )
            let configuration = AgentRuntimeConfiguration(
                modelID: "gpt-coordinator-propagation",
                workingDirectory: URL(
                    fileURLWithPath: "/tmp/coordinator-propagation",
                    isDirectory: true
                ),
                maxToolRounds: 1,
                toolAuthorizationHandler: nil
            ).applyingSubAgentBackendContext(context)
            #expect(configuration.isDelegatedCoordinator == isDelegatedCoordinator)

            let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
                configuration: configuration,
                mcpRuntime: DirectMCPToolRuntime(),
                resolvedModelSelection: Self.coordinatorContractRemoteSelection(
                    modelID: "gpt-coordinator-propagation"
                ),
                sharedChatSenderID: context.sharedChatSenderID,
                sharedChatRootSessionID: context.sharedChatRoomID
            )
            let client = try #require(backend as? RemoteGenerationClient)
            let toolExecutor = await client.toolExecutor
            let executionContext = await toolExecutor.toolExecutionContext

            #expect(executionContext.isSubAgent)
            #expect(executionContext.isDelegatedCoordinator == isDelegatedCoordinator)
            #expect(executionContext.delegatingSessionID == "root")
            #expect(executionContext.modelID == "gpt-coordinator-propagation")
            await client.shutdown()
        }
    }

    private static func coordinatorContractRemoteSelection(
        modelID: String
    ) -> AgentModelSelection {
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
}
