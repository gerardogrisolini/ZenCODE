//
//  ZenCODESetupRunner+SubscriptionCredentials.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Detection of the ChatGPT and Claude subscription providers and the sign-in
//  that provides their credentials during setup.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    static func isChatGPTSubscriptionProvider(
        _ provider: AgentSettingsProviderManifest
    ) -> Bool {
        provider.id == AgentRemoteProvider.chatGPTSubscriptionProviderID
            || provider.baseURL == AgentRemoteProvider.chatGPTSubscriptionBaseURL
    }

    static func isAnthropicSubscriptionProvider(
        _ provider: AgentSettingsProviderManifest
    ) -> Bool {
        provider.id == AgentRemoteProvider.anthropicSubscriptionProviderID
            || provider.baseURL == AgentRemoteProvider.anthropicSubscriptionBaseURL
    }

    static func ensureChatGPTSubscriptionCredentials(
        loadCredentials: () async throws -> CodexAgentCredentials = {
            try await ChatGPTSubscriptionAuthService.loadValidCredentials(persistRefresh: false)
        }
    ) async throws -> CodexAgentCredentials {
        do {
            return try await loadCredentials()
        } catch is CancellationError {
            // A cooperative cancellation must not be mistaken for "not signed
            // in"; propagate it so the surrounding setup task unwinds.
            throw CancellationError()
        } catch {
            AgentOutput.standardError.writeString(
                "ChatGPT Subscription is not connected. Opening ChatGPT login in the browser.\n"
            )
        }

        return try await signInChatGPTSubscription()
    }

    /// A new ChatGPT sign-in in the browser: saved credentials are never reused.
    static func signInChatGPTSubscription() async throws -> CodexAgentCredentials {
        #if os(macOS)
        let session = try await ChatGPTSubscriptionAuthService.startSignIn(
            promptAuthorizationInput: { label in
                try promptSecret(label, allowEmpty: false)
            }
        )
        if session.isCallbackServerAvailable {
            AgentOutput.standardError.writeString(
                """
                Complete ChatGPT login in the browser.

                If the browser does not open, open this URL:
                \(session.authorizationURL.absoluteString)

                Waiting for sign-in...

                """
            )
        } else {
            AgentOutput.standardError.writeString(
                """
                The local ChatGPT sign-in callback server could not start (the
                port may already be in use); the browser will not redirect back
                automatically.

                After completing the login, paste the authorization code below.

                If the browser does not open, open this URL:
                \(session.authorizationURL.absoluteString)

                """
            )
        }
        let didOpen = await ChatGPTSubscriptionAuthService.openAuthorizationURL(
            session.authorizationURL
        )
        if !didOpen {
            throw ChatGPTSubscriptionAuthError.browserOpenFailed
        }
        let credentials = try await session.waitForCredentials(persist: false)
        #else
        let credentials = try await ChatGPTSubscriptionAuthService.signInWithDeviceCode(
            persist: false
        ) {
            url,
            code in
            AgentOutput.standardError.writeString(
                """
                Complete ChatGPT login at:
                \(url.absoluteString)

                Enter this code: \(code)

                Waiting for sign-in...

                """
            )
            _ = await ChatGPTSubscriptionAuthService.openAuthorizationURL(url)
        }
        #endif
        AgentOutput.standardError.writeString("ChatGPT Subscription connected.\n")
        return credentials
    }

    static func ensureAnthropicSubscriptionCredentials(
        loadCredentials: () async throws -> AnthropicSubscriptionCredentials = {
            try await AnthropicSubscriptionAuthService.loadValidCredentials(persistRefresh: false)
        },
        signIn: () async throws -> AnthropicSubscriptionCredentials = {
            try await signInAnthropicSubscription()
        }
    ) async throws -> AnthropicSubscriptionCredentials {
        try Task.checkCancellation()
        do {
            return try await loadCredentials()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AnthropicSubscriptionAuthError {
            // Missing credentials and explicitly rejected refresh grants need
            // a new sign-in; structural or transport errors surface unchanged.
            switch error {
            case .missingCredentials, .invalidCredentials, .refreshTokenRejected:
                try Task.checkCancellation()
                AgentOutput.standardError.writeString(
                    "Claude Subscription is not connected. Opening Claude login in the browser.\n"
                )
            default:
                throw error
            }
        } catch {
            throw error
        }

        try Task.checkCancellation()
        return try await signIn()
    }

    /// A new Claude sign-in in the browser: saved credentials are never reused.
    static func signInAnthropicSubscription() async throws -> AnthropicSubscriptionCredentials {
        let session = try await AnthropicSubscriptionAuthService.startSignIn()
        AgentOutput.standardError.writeString(
            """
            Complete Claude login in the browser.

            If the browser does not open automatically, open this URL:
            \(session.authorizationURL.absoluteString)

            """
        )
        let didOpen = await AnthropicSubscriptionAuthService.openAuthorizationURL(
            session.authorizationURL
        )
        if !didOpen {
            AgentOutput.standardError.writeString(
                "No browser launcher was found; open the URL above manually.\n"
            )
        }

        let authorizationInput = try promptSecret(
            "Authorization code",
            allowEmpty: false
        )
        try session.submitAuthorizationInput(authorizationInput)

        let credentials = try await session.waitForCredentials(persist: false)
        AgentOutput.standardError.writeString("Claude Subscription connected.\n")
        return credentials
    }

    // MARK: - Accounts

    /// Prompts for the name of a subscription account until it is not empty and
    /// differs, ignoring case, from `existingNames`.
    static func promptSubscriptionAccountName(
        defaultValue: String? = nil,
        existingNames: [String],
        prompt: (String?) throws -> String = {
            try promptString("Subscription name", defaultValue: $0, allowEmpty: false)
        }
    ) throws -> String {
        while true {
            let name = try prompt(defaultValue).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                AgentOutput.standardError.writeString("Subscription name is required.\n")
            } else if existingNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                AgentOutput.standardError.writeString("A subscription named \"\(name)\" already exists. Choose another name.\n")
            } else {
                return name
            }
        }
    }

    /// Offers, as many times as the operator wants, another account of a
    /// subscription provider: a unique name and always a new sign-in through
    /// `signIn`. It never loads the model catalog and never touches the models
    /// or the project's active account; nothing is saved here, the returned
    /// accounts reach `settings.json` only with the final setup transaction.
    static func addSubscriptionAccounts<Credentials: Codable & Equatable & Sendable>(
        to accounts: AgentSubscriptionAccounts<Credentials>,
        providerTitle: String,
        signIn: () async throws -> Credentials,
        confirm: (String) throws -> Bool = { try promptYesNo($0, defaultValue: false) },
        promptName: ([String]) throws -> String = { try promptSubscriptionAccountName(existingNames: $0) }
    ) async throws -> AgentSubscriptionAccounts<Credentials> {
        var accounts = accounts
        while try confirm("Add another \(providerTitle) subscription?") {
            let name = try promptName(
                [accounts.primaryName ?? AgentSubscriptionAccountsManifest.defaultPrimaryName]
                    + accounts.additional.map(\.name)
            )
            try Task.checkCancellation()
            let credentials = try await signIn()
            accounts = AgentSubscriptionAccounts(
                primaryName: accounts.primaryName,
                additional: accounts.additional
                    + [AgentSubscriptionAccount(id: UUID(), name: name, credentials: credentials)]
            )
        }
        return accounts
    }

    /// Whether `accountID` names an additional account, whose credentials must
    /// not take the place of the primary ones.
    static func isAdditionalSubscriptionAccount(_ accountID: UUID?) -> Bool {
        accountID.map { $0 != AgentSubscriptionAccountsManifest.primaryAccountID } ?? false
    }
}
