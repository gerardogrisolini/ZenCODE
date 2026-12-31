//
//  AgentSettingsSecretsError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

import Foundation

/// Why the API keys and sign-ins of the settings cannot be used, although
/// ZenCODE is configured. It is never the error of a missing or invalid
/// `settings.json`: nothing is lost by it, and nothing was changed.
///
/// The texts name paths, versions, and status codes, never a secret.
public enum AgentSettingsSecretsError: LocalizedError, Equatable, Sendable {
    /// The secrets are in the store of the system, which does not give them to
    /// this program or not now. Setting up again is not the remedy.
    case unavailable(String)
    /// The store no longer has the secrets, or nobody can read them any more:
    /// `zen --setup` offers to start over without them.
    case unreadable(settingsURL: URL, String)
    /// The secrets are in the store, and the keys of this computer do not
    /// decrypt them any more. Putting the key back makes them readable again;
    /// `zen --setup` says how, and offers to start over without them.
    case undecryptable(settingsURL: URL, String)
    /// The store did not take the secrets. They never go to a file instead.
    case notSaved(String)

    public var errorDescription: String? {
        switch self {
        case let .unavailable(reason):
            return "The API keys and sign-ins cannot be read now, and nothing was changed. \(reason)"
        case let .unreadable(settingsURL, reason):
            return "The API keys and sign-ins of \(settingsURL.path) cannot be read any more. \(reason) "
                + "Run `zen --setup` to start over without them; the other settings are kept."
        case let .undecryptable(settingsURL, reason):
            return "The API keys and sign-ins of \(settingsURL.path) cannot be used, and nothing was changed. "
                + "\(reason) Undo the change of Secure Boot or put the key of the system back, "
                + "or run `zen --setup` to import a backup or to start over without them."
        case let .notSaved(reason):
            return "The API keys and sign-ins could not be saved, and nothing was changed. \(reason)"
        }
    }

    init(reading error: SecretVaultError, settingsURL: URL) {
        switch error {
        case .lost:
            self = .unreadable(settingsURL: settingsURL, error.localizedDescription)
        case .undecryptable:
            self = .undecryptable(settingsURL: settingsURL, error.localizedDescription)
        // What is not known to be lost may come back: starting over would
        // replace secrets that are still there.
        case .failed, .unsupported, .temporarilyUnavailable, .accessDenied:
            self = .unavailable(Self.reason(error))
        }
    }

    init(saving error: SecretVaultError) {
        self = .notSaved(Self.reason(error))
    }

    /// The error of the store, and what the user can do about it.
    private static func reason(_ error: SecretVaultError) -> String {
        let remedy: String
        switch error {
        #if os(macOS)
        case .accessDenied:
            remedy = " Open `zen` once in a terminal of the Mac, or the app again, and choose Always Allow."
        case .temporarilyUnavailable:
            remedy = " Open `zen` in a session of the Mac, or unlock the keychain with "
                + "`security unlock-keychain`, also over SSH, then try again."
        #else
        case .accessDenied:
            remedy = " Allow this user to run `systemd-creds --user`, then try again."
        case .temporarilyUnavailable:
            remedy = " Try again when systemd has finished starting, or start its unit `systemd-creds.socket`."
        #endif
        case .unsupported, .lost, .undecryptable, .failed:
            remedy = ""
        }
        return error.localizedDescription + remedy
    }
}
