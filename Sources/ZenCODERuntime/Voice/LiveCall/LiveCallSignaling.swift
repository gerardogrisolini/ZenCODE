//
//  LiveCallSignaling.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  Creates a GPT-Live call with the ChatGPT subscription of the project, the
//  way the terminal of Codex does. This is not a public API: the media of the
//  call is WebRTC, and its control channel is ``LiveCallSideband``.
//

import Foundation
import ToolCore

// MARK: - Contract

/// Creates GPT-Live calls. Tests of its users inject a fake.
package protocol LiveCallCreating: Sendable {
    /// Creates a call for the WebRTC offer `sdpOffer` and returns its answer.
    ///
    /// Throws a ``LiveCallError``, or `CancellationError` when the calling task
    /// is cancelled.
    func createCall(sdpOffer: String, session: LiveCallSessionConfiguration) async throws -> LiveCall
}

/// What the session of a new call starts with.
package struct LiveCallSessionConfiguration: Sendable, Equatable {
    package enum Role: String, Sendable {
        case user
        case assistant
        case developer
    }

    /// A message of the conversation that came before the call.
    package struct InitialItem: Sendable, Equatable {
        package let role: Role
        package let text: String

        package init(role: Role, text: String) {
            self.role = role
            self.text = text
        }
    }

    package let instructions: String
    package let initialItems: [InitialItem]

    package init(instructions: String, initialItems: [InitialItem] = []) {
        self.instructions = instructions
        self.initialItems = initialItems
    }
}

/// A created call. Describing it prints neither the session description nor the
/// headers, which hold the access token.
package struct LiveCall: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package let id: String
    /// The WebRTC answer to the offer.
    package let sdpAnswer: String
    /// The headers the call was created with, for its control channel.
    let headers: [RemoteHTTPHeader]
    /// Cleans what the server says about the call.
    let serverText: LiveCallServerText

    package init(id: String, sdpAnswer: String) {
        self.init(id: id, sdpAnswer: sdpAnswer, headers: [], sdpOffer: "")
    }

    init(id: String, sdpAnswer: String, headers: [RemoteHTTPHeader], sdpOffer: String) {
        self.id = id
        self.sdpAnswer = sdpAnswer
        self.headers = headers
        serverText = LiveCallServerText(headers: headers, descriptions: [sdpOffer, sdpAnswer])
    }

    package var description: String { "LiveCall" }
    package var debugDescription: String { description }
    package var customMirror: Mirror { Mirror(self, children: [:]) }
}

// MARK: - Signaling

/// Creates calls over HTTP with the ChatGPT account of a project.
///
/// Redirects are not followed. The request is sent a second time only after an
/// HTTP 401, once the credentials were renewed.
package struct LiveCallSignaling: LiveCallCreating {
    /// The environment variable that chooses the model. Without it the server
    /// does.
    package static let modelEnvironmentKey = "ZENCODE_GPT_LIVE_MODEL"

    static let callsURL = URL(
        string: "https://chatgpt.com/backend-api/codex/realtime/calls?intent=quicksilver&architecture=avas"
    )!
    /// The longest answer accepted, in bytes.
    static let maximumAnswerBytes = 64 * 1_024

    private let workspaceRootURL: URL
    private let callsURL: URL
    private let model: String?
    private let timeout: Duration
    private let renewCredentials: @Sendable (CodexAgentCredentials, UUID?) async throws -> CodexAgentCredentials
    private let transport = RemoteTransportCore()

    /// Creates calls with the ChatGPT account of the project `workspaceRootURL`.
    package init(workspaceRootURL: URL) {
        self.init(workspaceRootURL: workspaceRootURL, callsURL: Self.callsURL)
    }

    /// - Parameters:
    ///   - environment: Where the model is read from.
    ///   - timeout: How long a request may take, its answer included.
    ///   - renewCredentials: Renews the credentials the server refused, of the
    ///     given account.
    init(
        workspaceRootURL: URL,
        callsURL: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: Duration = .seconds(30),
        renewCredentials: @escaping @Sendable (CodexAgentCredentials, UUID?) async throws -> CodexAgentCredentials = {
            try await ChatGPTSubscriptionAuthService.refresh(credentials: $0, accountID: $1)
        }
    ) {
        self.workspaceRootURL = workspaceRootURL
        self.callsURL = callsURL
        model = environment[Self.modelEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank
        self.timeout = timeout
        self.renewCredentials = renewCredentials
    }

    package func createCall(sdpOffer: String, session: LiveCallSessionConfiguration) async throws -> LiveCall {
        // Chosen once, so that the renewal is of the account that was refused.
        let accountID = ProjectSubscriptionSelectionStore.activeSubscriptionID(
            providerID: AgentRemoteProvider.chatGPTSubscriptionProviderID,
            manifest: AgentSettingsManifestStore.load(),
            workspaceRootURL: workspaceRootURL
        )
        let body = try LiveCallWire.callBody(sdpOffer: sdpOffer, session: session, model: model)
        let identity = [
            RemoteHTTPHeader(name: "originator", value: "ZenCODE"),
            RemoteHTTPHeader(name: "openai-alpha", value: "quicksilver=v2"),
            RemoteHTTPHeader(name: "x-session-id", value: UUID().uuidString.lowercased()),
            RemoteHTTPHeader(name: "voice-session-id", value: UUID().uuidString.lowercased())
        ]

        let credentials = try await loadCredentials(accountID: accountID)
        do {
            return try await send(body, sdpOffer: sdpOffer, headers: Self.headers(of: credentials) + identity)
        } catch LiveCallError.signInExpired {
            let renewed: CodexAgentCredentials
            do {
                renewed = try await renewCredentials(credentials, accountID)
            } catch {
                try Task.checkCancellation()
                throw LiveCallError.signInExpired
            }
            return try await send(body, sdpOffer: sdpOffer, headers: Self.headers(of: renewed) + identity)
        }
    }

    // MARK: - Credentials

    private static func headers(of credentials: CodexAgentCredentials) -> [RemoteHTTPHeader] {
        [
            RemoteHTTPHeader(name: "Authorization", value: "Bearer \(credentials.accessToken)"),
            RemoteHTTPHeader(name: "chatgpt-account-id", value: credentials.accountID)
        ]
    }

    private func loadCredentials(accountID: UUID?) async throws -> CodexAgentCredentials {
        do {
            return try await ChatGPTSubscriptionAuthService.loadValidCredentials(accountID: accountID)
        } catch {
            try Task.checkCancellation()
            switch error {
            case is RemoteTransportError:
                throw LiveCallError(RealtimeFailure.transportFailure(error))
            case ChatGPTSubscriptionAuthError.tokenExchangeFailed(status: 400...403, body: _):
                // The server refused the refresh token.
                throw LiveCallError.signInExpired
            default:
                throw LiveCallError.signInUnavailable(
                    message: ZenSecretRedactor.redact(error.localizedDescription)
                )
            }
        }
    }

    // MARK: - Request

    private func send(
        _ body: Data,
        sdpOffer: String,
        headers: [RemoteHTTPHeader]
    ) async throws -> LiveCall {
        let request = RemoteHTTPStreamingRequest(
            url: callsURL,
            method: "POST",
            headers: headers + [RemoteHTTPHeader(name: "Content-Type", value: "application/json")],
            body: body,
            timeout: nil
        )
        do {
            return try await RemoteTransportCore.withTimeout(timeout) { [transport] in
                // Unlike `sendRequest`, this never follows a redirect.
                let response = try await transport.openHTTPStream(request)
                guard (200..<300).contains(response.status) else {
                    // The status matters more than a body that cannot be read.
                    let output = try? await RemoteStreamTransport.collectErrorBody(from: response.body)
                    throw LiveCallError(
                        status: response.status,
                        output: output ?? "",
                        headers: response.headers,
                        serverText: LiveCallServerText(headers: headers, descriptions: [sdpOffer])
                    )
                }
                let answer = try await Self.answer(in: response.body)
                guard let id = LiveCallWire.callID(
                    fromLocation: response.headers.firstValue(for: "location")
                ) else {
                    throw LiveCallError.invalidAnswer
                }
                return LiveCall(id: id, sdpAnswer: answer, headers: headers, sdpOffer: sdpOffer)
            }
        } catch {
            try Task.checkCancellation()
            throw error as? LiveCallError ?? LiveCallError(RealtimeFailure.transportFailure(error))
        }
    }

    private static func answer(in body: RemoteHTTPBody) async throws -> String {
        var data = Data()
        for try await chunk in body {
            guard data.count + chunk.count <= maximumAnswerBytes else {
                throw LiveCallError.invalidAnswer
            }
            data.append(chunk)
        }
        guard let answer = String(data: data, encoding: .utf8), answer.hasPrefix("v=") else {
            throw LiveCallError.invalidAnswer
        }
        return answer
    }
}
