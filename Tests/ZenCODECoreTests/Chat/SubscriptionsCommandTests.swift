//
//  SubscriptionsCommandTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Environment credentials replace every account by design.
private var environmentProvidesNoCredentials: Bool {
    !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "chatgpt")
        && !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "claude")
}

/// `/subscriptions`: where the registry places it, when it is offered, and what
/// it does. Every case runs on a throwaway support directory and workspace
/// (`ChatFixture`), never on `~/.zencode`.
@Suite
struct SubscriptionsCommandTests {
    private static let workID = UUID()
    private static let primaryID = AgentSubscriptionAccountsManifest.primaryAccountID

    @Test("/subscriptions follows /models, which is unchanged; the facts show it in the shared and terminal registries")
    func theRegistryPlacesSubscriptionsAfterModels() throws {
        let commands = ChatCommandRegistry.sharedDescriptors
        let models = try #require(commands.firstIndex { $0.command == "/models" })
        #expect(commands[models] == ChatCommandDescriptor(
            command: "/models",
            summary: "switch model",
            help: "/models shows configured models and lets you switch the current session model."
        ))
        let subscriptions = commands[models + 1]
        #expect(subscriptions.command == "/subscriptions")
        #expect(subscriptions.scope == .shared && subscriptions.availability == .subscriptionAccounts)
        #expect(!subscriptions.availableDuringGeneration)

        let facts = TerminalChat.commandContext(
            builderAgentEnabled: false, telegramEnabled: false, liveVoiceModel: false, subscriptionAccounts: true
        )
        #expect(facts == .subscriptionAccounts)
        for registry in [ChatCommandRegistry(shared: commands), TerminalChat.commandRegistry] {
            #expect(!registry.visibleDescriptors(in: []).map(\.command).contains("/subscriptions"))
            let visible = registry.visibleDescriptors(in: facts).map(\.command)
            #expect(visible[try #require(visible.firstIndex(of: "/models")) + 1] == "/subscriptions")
        }
    }

    @Test("Only the accounts of the model's ChatGPT or Claude subscription count, and the environment's credentials replace them", .enabled(if: environmentProvidesNoCredentials))
    func theFactFollowsTheModelAndItsAccounts() async throws {
        try await ChatFixture.run { fixture in
            try Self.saveSettings(selected: "gpt")
            let controller = try Self.makeController(fixture)
            #expect(await controller.hasSwitchableSubscriptionAccounts())
            #expect(await controller.switchableSubscription(environment: ["CHATGPT_ACCESS_TOKEN": "token"]) == nil)
            #expect(await controller.switchableSubscription(environment: ["ANTHROPIC_ACCESS_TOKEN": "token"])?.accounts.count == 2)

            // Claude has one account, an API model has none, and so has ChatGPT without its second one.
            for (selected, hasWorkAccount) in [("sonnet", true), ("api", true), ("gpt", false)] {
                try Self.saveSettings(selected: selected, hasWorkAccount: hasWorkAccount)
                #expect(await !controller.hasSwitchableSubscriptionAccounts(), "\(selected)")
            }
        }
    }

    @Test("A different account is saved for the project and the session moves to it; the menu lists this provider's accounts, the project's marked", .enabled(if: environmentProvidesNoCredentials))
    func theMenuSwitchesTheProjectAccount() async throws {
        try await ChatFixture.run { fixture in
            try Self.saveSettings(selected: "gpt")
            let host = AccountMenuHost(answer: Self.workID)
            let hooks = await RecreationHooks()
            let controller = try Self.makeController(fixture, host: host)
            await controller.follow(hooks)

            let outcome = await controller.handleCommandLine("/subscriptions", context: .subscriptionAccounts)
            #expect(outcome.notices == [.subscriptionAccountSelected(name: "Work")])
            #expect(ProjectSubscriptionSelectionStore.load(workspaceRootURL: fixture.workspace) == ["chatgpt": Self.workID])
            #expect(await hooks.reasons == [.subscriptionChanged])
            let menu = try #require(await host.menus.first)
            #expect(menu.items.map(\.title) == ["Personal", "Work"])
            #expect(menu.items.map(\.isCurrent) == [true, false])
            #expect(menu.selectedID == Self.primaryID.uuidString)
        }
    }

    @Test("A cancelled menu, the same account, a hidden command, and a failed save change nothing", .enabled(if: environmentProvidesNoCredentials))
    func nothingChangesWithoutASavedChoice() async throws {
        try await ChatFixture.run { fixture in
            try Self.saveSettings(selected: "gpt")
            let cases: [(answer: UUID?, context: ChatCommandContext, notice: ChatSessionNotice)] = [
                (nil, .subscriptionAccounts, .subscriptionAccountUnchanged),
                (Self.primaryID, .subscriptionAccounts, .subscriptionAccountUnchanged),
                (Self.workID, [], .unknownCommand(line: "/subscriptions")),
            ]
            for (answer, context, expected) in cases {
                let host = AccountMenuHost(answer: answer)
                let hooks = await RecreationHooks()
                let controller = try Self.makeController(fixture, host: host)
                await controller.follow(hooks)

                let outcome = await controller.handleCommandLine("/subscriptions", context: context)
                #expect(outcome.notices == [expected])
                #expect(ProjectSubscriptionSelectionStore.load(workspaceRootURL: fixture.workspace).isEmpty)
                #expect(await hooks.reasons.isEmpty)
            }

            // The project's folder cannot be created under a file.
            try Data().write(to: fixture.support.appendingPathComponent("projects"))
            let hooks = await RecreationHooks()
            let controller = try Self.makeController(fixture, host: AccountMenuHost(answer: Self.workID))
            await controller.follow(hooks)
            let outcome = await controller.handleCommandLine("/subscriptions", context: .subscriptionAccounts)
            guard case let .operationFailed(description)? = outcome.notices.first, outcome.notices.count == 1 else {
                Issue.record("Expected one failure notice, got \(outcome.notices)")
                return
            }
            #expect(description.hasPrefix("unable to save the subscription account"))
            #expect(await hooks.reasons.isEmpty)
        }
    }

    // MARK: - Fixtures

    /// Settings with a ChatGPT subscription (Personal, and Work when `hasWorkAccount`), a Claude subscription
    /// with one account, and an API model; `selected` is the session's model.
    private static func saveSettings(selected: String, hasWorkAccount: Bool = true) throws {
        let chatGPT = CodexAgentCredentials(
            accessToken: "access", refreshToken: "refresh", expiresAt: Date(timeIntervalSince1970: 2_000_000_000), accountID: "account"
        )
        let claude = AnthropicSubscriptionCredentials(
            accessToken: "access", refreshToken: "refresh", expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
        let provider = AgentSettingsProviderManifest(name: "Test", baseURL: "https://example.invalid/v1", chatEndpoint: .chatCompletions)
        try AgentSettingsManifestStore.save(AgentSettingsManifest(
            providers: [provider],
            models: [
                AgentSettingsModelManifest(id: "gpt", kind: .remoteAPI, modelID: "gpt-5", provider: AgentRemoteProvider(id: "chatgpt", modelID: "gpt-5")),
                AgentSettingsModelManifest(id: "sonnet", kind: .remoteAPI, modelID: "sonnet", provider: AgentRemoteProvider(id: "claude", modelID: "sonnet")),
                AgentSettingsModelManifest(id: "api", kind: .remoteAPI, modelID: "api", providerID: provider.id),
            ],
            selectedModelID: selected,
            chatGPTSubscriptionCredentials: chatGPT,
            anthropicSubscriptionCredentials: claude,
            subscriptionAccounts: AgentSubscriptionAccountsManifest(chatGPT: AgentSubscriptionAccounts(
                primaryName: "Personal",
                additional: hasWorkAccount ? [AgentSubscriptionAccount(id: workID, name: "Work", credentials: chatGPT)] : []
            ))
        ))
    }

    private static func makeController(
        _ fixture: ChatFixture,
        host: (any ChatInteractionHost)? = nil
    ) throws -> ChatSessionController {
        try AgentProfileStore.ensureDefaultManifestExists()
        return try fixture.makeController(
            configuration: AgentConfiguration(arguments: ["zen", "--working-directory", fixture.workspace.path]),
            backendFactory: { _, _ in RecordingBackend() },
            host: host
        )
    }
}

/// Answers the account menu with `answer` (`nil` cancels it) and keeps the menus it was asked.
private actor AccountMenuHost: ChatInteractionHost {
    nonisolated let capabilities: ChatChannelCapabilities = [.singleChoice]
    private let answer: UUID?
    private(set) var menus: [(items: [ChatChoiceItem], selectedID: String?)] = []

    init(answer: UUID?) {
        self.answer = answer
    }

    func requestToolConsent(_ request: AgentToolAuthorizationRequest) async -> ChatConsentDecision? {
        nil
    }

    func chooseOne(title: String, items: [ChatChoiceItem], selectedID: String?) async -> String? {
        menus.append((items, selectedID))
        return answer?.uuidString
    }
}

/// Records why the session was created anew.
@ChatSessionActor
private final class RecreationHooks: ChatSessionChannelHooks {
    private(set) var reasons: [ChatSessionRecreationReason] = []

    func sessionDidCreate(reason: ChatSessionRecreationReason) async {
        reasons.append(reason)
    }
}

extension ChatSessionController {
    fileprivate func follow(_ hooks: RecreationHooks) {
        channelHooks = hooks
    }
}
