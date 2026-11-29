//
//  DynamicPromptContextTests.swift
//  ZenCODECoreTests
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite("Dynamic prompt context")
struct DynamicPromptContextTests {

    @Test
    func wireContextIsOneLeadingUserMessageAndRoundTripsThroughSnapshot() throws {
        let dynamicContext = "Current task working directory for local tools:\n- Working directory path: /tmp/project"
        let history = [
            AgentRuntimeMessage(role: .user, content: "Implement the feature."),
            AgentRuntimeMessage(role: .assistant, content: "I will inspect the project.")
        ]
        let messages = RemoteGenerationClient.initialMessages(
            cwd: "/tmp/project",
            systemPrompt: "Stable instructions.",
            history: AgentRuntimeDynamicContext.inserting(dynamicContext, into: history),
            allowedToolNames: []
        )

        #expect(messages.count == 4)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[0]["content"] as? String == "Stable instructions.")
        #expect(messages[1]["role"] as? String == "user")
        #expect((messages[1]["content"] as? String)?.hasPrefix(AgentRuntimeDynamicContext.marker) == true)

        let snapshot = RemoteGenerationClient.snapshotMessages(from: messages)
        #expect(snapshot.systemPrompt == "Stable instructions.")
        #expect(snapshot.dynamicContext == dynamicContext)
        #expect(snapshot.history == history)

        let restoredMessages = RemoteGenerationClient.initialMessages(
            cwd: "/tmp/project",
            systemPrompt: snapshot.systemPrompt,
            history: AgentRuntimeDynamicContext.inserting(
                snapshot.dynamicContext,
                into: snapshot.history
            ),
            allowedToolNames: []
        )
        let restoredSnapshot = RemoteGenerationClient.snapshotMessages(from: restoredMessages)
        #expect(restoredSnapshot.systemPrompt == snapshot.systemPrompt)
        #expect(restoredSnapshot.dynamicContext == snapshot.dynamicContext)
        #expect(restoredSnapshot.history == snapshot.history)
    }

    @Test
    func compactionKeepsDynamicContextOutsideTheSummary() throws {
        let dynamicContext = "Working directory: /tmp/project\nActive approved plan progress: keep task context current."
        let history = (0..<16).flatMap { index in
            [
                AgentRuntimeMessage(
                    role: .user,
                    content: "User request \(index): " + String(repeating: "details ", count: 45)
                ),
                AgentRuntimeMessage(
                    role: .assistant,
                    content: "Assistant response \(index): " + String(repeating: "analysis ", count: 45)
                )
            ]
        }
        let snapshot = AgentRuntimeSessionSnapshot(
            sessionID: "dynamic-compaction",
            workingDirectoryPath: "/tmp/project",
            systemPrompt: "Stable instructions.",
            dynamicContext: dynamicContext,
            cacheKey: "cache",
            history: history,
            allowedToolNames: [],
            thinkingSelection: nil,
            preserveThinking: false
        )

        let result = AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            snapshot.compactionInputMessages,
            budget: AgentConversationCompactionBudget(contextWindowTokens: 1_000),
            force: true
        )
        let compacted = snapshot.applyingCompaction(result)

        #expect(result.wasCompacted)
        #expect(compacted.dynamicContext == dynamicContext)
        #expect(compacted.history.first?.content.hasPrefix(AgentRuntimeDynamicContext.marker) == false)
        #expect(
            result.messages.filter {
                AgentRuntimeDynamicContext.context(from: $0) != nil
            }.count == 1
        )
        #expect(
            compacted.systemPrompt?.contains(
                AgentConversationCompactionSupport.memorySummaryHeader
            ) == true
        )
    }

    @Test
    func chatGPTPromptCacheIdentityCanonicalizesToolsButExcludesDynamicContext() {
        func configuration(
            workingDirectory: String,
            allowedTools: Set<String>,
            history: [AgentRuntimeMessage] = []
        ) -> ChatGPTSubscriptionGenerationClient.RequestConfiguration {
            ChatGPTSubscriptionGenerationClient.RequestConfiguration(
                modelID: "gpt-5.5",
                workingDirectory: workingDirectory,
                systemPrompt: "Stable instructions.",
                sessionKey: "shared-session",
                connectionScopeID: nil,
                history: history,
                allowedToolNames: allowedTools,
                thinkingSelection: nil,
                appMode: false
            )
        }

        let first = ChatGPTSubscriptionGenerationClient.SessionIdentity(
            configuration: configuration(
                workingDirectory: "/tmp/one",
                allowedTools: ["local.read", " git.status "],
                history: [
                    AgentRuntimeMessage(
                        role: .user,
                        content: AgentRuntimeDynamicContext.marker + "First dynamic context."
                    )
                ]
            )
        )
        let canonicallyEquivalent = ChatGPTSubscriptionGenerationClient.SessionIdentity(
            configuration: configuration(
                workingDirectory: "/tmp/two",
                allowedTools: ["git.status", "local.read", " local.read "],
                history: [
                    AgentRuntimeMessage(
                        role: .user,
                        content: AgentRuntimeDynamicContext.marker + "Second dynamic context."
                    )
                ]
            )
        )
        let differentTools = ChatGPTSubscriptionGenerationClient.SessionIdentity(
            configuration: configuration(
                workingDirectory: "/tmp/two",
                allowedTools: ["git.status", "web.fetch"]
            )
        )

        #expect(first == canonicallyEquivalent)
        #expect(first.promptCachePersistenceKey == canonicallyEquivalent.promptCachePersistenceKey)
        #expect(first != differentTools)
        #expect(first.promptCachePersistenceKey != differentTools.promptCachePersistenceKey)
    }
}
