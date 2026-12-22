//
//  AnthropicSubscriptionSignInSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 10/06/26.
//

import Foundation
import ToolCore
#if canImport(os)
import os
#endif

public final class AnthropicSubscriptionSignInSession: Sendable {
    public let authorizationURL: URL

    private let verifier: String
    private let state: String
    private let authorizationState = AnthropicSubscriptionSignInAuthorizationState()

    init(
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
