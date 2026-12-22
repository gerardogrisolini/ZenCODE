//
//  FigmaLogin.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Figma sign-in. The feature opens a local sign-in page in the user's
//  browser, verifies the access token entered there against Figma
//  (`GET /v1/me`), and stores the login with FigmaCredentialStore. Tools
//  start it automatically when nobody is signed in or Figma rejects the
//  stored login. Credentials are never read from environment variables.
//

import FeatureKit
import Foundation
import ToolCore

enum FigmaLoginReason: Equatable, Sendable {
    case manual
    case notSignedIn
    case unusableStoredLogin(String)
    case rejected(String)

    var message: String {
        switch self {
        case .manual:
            return "Connect your Figma account to ZenCODE."
        case .notSignedIn:
            return "ZenCODE is not signed in to Figma yet. Sign in to continue."
        case let .unusableStoredLogin(detail):
            return "The stored Figma login is not usable (\(detail)). Sign in again to continue."
        case let .rejected(detail):
            return "Figma rejected the stored login (\(detail)). Sign in again to continue."
        }
    }
}

enum FigmaLogin {
    /// How long a tool call waits for the user to finish signing in. The
    /// manifest's invocation timeout is longer than this.
    static let timeout: TimeInterval = 600

    /// Runs the browser sign-in and stores the verified login.
    static func signIn(reason: FigmaLoginReason, store: FigmaCredentialStore) async throws -> FigmaStoredCredential {
        let form = FeatureSetupForm<FigmaStoredCredential>(
            form: { error, _, formToken in FigmaLoginPage.form(reason: reason, error: error, formToken: formToken) },
            success: {
                FeatureSetupPage.success(
                    title: "Signed in to Figma",
                    heading: "Signed in to Figma",
                    detail: "Connected as \($0.accountLabel)."
                )
            },
            notFound: FeatureSetupPage.notFound(flow: "Figma sign-in"),
            foreignSubmissionMessage: "The submission did not come from this sign-in page. Reload the page and try again.",
            busyMessage: "A sign-in is already being verified. Please wait.",
            failure: error(for:),
            validate: { await verify(token: $0["token"] ?? "") }
        )
        #if os(macOS)
        let server = try FeatureSetupServer(form: form)
        #else
        let server = FeatureSetupServer(form: form, transport: FigmaLoginNIOTransport())
        #endif
        let credential: FigmaStoredCredential
        do {
            credential = try await server.run(timeout: timeout) { url in
                if FeatureBrowserLauncher.open(url) {
                    log("Figma login: sign in on the page opened in your browser (\(url.absoluteString)).")
                } else {
                    log("Figma login: no browser could be opened here. Open \(url.absoluteString) in a browser on this machine to sign in.")
                }
            }
        } catch is CancellationError {
            throw FigmaToolsError.loginFailed("the sign-in was cancelled.")
        }
        try store.save(credential)
        log("Figma login: signed in as \(credential.accountLabel).")
        return credential
    }

    @Sendable
    private static func error(for failure: FeatureSetupFailure) -> any Error {
        switch failure {
        case let .unableToStart(detail): FigmaToolsError.loginFailed("unable to start the local sign-in page. \(detail)")
        case .startTimedOut: FigmaToolsError.loginFailed("the local sign-in page did not become ready in time.")
        case .missingPort: FigmaToolsError.loginFailed("the local sign-in page did not report a port.")
        case let .serverFailed(detail): FigmaToolsError.loginFailed("the local sign-in page failed. \(detail)")
        case .stopped: FigmaToolsError.loginFailed("the sign-in page was stopped.")
        case .timedOut: FigmaToolsError.loginTimedOut
        }
    }

    /// Checks a submitted token against Figma without touching local state.
    static func verify(token rawToken: String) async -> Result<FigmaStoredCredential, FeatureSetupValidationError> {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            return .failure(FeatureSetupValidationError(message: "Paste your Figma access token."))
        }
        guard FigmaCredentialStore.isWellFormedToken(token) else {
            return .failure(FeatureSetupValidationError(
                message: "That does not look like a Figma access token. Paste it exactly as Figma shows it."
            ))
        }
        do {
            let me = try await FigmaRESTClient(accessToken: token).me()
            return .success(FigmaStoredCredential(
                accessToken: token,
                accountHandle: me["handle"]?.stringValue,
                accountEmail: me["email"]?.stringValue,
                signedInAt: Date()
            ))
        } catch let error as FigmaToolsError {
            let message: String
            if case let .authenticationFailed(detail) = error {
                message = "Figma did not accept this token: \(detail) Check that it is current and has the \(FigmaLoginPage.requiredScopes.joined(separator: " and ")) scopes."
            } else {
                message = error.localizedDescription
            }
            return .failure(FeatureSetupValidationError(message: message))
        } catch {
            return .failure(FeatureSetupValidationError(message: "Could not reach Figma: \(error.localizedDescription)"))
        }
    }

    private static func log(_ message: String) {
        FeatureConsole.writeError(message)
    }
}

/// Runs Figma API work with the stored login, signing in first when needed
/// and signing in again once if Figma rejects the stored login.
enum FigmaSession {
    static func run<T>(
        environment: [String: String],
        _ operation: (FigmaRESTClient) async throws -> T
    ) async throws -> T {
        let store = FigmaCredentialStore(environment: environment)
        var credential: FigmaStoredCredential
        var signedInNow = false
        do {
            if let stored = try store.load() {
                credential = stored
            } else {
                credential = try await FigmaLogin.signIn(reason: .notSignedIn, store: store)
                signedInNow = true
            }
        } catch let FigmaToolsError.invalidCredentialStore(detail) {
            credential = try await FigmaLogin.signIn(reason: .unusableStoredLogin(detail), store: store)
            signedInNow = true
        }

        do {
            return try await operation(FigmaRESTClient(accessToken: credential.accessToken))
        } catch let FigmaToolsError.authenticationFailed(detail) where !signedInNow {
            credential = try await FigmaLogin.signIn(reason: .rejected(detail), store: store)
            return try await operation(FigmaRESTClient(accessToken: credential.accessToken))
        }
    }

    /// The stored login without any network access or sign-in prompt.
    static func storedLogin(environment: [String: String]) -> FigmaStoredCredential? {
        try? FigmaCredentialStore(environment: environment).load()
    }
}
