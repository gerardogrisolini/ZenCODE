//
//  DirectToolExecutorFeatureExposureTests+Inheritance.swift
//  ZenCODE
//
//  Inheritance, announcement and delegation identity tests of the feature
//  exposure, with the coordinator and child executor fixtures they use.
//

import FeatureMCPBridgeKit
import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectToolExecutorFeatureExposureTests {
    // MARK: - Inheritance and announcement

    @Test
    func aSameProfileChildInheritsByIDNotThroughItsAllowlistAndTheAnnouncementIsAppendedOnce() async throws {
        let fixture = try FeatureFixture()
        defer { fixture.remove() }
        let backend = CapturingSubAgentRuntimeBackend()
        let recorder = SubAgentFactoryRecorder()
        let executor = Self.developerCoordinator(fixture: fixture, backend: backend, recorder: recorder)
        let allowlist: Set<String> = ["local.read", "agent.create", "agent.list"]
        await fixture.runtime.exposeForTesting(FeatureFixture.featureID, sessionID: Self.coordinatorSessionID)

        let sameProfile = try await executor.executeThrowingResult(
            sessionID: Self.coordinatorSessionID,
            toolCall: Self.agentCreateCall(name: "same-profile-worker", profile: "Developer"),
            workingDirectory: fixture.rootURL,
            allowedToolNames: allowlist
        ).output
        let otherProfile = try await executor.executeThrowingResult(
            sessionID: Self.coordinatorSessionID,
            toolCall: Self.agentCreateCall(name: "other-profile-worker", profile: "Reviewer"),
            workingDirectory: fixture.rootURL,
            allowedToolNames: allowlist
        ).output
        let builderProfile = try await executor.executeThrowingResult(
            sessionID: Self.coordinatorSessionID,
            toolCall: Self.agentCreateCall(name: "builder-worker", profile: "Builder"),
            workingDirectory: fixture.rootURL,
            allowedToolNames: allowlist
        ).output
        let list = try await executor.executeThrowingResult(
            sessionID: Self.coordinatorSessionID,
            toolCall: Self.toolCall("agent.list"),
            workingDirectory: fixture.rootURL,
            allowedToolNames: allowlist
        ).output

        #expect(sameProfile.components(separatedBy: Self.announcementPrefix).count == 2)
        #expect(sameProfile.hasSuffix(
            "\(Self.announcementPrefix) \(FeatureFixture.featureID) (built.run, tools with prefix `built.`). "
                + "Call them directly."
        ))
        for output in [otherProfile, builderProfile, list] {
            #expect(!output.contains(Self.announcementPrefix))
        }

        // No child allowlist names the feature: inheritance is by ID only.
        let sessions = await backend.createdSessions()
        #expect(sessions.count == 3)
        for session in sessions {
            let grant = try #require(session.allowedToolNames)
            #expect(!grant.contains("built.run"))
            #expect(!grant.contains("built."))
        }
        // Only the child with the coordinator's own profile inherits; a
        // Builder with another profile does not.
        #expect(recorder.contexts.map(\.inheritsFeatureExposures) == [true, false, false])
        #expect(recorder.contexts.map(\.delegatingSessionID)
            == Array(repeating: Self.coordinatorSessionID, count: 3))
        await executor.shutdown()
    }

    @Test
    func theDelegationIdentityReachesTheChildExecutorOfARemoteBackend() async throws {
        let builderProfile = try #require(
            AgentProfileStore.defaultProfiles().first { $0.role == .builder }
        )
        for inherits in [false, true] {
            let context = DirectSubAgentRuntime.BackendContext(
                requestedName: "Builder 1",
                profile: builderProfile,
                sharedChatSenderID: "builder-agent",
                sharedChatRoomID: Self.coordinatorSessionID,
                delegatingSessionID: Self.coordinatorSessionID,
                inheritsFeatureExposures: inherits
            )
            let configuration = AgentRuntimeConfiguration(
                modelID: "gpt-exposure-propagation",
                workingDirectory: URL(fileURLWithPath: "/tmp/exposure-propagation", isDirectory: true),
                maxToolRounds: 1,
                toolAuthorizationHandler: nil
            ).applyingSubAgentBackendContext(context)
            #expect(configuration.delegatingSessionID == Self.coordinatorSessionID)
            #expect(configuration.inheritsFeatureExposures == inherits)
            #expect(configuration.withModelID("other-model").delegatingSessionID == Self.coordinatorSessionID)
            #expect(configuration.withModelID("other-model").inheritsFeatureExposures == inherits)

            let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
                configuration: configuration,
                mcpRuntime: DirectMCPToolRuntime(),
                resolvedModelSelection: Self.remoteSelection(modelID: "gpt-exposure-propagation"),
                sharedChatSenderID: context.sharedChatSenderID,
                sharedChatRootSessionID: context.sharedChatRoomID
            )
            let client = try #require(backend as? RemoteGenerationClient)
            let toolExecutor = await client.toolExecutor
            let executionContext = await toolExecutor.toolExecutionContext
            #expect(executionContext.isSubAgent)
            #expect(executionContext.profileRole == .builder)
            #expect(executionContext.delegatingSessionID == Self.coordinatorSessionID)
            #expect(executionContext.inheritsFeatureExposures == inherits)
            #expect(await toolExecutor.featureExposureDelegatingSessionID == Self.coordinatorSessionID)
            #expect(await toolExecutor.featureExposureSessionID(for: "builder-agent_session")
                == (inherits ? Self.coordinatorSessionID : "builder-agent_session"))
            await client.shutdown()
        }
    }

    /// A coordinator with the Developer profile whose children are created
    /// through `backend` and recorded by `recorder`.
    private static func developerCoordinator(
        fixture: FeatureFixture,
        backend: CapturingSubAgentRuntimeBackend,
        recorder: SubAgentFactoryRecorder
    ) -> DirectToolExecutor {
        DirectToolExecutor(
            swiftFeatureRuntime: fixture.runtime,
            toolExecutionContext: ToolExecutionContext(
                profileID: AgentProfileRole.developer.rawValue,
                profileName: "Developer",
                profileRole: .developer
            ),
            subAgentContextualBackendFactory: { context in
                recorder.append(context)
                return backend
            },
            subAgentProfileResolver: builtInDirectSubAgentProfileResolver
        )
    }

    private static func agentCreateCall(name: String, profile: String) -> DirectAgentToolCall {
        let arguments: [String: Any] = ["name": name, "profile": profile, "prompt": "Work."]
        let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
        return DirectAgentToolCall(
            id: "agent-create-\(UUID().uuidString)",
            name: "agent.create",
            argumentsObject: arguments,
            argumentsJSON: data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        )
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
}
