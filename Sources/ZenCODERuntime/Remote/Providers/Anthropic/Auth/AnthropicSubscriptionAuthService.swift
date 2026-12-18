//
//  AnthropicSubscriptionAuthService.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 10/06/26.
//

import Foundation
import ToolCore
#if canImport(os)
import os
#endif

public struct AnthropicSubscriptionCredentials: Codable, Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date
    public let scope: String?
    /// Opaque OAuth login lineage for catalog isolation, unrelated to token bytes.
    public let catalogScopeID: UUID?

    public init(
        accessToken: String,
        refreshToken: String,
        expiresAt: Date,
        scope: String? = nil,
        catalogScopeID: UUID? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
        self.catalogScopeID = catalogScopeID
    }

    public var isExpiredOrNearlyExpired: Bool {
        expiresAt.timeIntervalSinceNow <= 60
    }
}

public enum AnthropicSubscriptionAuthError: LocalizedError {
    case unsupportedPlatform
    case callbackServerUnavailable
    case callbackCancelled
    case callbackRequestInvalid
    case stateMismatch
    case missingAuthorizationCode
    case missingOAuthState
    case tokenExchangeFailed(status: Int, body: String)
    case invalidTokenResponse
    case refreshTokenRejected
    case browserOpenFailed
    case randomBytesFailed(Int32)
    case missingCredentials
    case invalidCredentials
    case missingAccessToken
    case missingRefreshToken

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "Anthropic Subscription sign-in is unavailable on this platform."
        case .callbackServerUnavailable:
            return "Unable to start the local Anthropic sign-in callback server."
        case .callbackCancelled:
            return "Anthropic sign-in was cancelled."
        case .callbackRequestInvalid:
            return "Anthropic sign-in callback was invalid."
        case .stateMismatch:
            return "Anthropic sign-in state did not match."
        case .missingAuthorizationCode:
            return "Anthropic sign-in did not return an authorization code."
        case .missingOAuthState:
            return "Anthropic sign-in did not return an OAuth state."
        case let .tokenExchangeFailed(status, body):
            let detail = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                return "Anthropic sign-in token exchange failed with HTTP \(status)."
            }
            return "Anthropic sign-in token exchange failed with HTTP \(status): \(detail)"
        case .refreshTokenRejected:
            return "Anthropic Subscription refresh token was rejected. Sign in again."
        case .invalidTokenResponse:
            return "Anthropic sign-in returned an invalid token response."
        case .browserOpenFailed:
            return "Unable to open the Anthropic sign-in page."
        case let .randomBytesFailed(status):
            return "Unable to create Anthropic sign-in verifier (\(status))."
        case .missingCredentials:
            return "Anthropic Subscription is not connected. Sign in from Settings, then try again."
        case .invalidCredentials:
            return "Anthropic Subscription credentials could not be read."
        case .missingAccessToken:
            return "Anthropic Subscription credentials do not contain an access token."
        case .missingRefreshToken:
            return "Anthropic Subscription credentials do not contain a refresh token."
        }
    }
}

public final class AnthropicSubscriptionSignInSession: Sendable {
    public let authorizationURL: URL

    private let verifier: String
    private let state: String
    private let authorizationState = AnthropicSubscriptionSignInAuthorizationState()

    fileprivate init(
        authorizationURL: URL,
        verifier: String,
        state: String
    ) {
        self.authorizationURL = authorizationURL
        self.verifier = verifier
        self.state = state
    }

    package func waitForCredentials(
        persist: Bool
    ) async throws -> AnthropicSubscriptionCredentials {
        let result = try await waitForAuthorizationResult()
        let credentials = try await AnthropicSubscriptionAuthService.exchangeAuthorizationCode(
            code: result.code,
            state: result.state,
            verifier: verifier
        )
        if persist {
            try AnthropicSubscriptionAuthService.saveCredentials(credentials)
        }
        return credentials
    }

    public func submitAuthorizationInput(_ input: String) throws {
        let result = try authorizationResult(fromAuthorizationInput: input)
        complete(.success(result))
    }

    private func waitForAuthorizationResult() async throws -> AnthropicSubscriptionAuthorizationResult {
        try await authorizationState.waitForAuthorizationResult()
    }

    private func authorizationResult(
        fromAuthorizationInput input: String
    ) throws -> AnthropicSubscriptionAuthorizationResult {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw AnthropicSubscriptionAuthError.callbackRequestInvalid
        }

        if let url = URL(string: value),
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           components.queryItems?.contains(where: { $0.name == "code" }) == true {
            return try authorizationResult(from: components, requireState: false)
        }

        if let url = URL(string: value),
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let fragment = components.fragment,
           let fragmentComponents = authorizationComponents(from: fragment),
           fragmentComponents.queryItems?.contains(where: { $0.name == "code" }) == true {
            return try authorizationResult(from: fragmentComponents, requireState: true)
        }

        if value.contains("#") {
            let parts = value.split(separator: "#", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                let returnedState = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard returnedState == state else {
                    throw AnthropicSubscriptionAuthError.stateMismatch
                }
                let code = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !code.isEmpty else {
                    throw AnthropicSubscriptionAuthError.missingAuthorizationCode
                }
                return AnthropicSubscriptionAuthorizationResult(
                    code: code,
                    state: returnedState
                )
            }
        }

        if value.contains("code=") {
            let query = value.hasPrefix("?") ? String(value.dropFirst()) : value
            if let components = URLComponents(string: "https://platform.claude.com/oauth/code/callback?\(query)"),
               components.queryItems?.contains(where: { $0.name == "code" }) == true {
                return try authorizationResult(from: components, requireState: false)
            }
        }

        throw AnthropicSubscriptionAuthError.missingOAuthState
    }

    private func authorizationComponents(from value: String) -> URLComponents? {
        let parameters = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingPrefix("?")
            .trimmingPrefix("#")
        guard !parameters.isEmpty else {
            return nil
        }
        return URLComponents(
            string: "https://platform.claude.com/oauth/code/callback?\(parameters)"
        )
    }

    private func authorizationResult(
        from components: URLComponents,
        requireState: Bool
    ) throws -> AnthropicSubscriptionAuthorizationResult {
        let queryItems = components.queryItems ?? []
        let returnedState = queryItems.first(where: { $0.name == "state" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let returnedState {
            guard returnedState == state else {
                throw AnthropicSubscriptionAuthError.stateMismatch
            }
        } else if requireState {
            throw AnthropicSubscriptionAuthError.missingOAuthState
        }
        guard let code = queryItems.first(where: { $0.name == "code" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty else {
            throw AnthropicSubscriptionAuthError.missingAuthorizationCode
        }
        return AnthropicSubscriptionAuthorizationResult(
            code: code,
            state: returnedState ?? state
        )
    }

    private func complete(_ result: Result<AnthropicSubscriptionAuthorizationResult, Error>) {
        Task(name: "Anthropic authorization background task") {
            let continuation = await authorizationState.complete(result)
            continuation?.resume(with: result)
        }
    }
}

private actor AnthropicSubscriptionSignInAuthorizationState {
    private var waitContinuation: CheckedContinuation<AnthropicSubscriptionAuthorizationResult, Error>?
    private var pendingResult: Result<AnthropicSubscriptionAuthorizationResult, Error>?
    private var isCancelled = false

    func waitForAuthorizationResult() async throws -> AnthropicSubscriptionAuthorizationResult {
        try await withCheckedThrowingContinuation { continuation in
            if let pendingResult {
                self.pendingResult = nil
                continuation.resume(with: pendingResult)
                return
            }
            if isCancelled {
                continuation.resume(throwing: AnthropicSubscriptionAuthError.callbackCancelled)
                return
            }
            if waitContinuation != nil {
                // A concurrent wait is already registered. Never overwrite the
                // existing continuation: resume this waiter immediately so the
                // first waiter is still delivered exactly once.
                continuation.resume(throwing: CancellationError())
                return
            }
            waitContinuation = continuation
        }
    }

    func complete(
        _ result: Result<AnthropicSubscriptionAuthorizationResult, Error>
    ) -> CheckedContinuation<AnthropicSubscriptionAuthorizationResult, Error>? {
        guard !isCancelled else {
            return nil
        }
        isCancelled = true
        let continuation = waitContinuation
        waitContinuation = nil
        if continuation == nil {
            pendingResult = result
        }
        return continuation
    }
}

public enum AnthropicSubscriptionAuthService {
    private static let refreshCoordinator = AnthropicSubscriptionRefreshCoordinator()
    private static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    private static let authorizeURL = URL(string: "https://claude.ai/oauth/authorize")!
    private static let tokenURLs = [
        URL(string: "https://platform.claude.com/v1/oauth/token")!,
        URL(string: "https://console.anthropic.com/v1/oauth/token")!
    ]

    private static let redirectURI = "https://platform.claude.com/oauth/code/callback"
    private static let scope = "org:create_api_key user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"

    public static func openAuthorizationURL(_ url: URL) async -> Bool {
        await SubscriptionBrowserLauncher.open(url)
    }

    public static func startSignIn() async throws -> AnthropicSubscriptionSignInSession {
        let flow = try authorizationFlow()
        return AnthropicSubscriptionSignInSession(
            authorizationURL: flow.url,
            verifier: flow.verifier,
            state: flow.state
        )
    }

    public static func refresh(
        credentials: AnthropicSubscriptionCredentials,
        accountID: UUID? = nil
    ) async throws -> AnthropicSubscriptionCredentials {
        try await refresh(credentials: credentials, accountID: accountID, persist: true)
    }

    /// Refreshes `credentials`, saving the result to the account `accountID`
    /// only (`nil`: the primary account) when `persist` is true.
    static func refresh(
        credentials: AnthropicSubscriptionCredentials,
        accountID: UUID? = nil,
        persist: Bool,
        tokenRefresher: @escaping @Sendable (String) async throws -> AnthropicSubscriptionCredentials = {
            try await refreshAccessToken(refreshToken: $0)
        }
    ) async throws -> AnthropicSubscriptionCredentials {
        let refreshedCredentials = try await refreshCoordinator.refresh(
            credentials: credentials
        ) { credentials in
            func refreshed(
                from base: AnthropicSubscriptionCredentials
            ) async throws -> AnthropicSubscriptionCredentials {
                let refreshedCredentials = try await tokenRefresher(base.refreshToken)
                return AnthropicSubscriptionCredentials(
                    accessToken: refreshedCredentials.accessToken,
                    refreshToken: refreshedCredentials.refreshToken,
                    expiresAt: refreshedCredentials.expiresAt,
                    scope: refreshedCredentials.scope,
                    catalogScopeID: base.catalogScopeID
                )
            }
            guard persist else {
                return try await refreshed(from: credentials)
            }
            // Other processes share the stored credentials and the server may
            // rotate the refresh token: under the cross-process lock, use what
            // another process already renewed (a different, still valid access
            // token, whether or not the refresh token rotated) instead of
            // spending a consumed refresh token. Environment credentials are
            // never re-read.
            return try await SubscriptionRefreshLock.withLock { () async throws -> AnthropicSubscriptionCredentials in
                var stored: AnthropicSubscriptionCredentials?
                if environmentAccessToken() == nil {
                    stored = try? loadCredentials(accountID: accountID)
                }
                if let stored,
                   stored.accessToken != credentials.accessToken,
                   !stored.isExpiredOrNearlyExpired {
                    return stored
                }
                let renewedCredentials = try await refreshed(from: stored ?? credentials)
                try saveCredentials(renewedCredentials, accountID: accountID)
                return renewedCredentials
            }
        }
        return refreshedCredentials
    }

    /// The access token the environment supplies; when set, it replaces every
    /// configured Claude account.
    package static func environmentAccessToken(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        environment["ANTHROPIC_OAUTH_TOKEN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
            ?? environment["ANTHROPIC_ACCESS_TOKEN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    /// The credentials of the Claude account `accountID` (`nil`: the primary
    /// account), unless the environment supplies credentials, which replace
    /// every account. An account that no longer exists is missing: another
    /// account's credentials are never used in its place.
    public static func loadCredentials(accountID: UUID? = nil) throws -> AnthropicSubscriptionCredentials {
        if let environmentToken = environmentAccessToken() {
            let refreshToken = ProcessInfo.processInfo.environment["ANTHROPIC_OAUTH_REFRESH_TOKEN"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
                ?? ProcessInfo.processInfo.environment["ANTHROPIC_REFRESH_TOKEN"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
                ?? environmentToken
            return AnthropicSubscriptionCredentials(
                accessToken: environmentToken,
                refreshToken: refreshToken,
                expiresAt: Date().addingTimeInterval(3600),
                scope: ProcessInfo.processInfo.environment["ANTHROPIC_OAUTH_SCOPE"]?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty
            )
        }

        let id = accountID ?? AgentSubscriptionAccountsManifest.primaryAccountID
        guard let credentials = AgentSettingsManifestStore.load()?.anthropicSubscriptionAccounts
            .first(where: { $0.id == id })?.credentials else {
            throw AnthropicSubscriptionAuthError.missingCredentials
        }
        guard !credentials.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !credentials.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AnthropicSubscriptionAuthError.invalidCredentials
        }
        return credentials
    }

    public static func loadValidCredentials(accountID: UUID? = nil) async throws -> AnthropicSubscriptionCredentials {
        try await loadValidCredentials(accountID: accountID, persistRefresh: true)
    }

    package static func loadValidCredentials(
        accountID: UUID? = nil,
        persistRefresh: Bool
    ) async throws -> AnthropicSubscriptionCredentials {
        let credentials = try loadCredentials(accountID: accountID)
        guard credentials.isExpiredOrNearlyExpired else {
            return credentials
        }
        return try await refresh(
            credentials: credentials,
            accountID: accountID,
            persist: persistRefresh
        )
    }

    /// Saves the credentials of the account `accountID` (`nil`: the primary
    /// account) and of no other account.
    public static func saveCredentials(
        _ credentials: AnthropicSubscriptionCredentials,
        accountID: UUID? = nil
    ) throws {
        try AgentSettingsManifestStore.saveAnthropicSubscriptionCredentials(credentials, accountID: accountID)
    }

    private static func authorizationFlow() throws -> (
        verifier: String,
        state: String,
        url: URL
    ) {
        let verifier = try Data.randomBase64URLString(
            byteCount: 32,
            randomBytesFailure: AnthropicSubscriptionAuthError.randomBytesFailed
        )
        let challenge = verifier.sha256Base64URL()
        // Anthropic's Claude Code OAuth flow uses the verifier as the state value.
        let state = verifier

        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "code", value: "true"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]

        guard let url = components.url else {
            throw AnthropicSubscriptionAuthError.callbackRequestInvalid
        }
        return (verifier, state, url)
    }

    public static func exchangeAuthorizationCode(
        code: String,
        state: String,
        verifier: String
    ) async throws -> AnthropicSubscriptionCredentials {
        try await tokenRequest(parameters: [
            "grant_type": "authorization_code",
            "client_id": clientID,
            "code": code,
            "state": state,
            "redirect_uri": redirectURI,
            "code_verifier": verifier
        ])
    }

    private static func refreshAccessToken(
        refreshToken: String
    ) async throws -> AnthropicSubscriptionCredentials {
        try await tokenRequest(parameters: [
            "grant_type": "refresh_token",
            "client_id": clientID,
            "refresh_token": refreshToken
        ], fallbackRefreshToken: refreshToken)
    }

    static func tokenRequest(
        parameters: [String: String],
        fallbackRefreshToken: String? = nil,
        sendRequest: @Sendable (RemoteHTTPStreamingRequest) async throws -> (status: Int, body: Data) = {
            let response = try await RemoteTransportCore().sendRequest($0)
            return (response.status, response.body)
        }
    ) async throws -> AnthropicSubscriptionCredentials {
        var lastFailure: AnthropicSubscriptionAuthError?
        let body = try JSONSerialization.data(withJSONObject: parameters)
        for tokenURL in tokenURLs {
            let request = RemoteHTTPStreamingRequest(
                url: tokenURL,
                method: "POST",
                headers: [
                    RemoteHTTPHeader(name: "Content-Type", value: "application/json"),
                    RemoteHTTPHeader(name: "Accept", value: "application/json")
                ],
                body: body
            )
            try Task.checkCancellation()
            let response = try await sendRequest(request)
            try Task.checkCancellation()

            guard (200..<300).contains(response.status) else {
                // A rejected refresh grant requires a new login, not a retry on
                // the legacy token endpoint. Never classify code-exchange,
                // server, or malformed responses as recoverable credentials.
                if parameters["grant_type"] == "refresh_token",
                   response.status == 400,
                   let failure = try? JSONDecoder().decode(OAuthTokenFailure.self, from: response.body),
                   failure.error == "invalid_grant" {
                    throw AnthropicSubscriptionAuthError.refreshTokenRejected
                }
                lastFailure = AnthropicSubscriptionAuthError.tokenExchangeFailed(
                    status: response.status,
                    body: String(decoding: response.body, as: UTF8.self)
                )
                continue
            }

            let tokenResponse = try JSONDecoder().decode(TokenResponse.self, from: response.body)
            let accessToken = tokenResponse.accessToken
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let refreshToken = tokenResponse.refreshToken?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
                ?? fallbackRefreshToken?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty

            guard !accessToken.isEmpty else {
                throw AnthropicSubscriptionAuthError.missingAccessToken
            }
            guard let refreshToken else {
                throw AnthropicSubscriptionAuthError.missingRefreshToken
            }
            guard tokenResponse.expiresIn > 0 else {
                throw AnthropicSubscriptionAuthError.invalidTokenResponse
            }

            let expirationInterval = max(tokenResponse.expiresIn, 60)

            return AnthropicSubscriptionCredentials(
                accessToken: accessToken,
                refreshToken: refreshToken,
                expiresAt: Date().addingTimeInterval(TimeInterval(expirationInterval)),
                scope: tokenResponse.scope?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty,
                catalogScopeID: parameters["grant_type"] == "authorization_code" ? UUID() : nil
            )
        }
        throw lastFailure ?? AnthropicSubscriptionAuthError.invalidTokenResponse
    }


}

private actor AnthropicSubscriptionRefreshCoordinator {
    private var inFlightRefreshes: [String: Task<AnthropicSubscriptionCredentials, Error>] = [:]

    func refresh(
        credentials: AnthropicSubscriptionCredentials,
        operation: @escaping @Sendable (AnthropicSubscriptionCredentials) async throws -> AnthropicSubscriptionCredentials
    ) async throws -> AnthropicSubscriptionCredentials {
        let refreshKey = credentials.refreshToken
        if let inFlightRefresh = inFlightRefreshes[refreshKey] {
            return try await inFlightRefresh.value
        }

        let task = Task(name: "Anthropic authorization background task") {
            try await operation(credentials)
        }
        inFlightRefreshes[refreshKey] = task
        defer {
            inFlightRefreshes[refreshKey] = nil
        }
        return try await task.value
    }
}

private struct OAuthTokenFailure: Decodable {
    let error: String
}

private struct TokenResponse: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int
    let scope: String?

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case scope
    }
}

private struct AnthropicSubscriptionAuthorizationResult: Sendable {
    let code: String
    let state: String
}
