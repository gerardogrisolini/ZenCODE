//
//  SubscriptionAccountIsolationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The remote state of a conversation stays with the subscription account
/// that produced it. Every test works in its own UUID-named support directory
/// and preferences suite.
@Suite
struct SubscriptionAccountIsolationTests {
    private typealias Client = ChatGPTSubscriptionGenerationClient

    private static func identity(_ accountID: UUID?) -> Client.SessionIdentity {
        Client.SessionIdentity(configuration: Client.RequestConfiguration(
            modelID: nil, workingDirectory: "/w", systemPrompt: "p", sessionKey: "s", connectionScopeID: nil,
            history: [], allowedToolNames: nil, thinkingSelection: nil, appMode: false, subscriptionAccountID: accountID
        ))
    }

    @Test("An additional account has its own prompt-cache keys; A → B → A finds A's, the primary identity is unchanged")
    func promptCacheKeysStayWithTheirAccount() throws {
        let primary = Self.identity(nil), work = Self.identity(UUID())
        // The digest the primary identity had before accounts existed.
        #expect(primary.promptCachePersistenceKey == "sha256:e8dba1831d9b27b47fa11c85240e2d6fb37a6ab5e1b5d0be843dd7ccef829c4e")
        #expect(work != primary && work.promptCachePersistenceKey != primary.promptCachePersistenceKey)

        let suiteName = "ZenCODE-prompt-cache-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        func store(_ key: String, _ identity: Client.SessionIdentity) -> String {
            Client.resolveAndStorePromptCacheKey(key, for: identity.promptCachePersistenceKey, userDefaults: defaults).promptCacheKey
        }
        #expect(store("a", primary) == "a")
        #expect(store("b", work) == "b")
        #expect(store("new", primary) == "a")
    }

    @Test("A saved session replays response ids and encrypted reasoning only on the account that produced them")
    func replayMetadataStaysWithItsAccount() async throws {
        try await ChatFixture.run { fixture in
            let workID = UUID()
            let history = [
                AgentRuntimeMessage(role: .user, content: "Hi"),
                AgentRuntimeMessage(role: .assistant, content: "A", reasoningItemsJSON: "[\"a\"]", providerResponseID: "resp-a"),
                AgentRuntimeMessage(role: .user, content: "Again"),
                AgentRuntimeMessage(
                    role: .assistant, content: "B", reasoningItemsJSON: "[\"b\"]", providerResponseID: "resp-b",
                    subscriptionAccountID: workID
                ),
            ]
            // A message of the primary account encodes as before accounts existed.
            #expect(!String(decoding: try JSONEncoder().encode(history[1]), as: UTF8.self).contains("subscriptionAccountID"))
            let saved = try JSONDecoder().decode([AgentRuntimeMessage].self, from: JSONEncoder().encode(history))
            #expect(saved == history)

            for (accountID, kept) in [(AgentSubscriptionAccountsManifest.primaryAccountID, "resp-a"), (workID, "resp-b")] {
                let client = Client(
                    configuration: AgentRuntimeConfiguration(
                        modelID: nil, workingDirectory: fixture.workspace, maxToolRounds: 1, toolAuthorizationHandler: nil
                    ),
                    subscriptionAccountID: accountID
                )
                await client.createSession(id: "s", cwd: fixture.workspace.path, history: saved)
                let replayed = try #require(await client.snapshotSession(id: "s")).history.filter { $0.providerResponseID != nil }
                #expect(replayed.map(\.providerResponseID) == [kept])
                #expect(replayed.map(\.reasoningItemsJSON) == [kept == "resp-a" ? "[\"a\"]" : "[\"b\"]"])
                #expect(replayed.map(\.subscriptionAccountID) == [kept == "resp-a" ? nil : workID])
                #expect(await client.continuationResponseID("s") == kept)
                await client.shutdown()
            }
        }
    }

    @Test("An account change recreates the session and clears the usage of the previous account")
    func anAccountChangeClearsTheUsage() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController(backendFactory: { _, _ in RecordingBackend() })
            let reducer = ChatSessionStateReducer(sessionID: "s", workingDirectory: fixture.workspace, defaultOrigin: .app)
            await controller.addObserver(reducer)
            let usage = DirectAgentSubscriptionUsageStatus(provider: "chatgpt", dailyUsedPercent: 40, weeklyUsedPercent: 60)
            await reducer.presentSubscriptionUsage(usage)
            // Another session of the same account keeps the usage.
            await reducer.sessionDidChange(sessionID: "t")
            #expect(await reducer.snapshot.turn.subscriptionUsage == usage)

            try await controller.applySubscriptionAccountChange()
            #expect(await reducer.snapshot.turn.subscriptionUsage == nil)

            let statusBar = TerminalStatusBar(isEnabled: false)
            await statusBar.update(subscriptionUsage: usage)
            await statusBar.reset()
            #expect(await statusBar.subscriptionUsage == usage)
            await statusBar.reset(clearsSubscriptionUsage: true)
            #expect(await statusBar.subscriptionUsage == nil)
        }
    }
}

extension ChatGPTSubscriptionGenerationClient {
    fileprivate func continuationResponseID(_ sessionID: String) -> String? {
        sessions[sessionID]?.continuation?.responseID
    }
}

extension TerminalStatusBar {
    fileprivate var subscriptionUsage: DirectAgentSubscriptionUsageStatus? { state.latestSubscriptionUsage }
}
