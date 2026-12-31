//
//  SubscriptionCredentialRenewal.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

import Foundation
import Synchronization
import ToolCore

/// What the renewal of a sign-in needs to know of its credentials.
protocol RenewableSubscriptionCredentials: Equatable, Sendable {
    var accessToken: String { get }
    var refreshToken: String { get }
    var isExpiredOrNearlyExpired: Bool { get }
    /// Whether they can sign in at all.
    var isComplete: Bool { get }
}

extension CodexAgentCredentials: RenewableSubscriptionCredentials {
    var isComplete: Bool {
        [accessToken, refreshToken, accountID].allSatisfy { $0.nilIfBlank != nil }
    }
}

extension AnthropicSubscriptionCredentials: RenewableSubscriptionCredentials {
    var isComplete: Bool {
        [accessToken, refreshToken].allSatisfy { $0.nilIfBlank != nil }
    }
}

/// Renews the credentials of the accounts of one provider without losing a
/// sign-in: a server may accept a refresh token once only, so the credentials it
/// returns must not get lost, and the token they come from must not be used
/// again.
///
/// Nothing is requested unless the settings can be read and written just before.
/// If they cannot take the new credentials even so, those stay here, and are
/// saved before anything else is requested for the account.
final class SubscriptionCredentialRenewal<Credentials: RenewableSubscriptionCredentials>: Sendable {
    private struct Account: Hashable {
        let settingsPath: String
        let id: UUID
    }

    private struct Unsaved {
        let spentRefreshToken: String
        let credentials: Credentials
    }

    private let providerTitle: String
    private let unsaved = Mutex<[Account: Unsaved]>([:])

    init(providerTitle: String) {
        self.providerTitle = providerTitle
    }

    /// The credentials to use in place of `credentials`: the ones that another
    /// process or an earlier renewal already obtained, or new ones. The caller
    /// holds ``SubscriptionRefreshLock``.
    ///
    /// - Parameters:
    ///   - stored: Reads the saved credentials again, and throws unless new ones
    ///     could be saved now; `nil` when there are none.
    ///   - save: Saves the credentials of the account.
    ///   - request: Asks the server to renew the ones it gets.
    func renew(
        _ credentials: Credentials,
        accountID: UUID?,
        stored: () throws -> Credentials?,
        save: (Credentials) throws -> Void,
        request: (Credentials) async throws -> Credentials
    ) async throws -> Credentials {
        let account = Account(
            settingsPath: AgentSettingsManifestStore.settingsURL().path,
            id: accountID ?? AgentSubscriptionAccountsManifest.primaryAccountID
        )
        func isRenewed(_ candidate: Credentials) -> Bool {
            candidate.accessToken != credentials.accessToken && !candidate.isExpiredOrNearlyExpired
        }

        let kept = unsaved.withLock { $0[account] }
        var current: Credentials
        do {
            current = try stored() ?? credentials
            if let kept {
                // Any other token was saved after this one: a new sign-in.
                if current.refreshToken == kept.spentRefreshToken {
                    try save(kept.credentials)
                    current = kept.credentials
                }
                unsaved.withLock { $0[account] = nil }
            }
        } catch {
            if let kept, isRenewed(kept.credentials) { return kept.credentials }
            throw error
        }
        guard !isRenewed(current) else { return current }

        let renewed = try await request(current)
        do {
            try save(renewed)
        } catch {
            unsaved.withLock {
                $0[account] = Unsaved(spentRefreshToken: current.refreshToken, credentials: renewed)
            }
            MemorySemanticFallbackDiagnostics.emitVisibleError(
                message: "The renewed sign-in of \(providerTitle) is not saved yet, and is lost if ZenCODE "
                    + "closes before it is. \(error.localizedDescription)",
                category: .diagnostics
            )
        }
        return renewed
    }
}
