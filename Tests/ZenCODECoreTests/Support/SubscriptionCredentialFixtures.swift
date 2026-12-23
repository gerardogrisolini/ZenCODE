//
//  SubscriptionCredentialFixtures.swift
//  ZenCODECoreTests
//

import Foundation
import ZenCODERuntime

/// The credentials of the test accounts, for the suites about subscription accounts.
protocol SubscriptionCredentialFixtures {}

extension SubscriptionCredentialFixtures {
    static func chatGPT(_ name: String) -> CodexAgentCredentials {
        CodexAgentCredentials(
            accessToken: "access-\(name)",
            refreshToken: "refresh-\(name)",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
            accountID: "account-\(name)"
        )
    }

    static func claude(_ name: String) -> AnthropicSubscriptionCredentials {
        AnthropicSubscriptionCredentials(
            accessToken: "access-\(name)",
            refreshToken: "refresh-\(name)",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }
}
