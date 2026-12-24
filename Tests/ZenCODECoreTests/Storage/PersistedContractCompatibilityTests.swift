//
//  PersistedContractCompatibilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
@testable import ZenCODECore
import Testing

@Suite("Persisted contract compatibility")
struct PersistedContractCompatibilityTests {
    @Test
    func legacyProviderProfilesMigrateInMemoryWithoutUsingDisplayName() throws {
        let openRouter = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "ChatGPT Subscription",
              "baseURL": "https://openrouter.ai/api/v1/",
              "chatEndpoint": "chat_completions"
            }
            """#
        )
        let customResponses = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "id": "22222222-2222-2222-2222-222222222222",
              "name": "OpenAI",
              "baseURL": "https://example.test/v1",
              "chatEndpoint": "responses"
            }
            """#
        )

        #expect(openRouter.providerProfileID == .openRouter)
        #expect(openRouter.protocolProfileID == .openAIChatCompletions)
        #expect(openRouter.authPolicy == .apiKeyRequired)
        #expect(customResponses.providerProfileID == .custom)
        #expect(customResponses.protocolProfileID == .openAIResponses)
        #expect(customResponses.authPolicy == .apiKeyOptional)
    }

    @Test
    func legacyHostedProvidersMigrateToNominalProfilesWithoutCustomFallback() throws {
        func legacy(_ json: String) throws -> AgentSettingsProviderManifest {
            try decode(AgentSettingsProviderManifest.self, from: json)
        }

        let zaiAPI = try legacy(#"""
        {
          "id": "aaaaaaaa-1111-1111-1111-111111111111",
          "name": "My own label",
          "baseURL": "https://api.z.ai/api/paas/v4",
          "chatEndpoint": "chat_completions"
        }
        """#)
        let zaiCodingPlan = try legacy(#"""
        {
          "id": "aaaaaaaa-2222-2222-2222-222222222222",
          "name": "Renamed plan",
          "baseURL": "https://api.z.ai/api/coding/paas/v4",
          "chatEndpoint": "chat_completions"
        }
        """#)
        let gemini = try legacy(#"""
        {
          "id": "aaaaaaaa-3333-3333-3333-333333333333",
          "name": "Google",
          "baseURL": "https://generativelanguage.googleapis.com/v1beta/openai",
          "chatEndpoint": "chat_completions"
        }
        """#)
        let deepSeek = try legacy(#"""
        {
          "id": "aaaaaaaa-4444-4444-4444-444444444444",
          "name": "reasoning",
          "baseURL": "https://api.deepseek.com/v1",
          "chatEndpoint": "chat_completions"
        }
        """#)
        let kimiCN = try legacy(#"""
        {
          "id": "aaaaaaaa-5555-5555-5555-555555555555",
          "name": "moonshot",
          "baseURL": "https://api.moonshot.cn/v1",
          "chatEndpoint": "chat_completions"
        }
        """#)

        #expect(zaiAPI.providerProfileID == .zAI)
        #expect(zaiAPI.protocolProfileID == .openAIChatCompletions)
        #expect(zaiAPI.authPolicy == .apiKeyRequired)
        #expect(zaiCodingPlan.providerProfileID == .zAI)
        #expect(zaiCodingPlan.protocolProfileID == .zaiCodingPlan)
        #expect(zaiCodingPlan.authPolicy == .apiKeyRequired)
        #expect(gemini.providerProfileID == .googleGemini)
        #expect(gemini.protocolProfileID == .openAIChatCompletions)
        #expect(gemini.authPolicy == .apiKeyRequired)
        #expect(deepSeek.providerProfileID == .deepSeek)
        #expect(deepSeek.protocolProfileID == .openAIChatCompletions)
        #expect(deepSeek.authPolicy == .apiKeyRequired)
        #expect(kimiCN.providerProfileID == .moonshot)
        #expect(kimiCN.protocolProfileID == .openAIChatCompletions)
        #expect(kimiCN.authPolicy == .apiKeyRequired)

        let displayNameTrap = try legacy(#"""
        {
          "id": "aaaaaaaa-6666-6666-6666-666666666666",
          "name": "Z.ai Coding Plan Kimi DeepSeek Gemini",
          "baseURL": "https://unrelated.example/v1",
          "chatEndpoint": "chat_completions"
        }
        """#)
        #expect(displayNameTrap.providerProfileID == .custom)
        #expect(displayNameTrap.protocolProfileID == .openAIChatCompletions)
        #expect(displayNameTrap.authPolicy == .apiKeyOptional)

        #expect(throws: DecodingError.self) {
            try decode(
                AgentSettingsProviderManifest.self,
                from: #"""
                {
                  "id": "aaaaaaaa-7777-7777-7777-777777777777",
                  "name": "Invalid",
                  "baseURL": "https://api.z.ai/api/coding/paas/v4",
                  "chatEndpoint": "chat_completions",
                  "providerProfileID": "moonshot",
                  "protocolProfileID": "zai.coding-plan",
                  "authPolicy": "api_key_required"
                }
                """#
            )
        }
    }

    // Regression: a legacy api.openai.com provider migrates with a required
    // API key instead of the permissive optional policy.
    @Test
    func legacyOpenAIBaseURLMigratesToAPIKeyRequiredProfile() throws {
        let openAIChat = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "id": "bbbbbbbb-1111-1111-1111-111111111111",
              "name": "Whatever label",
              "baseURL": "https://api.openai.com/v1",
              "chatEndpoint": "chat_completions"
            }
            """#
        )
        let openAIResponses = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "id": "bbbbbbbb-2222-2222-2222-222222222222",
              "name": "OpenAI-ish",
              "baseURL": "https://api.openai.com/v1",
              "chatEndpoint": "responses"
            }
            """#
        )

        #expect(openAIChat.providerProfileID == .openAI)
        #expect(openAIChat.protocolProfileID == .openAIChatCompletions)
        #expect(openAIChat.authPolicy == .apiKeyRequired)
        #expect(openAIChat.authPolicy.requiresAPIKey)
        #expect(openAIResponses.providerProfileID == .openAI)
        #expect(openAIResponses.protocolProfileID == .openAIResponses)
        #expect(openAIResponses.authPolicy == .apiKeyRequired)
    }

    @Test
    func legacySubscriptionIdentityAndDispatchProfilesArePreserved() throws {
        // The stable `chatgpt` key alone selects the subscription profiles, as
        // the former fixed UUID did (`AgentProviderKeyMigration` rewrites that
        // UUID to the key before decoding).
        let chatGPT = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "id": "chatgpt",
              "name": "Renamed connection",
              "baseURL": "https://irrelevant.example/v1",
              "chatEndpoint": "chat_completions"
            }
            """#
        )
        let claude = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "id": "44444444-4444-4444-4444-444444444444",
              "name": "Renamed connection",
              "baseURL": "anthropic://subscription",
              "chatEndpoint": "responses"
            }
            """#
        )

        #expect(chatGPT.id == AgentRemoteProvider.chatGPTSubscriptionProviderID)
        #expect(chatGPT.baseURL == "https://irrelevant.example/v1")
        #expect(chatGPT.protocolProfileID == .openAIChatGPTSubscription)
        #expect(chatGPT.authPolicy == .chatGPTSubscription)
        #expect(chatGPT.remoteProvider(modelID: "chatgpt:test").isChatGPTSubscriptionProvider)
        // A non-key id is kept as is (lowercased); the base URL selects the profile.
        #expect(claude.id == "44444444-4444-4444-4444-444444444444")
        #expect(claude.baseURL == AgentRemoteProvider.anthropicSubscriptionBaseURL)
        #expect(claude.protocolProfileID == .anthropicClaudeSubscription)
        #expect(claude.authPolicy == .anthropicSubscription)
        #expect(claude.remoteProvider(modelID: "claude:test").isAnthropicSubscriptionProvider)
    }

    @Test
    func providerProfilesRoundTripInCurrentManifestVersionAndInvalidCombinationsFailClosed() throws {
        let provider = AgentSettingsProviderManifest(
            id: "custom",
            name: "Local responses",
            baseURL: "http://127.0.0.1:8080/v1",
            chatEndpoint: .responses,
            providerProfileID: .custom,
            protocolProfileID: .openAIResponses,
            authPolicy: .noAuthentication
        )
        let manifest = AgentSettingsManifest(providers: [provider], models: [])
        let encoded = try JSONEncoder().encode(manifest)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let encodedProviders = try #require(object["providers"] as? [[String: Any]])
        let encodedProvider = try #require(encodedProviders.first)
        let reloaded = try JSONDecoder().decode(AgentSettingsManifest.self, from: encoded)

        #expect(object["version"] as? Int == AgentSettingsManifest.currentVersion)
        #expect(encodedProvider["providerProfileID"] as? String == "custom")
        #expect(encodedProvider["protocolProfileID"] as? String == "openai.responses")
        #expect(encodedProvider["authPolicy"] as? String == "none")
        #expect(reloaded.providers.first == provider)

        #expect(throws: DecodingError.self) {
            try decode(
                AgentSettingsProviderManifest.self,
                from: #"""
                {
                  "id": "33333333-3333-3333-3333-333333333333",
                  "name": "Invalid",
                  "baseURL": "https://example.test/v1",
                  "chatEndpoint": "responses",
                  "providerProfileID": "custom",
                  "protocolProfileID": "openai.chatgpt-subscription",
                  "authPolicy": "api_key_optional"
                }
                """#
            )
        }
    }

    @Test
    func newHostedAndPlanProviderProfilesRoundTripAndIncompatiblePairsFailClosed() throws {
        let kimiCode = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "name": "Kimi Code",
              "baseURL": "https://api.kimi.ai/coding/v1",
              "chatEndpoint": "chat_completions",
              "providerProfileID": "moonshot",
              "protocolProfileID": "moonshot.kimi-code",
              "authPolicy": "api_key_required"
            }
            """#
        )
        let qwenTokenPlan = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "name": "Qwen Token Plan",
              "baseURL": "https://token-plan.maas.qwencloudapi.com/compatible-mode/v1",
              "chatEndpoint": "chat_completions",
              "providerProfileID": "qwen",
              "protocolProfileID": "qwen.token-plan",
              "authPolicy": "api_key_required"
            }
            """#
        )
        let xai = try decode(
            AgentSettingsProviderManifest.self,
            from: #"""
            {
              "name": "Grok API (xAI)",
              "baseURL": "https://api.x.ai/v1",
              "chatEndpoint": "chat_completions",
              "providerProfileID": "xai",
              "protocolProfileID": "openai.chat-completions",
              "authPolicy": "api_key_required"
            }
            """#
        )

        let expected: [(AgentSettingsProviderManifest, String, AgentProviderProfileID, AgentProtocolProfileID, String)] = [
            (kimiCode, "kimi-code", .moonshot, .kimiCode, "moonshot.kimi-code"),
            (qwenTokenPlan, "qwen-token-plan", .qwen, .qwenTokenPlan, "qwen.token-plan"),
            (xai, "xai", .xAI, .openAIChatCompletions, "openai.chat-completions")
        ]
        for (provider, key, providerProfile, protocolProfile, protocolRawValue) in expected {
            // Without an id the provider receives its stable key.
            #expect(provider.id == key)
            #expect(AgentRemoteProvider.knownProviderIDs.contains(key))
            #expect(provider.providerProfileID == providerProfile)
            #expect(provider.protocolProfileID == protocolProfile)
            #expect(provider.authPolicy == .apiKeyRequired)
            #expect(provider.chatEndpoint == .chatCompletions)

            let encoded = try JSONEncoder().encode(provider)
            let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(object["id"] as? String == key)
            #expect(object["providerProfileID"] as? String == providerProfile.rawValue)
            #expect(object["protocolProfileID"] as? String == protocolRawValue)
            #expect(object["authPolicy"] as? String == "api_key_required")
            let reloaded = try JSONDecoder().decode(AgentSettingsProviderManifest.self, from: encoded)
            #expect(reloaded == provider)
            #expect(reloaded.remoteProvider(modelID: "model").protocolProfileID == protocolProfile)
        }

        #expect(throws: DecodingError.self) {
            try decode(
                AgentSettingsProviderManifest.self,
                from: #"""
                {
                  "id": "zai",
                  "name": "Invalid",
                  "baseURL": "https://api.kimi.ai/coding/v1",
                  "chatEndpoint": "chat_completions",
                  "providerProfileID": "zai",
                  "protocolProfileID": "moonshot.kimi-code",
                  "authPolicy": "api_key_required"
                }
                """#
            )
        }
        #expect(throws: DecodingError.self) {
            try decode(
                AgentSettingsProviderManifest.self,
                from: #"""
                {
                  "id": "moonshot",
                  "name": "Invalid",
                  "baseURL": "https://token-plan.maas.qwencloudapi.com/compatible-mode/v1",
                  "chatEndpoint": "chat_completions",
                  "providerProfileID": "moonshot",
                  "protocolProfileID": "qwen.token-plan",
                  "authPolicy": "api_key_required"
                }
                """#
            )
        }
    }

    @Test
    func settingsProfileAndPermissionsFixturesRemainReadable() throws {
        let settings = try decode(
            AgentSettingsManifest.self,
            from: #"""
            {
              "version": 10,
              "providers": [{
                "id": "11111111-1111-1111-1111-111111111111",
                "name": "Example Remote",
                "baseURL": "https://example.test/v1/",
                "chatEndpoint": "responses"
              }],
              "models": [{
                "id": "example/model",
                "kind": "remoteAPI",
                "title": "Example Model",
                "llmID": "example/model-v1",
                "modelID": "example/model",
                "providerID": "11111111-1111-1111-1111-111111111111",
                "context": { "configuredWindowLimit": 32768 },
                "thinking": { "options": ["off", "high"], "default": "high" }
              }],
              "selected": { "modelID": "example/model-v1", "thinking": "high" },
              "remoteAPIKeysByProviderID": {
                "11111111-1111-1111-1111-111111111111": "test-token"
              },
              "localExecAllowedCommands": ["swift", "git"]
            }
            """#
        )
        let profiles = try decode(
            AgentProfileManifest.self,
            from: #"""
            {
              "version": 1,
              "agents": [{
                "id": "reviewer",
                "name": "Reviewer",
                "instructions": "Review changes only.",
                "symbolName": "eye",
                "role": "reviewer",
                "tools": ["files", "git"],
                "skills": [{
                  "name": "review",
                  "title": "Review",
                  "summary": "Inspect proposed changes.",
                  "symbolName": "checkmark"
                }],
                "modelID": "example/model",
                "modelProvider": "Example Remote",
                "thinkingSelection": "high"
              }]
            }
            """#
        )
        let permissions = try decode(
            AgentPermissionsManifest.self,
            from: #"""
            {
              "version": 1,
              "localExecAllowedCommands": ["swift test --filter Focused", "git status"]
            }
            """#
        )

        #expect(settings.selectedModelID == "example/model")
        #expect(settings.version == 10)
        #expect(settings.selectedThinkingSelection == .high)
        #expect(settings.providers.first?.baseURL == "https://example.test/v1")
        #expect(settings.providers.first?.providerProfileID == .custom)
        #expect(settings.providers.first?.protocolProfileID == .openAIResponses)
        #expect(settings.providers.first?.authPolicy == .apiKeyOptional)
        #expect(settings.models.first?.configuredContextWindowLimit == 32_768)
        #expect(settings.models.first?.defaultThinkingSelection == .high)
        #expect(settings.remoteAPIKeysByProviderID.count == 1)
        #expect(settings.localExecAllowedCommands == ["swift", "git"])
        #expect(profiles.agents.first?.skills.first?.name == "review")
        #expect(profiles.agents.first?.role == .reviewer)
        #expect(profiles.agents.first?.thinkingSelection == .high)
        #expect(permissions.localExecAllowedCommands == ["swift test --filter Focused", "git status"])
        // The operations are an addition: absent in a file of an earlier
        // version, and not written while there are none.
        #expect(permissions.allowedOperations.isEmpty)
        #expect(try !String(decoding: JSONEncoder().encode(permissions), as: UTF8.self).contains("allowedOperations"))
        let operation = AgentPermissionsManifest.AllowedOperation(tool: "sample.push", command: "push main")
        let extended = AgentPermissionsManifest(
            localExecAllowedCommands: ["ls"], allowedOperations: [operation, operation]
        )
        #expect(extended.allowedOperations == [operation])
        #expect(try JSONDecoder().decode(AgentPermissionsManifest.self, from: JSONEncoder().encode(extended)) == extended)

        let reloadedSettings = try JSONDecoder().decode(
            AgentSettingsManifest.self,
            from: JSONEncoder().encode(settings)
        )
        let reloadedProfiles = try JSONDecoder().decode(
            AgentProfileManifest.self,
            from: JSONEncoder().encode(profiles)
        )
        let reloadedPermissions = try JSONDecoder().decode(
            AgentPermissionsManifest.self,
            from: JSONEncoder().encode(permissions)
        )
        #expect(reloadedSettings.selectedModelID == settings.selectedModelID)
        #expect(reloadedSettings.selectedThinkingSelection == settings.selectedThinkingSelection)
        #expect(reloadedSettings.models == settings.models)
        #expect(reloadedSettings.remoteAPIKeysByProviderID == settings.remoteAPIKeysByProviderID)
        #expect(reloadedProfiles.agents == profiles.agents)
        #expect(reloadedPermissions == permissions)
    }

    static func encodedObject(_ manifest: AgentSettingsManifest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])
    }

    func decode<T: Decodable>(_ type: T.Type, from fixture: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(fixture.utf8))
    }
}
