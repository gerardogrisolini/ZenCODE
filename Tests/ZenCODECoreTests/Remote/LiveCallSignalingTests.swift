//
//  LiveCallSignalingTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 02/01/27.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// The creation of a GPT-Live call, against a local server and with invented
/// credentials in a support directory of its own. Environment credentials
/// replace every account by design, so the suite does not run with them.
@Suite(.enabled(if: !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "chatgpt")))
struct LiveCallSignalingTests: SubscriptionCredentialFixtures {
    private static let offer = "v=0\r\na=ice-ufrag:Zx9Q\r\na=ice-pwd:offer-password-0123456789\r\n"
    private static let answer = "v=0\r\na=ice-pwd:answer-password-0123456789\r\n"
    private static let session = LiveCallSessionConfiguration(instructions: "Be brief.")

    @Test("A call is requested with the account of the project, new session IDs, and the whole session")
    func createsACall() async throws {
        let uuid = "0F8FAD5B-D9CB-469F-A165-70867728950E"
        try await withProject { project in
            let server = try await LocalHTTPServer { request, channel in
                let id = request.index == 0 ? "rtc_abc-123" : uuid
                LocalHTTPServer.write(
                    Self.response(201, headers: ["Location: /v1/realtime/calls/\(id)?a=rtc_other"], body: Self.answer),
                    to: channel
                )
            }
            let signaling = Self.signaling(project, server, environment: ["ZENCODE_GPT_LIVE_MODEL": "gpt-live-test"])
            let first = try await signaling.createCall(sdpOffer: Self.offer, session: LiveCallSessionConfiguration(
                instructions: "Be brief.",
                initialItems: [.init(role: .user, text: "Hi"), .init(role: .assistant, text: "Hello")]
            ))
            let second = try await Self.signaling(project, server)
                .createCall(sdpOffer: Self.offer, session: Self.session)

            #expect(first.id == "rtc_abc-123")
            #expect(second.id == uuid)
            #expect(first.sdpAnswer == Self.answer)

            let requests = server.requests
            #expect(requests.map(\.path) == Array(
                repeating: "/codex/realtime/calls?intent=quicksilver&architecture=avas", count: 2
            ))
            let headers = try #require(requests.first?.headers)
            #expect(headers["authorization"] == "Bearer access-work-account")
            #expect(headers["chatgpt-account-id"] == "account-work-account")
            #expect(headers["originator"] == "ZenCODE")
            #expect(headers["openai-alpha"] == "quicksilver=v2")
            #expect(headers["content-type"] == "application/json")
            let sessionIDs = requests.flatMap { [$0.headers["x-session-id"], $0.headers["voice-session-id"]] }
                .compactMap { $0.flatMap(UUID.init) }
            #expect(Set(sessionIDs).count == 4)

            let bodies = try requests.map { try JSONDecoder().decode(JSONValue.self, from: $0.body) }
            let delegation = JSONValue.object(["type": .string("client"), "ack_filler": .bool(false)])
            #expect(bodies.first == .object([
                "sdp": .string(Self.offer),
                "session": .object([
                    "instructions": .string("Be brief."),
                    "delegation": delegation,
                    "model": .string("gpt-live-test"),
                    "initial_items": .array([
                        Self.item(role: "user", type: "input_text", text: "Hi"),
                        Self.item(role: "assistant", type: "output_text", text: "Hello")
                    ])
                ])
            ]))
            #expect(bodies.last == .object([
                "sdp": .string(Self.offer),
                "session": .object(["instructions": .string("Be brief."), "delegation": delegation])
            ]))

            var dumped = ""
            dump(first, to: &dumped)
            for text in ["\(first)", String(reflecting: first), dumped] {
                #expect(!text.contains("access-work-account") && !text.contains("answer-password"))
            }
            await server.stop()
        }
    }

    @Test("An HTTP 401 renews the credentials of the same account, once")
    func renewsTheCredentialsOnce() async throws {
        try await withProject { project in
            let server = try await LocalHTTPServer { request, channel in
                // Only the fourth request, the second one of the second call, gets a call.
                let isAccepted = request.index == 3
                LocalHTTPServer.write(
                    isAccepted
                        ? Self.response(200, headers: ["Location: /calls/rtc_renewed"], body: Self.answer)
                        : Self.response(401, body: "{}"),
                    to: channel
                )
            }
            let signaling = Self.signaling(project, server)
            await #expect(throws: LiveCallError.signInExpired) {
                try await signaling.createCall(sdpOffer: Self.offer, session: Self.session)
            }
            #expect(server.requests.count == 2)

            let call = try await signaling.createCall(sdpOffer: Self.offer, session: Self.session)
            #expect(call.id == "rtc_renewed")
            #expect(server.requests.map { $0.headers["authorization"] } == [
                "Bearer access-work-account", "Bearer access-work-account+",
                "Bearer access-work-account+", "Bearer access-work-account++"
            ])
            let saved = try AgentSettingsManifestStore.loadRequired().chatGPTSubscriptionAccounts
            #expect(saved.map(\.credentials.accessToken) == ["access-personal-account", "access-work-account++"])
            await server.stop()
        }
    }

    @Test("Each refusal is told apart, is not tried again, and quotes no secret")
    func tellsTheRefusalsApart() async throws {
        let refusals: [(response: String, error: LiveCallError?, refusesOffer: Bool)] = [
            (Self.response(403, body: #"{"detail":"Not in your plan"}"#), .accessDenied(message: "Not in your plan"), false),
            (Self.response(400, body: #"{"error":{"message":"No video"}}"#), .http(status: 400, message: "No video"), true),
            (Self.response(415, body: ""), .http(status: 415, message: nil), true),
            (Self.response(422, body: #"{"message":"Bad line a=ice-pwd:offer-password-0123456789"}"#),
             .http(status: 422, message: nil), true),
            (Self.response(500, body: #"{"message":"Failed for access-work-account"}"#),
             .http(status: 500, message: "Failed for [redacted by ZenCODE]"), false),
            (Self.response(307, headers: ["Location: /elsewhere/rtc_redirected"], body: ""),
             .http(status: 307, message: nil), false),
            (Self.response(429, body: #"{"error":{"message":"Slow down","resets_in_seconds":60}}"#), nil, false)
        ]
        try await withProject { project in
            let server = try await LocalHTTPServer { request, channel in
                LocalHTTPServer.write(refusals[request.index].response, to: channel)
            }
            let signaling = Self.signaling(project, server)
            for refusal in refusals {
                let error = try #require(await #expect(throws: LiveCallError.self) {
                    try await signaling.createCall(sdpOffer: Self.offer, session: Self.session)
                })
                #expect(error.refusesOffer == refusal.refusesOffer)
                if let expected = refusal.error {
                    #expect(error == expected)
                } else if case let .limitReached(message) = error {
                    // The time the limit ends, then the message without its JSON.
                    #expect(message.hasSuffix(" Slow down") && !message.contains("{"))
                } else {
                    Issue.record("Not a limit: \(error)")
                }
            }
            #expect(server.requests.count == refusals.count)
            await server.stop()
        }
    }

    @Test("An answer that is too long, or without a call ID, is refused")
    func refusesAnUnusableAnswer() async throws {
        let location = ["Location: /calls/rtc_abc"]
        let longest = "v=0" + String(repeating: "a", count: 64 * 1_024 - 3)
        let responses = [
            Self.response(200, headers: location, body: longest),
            Self.response(200, headers: location, body: longest + "a"),
            Self.response(200, headers: ["Location: /calls/other"], body: Self.answer)
        ]
        try await withProject { project in
            let server = try await LocalHTTPServer { request, channel in
                LocalHTTPServer.write(responses[request.index], to: channel)
            }
            let signaling = Self.signaling(project, server)
            let call = try await signaling.createCall(sdpOffer: Self.offer, session: Self.session)
            #expect(call.sdpAnswer == longest)
            for _ in responses.dropFirst() {
                await #expect(throws: LiveCallError.invalidAnswer) {
                    try await signaling.createCall(sdpOffer: Self.offer, session: Self.session)
                }
            }
            await server.stop()
        }
    }

    // MARK: - Support

    /// Runs `body` with a project that uses the second of two accounts.
    private func withProject(_ body: (URL) async throws -> Void) async throws {
        try await withIsolatedSupportDirectory {
            let workID = UUID()
            try AgentSettingsManifestStore.save(AgentSettingsManifest(
                models: [],
                chatGPTSubscriptionCredentials: Self.chatGPT("personal-account"),
                subscriptionAccounts: AgentSubscriptionAccountsManifest(chatGPT: AgentSubscriptionAccounts(
                    additional: [AgentSubscriptionAccount(
                        id: workID, name: "Work", credentials: Self.chatGPT("work-account")
                    )]
                ))
            ))
            let project = FileManager.default.temporaryDirectory
                .appendingPathComponent("live-call-\(UUID().uuidString)", isDirectory: true)
            try ProjectSubscriptionSelectionStore.save(
                subscriptionID: workID, providerID: "chatgpt", workspaceRootURL: project
            )
            try await body(project)
        }
    }

    /// Each renewal adds a `+` to the token, through the real renewal and with
    /// no request.
    private static func signaling(
        _ project: URL,
        _ server: LocalHTTPServer,
        environment: [String: String] = [:]
    ) -> LiveCallSignaling {
        LiveCallSignaling(
            workspaceRootURL: project,
            callsURL: URL(string: server.baseURL + "/codex/realtime/calls?intent=quicksilver&architecture=avas")!,
            environment: environment,
            renewCredentials: { credentials, accountID in
                try await ChatGPTSubscriptionAuthService.refresh(
                    credentials: credentials, accountID: accountID, persist: true
                ) { refreshToken in
                    CodexAgentCredentials(
                        accessToken: credentials.accessToken + "+",
                        refreshToken: refreshToken + "+",
                        expiresAt: credentials.expiresAt,
                        accountID: credentials.accountID
                    )
                }
            }
        )
    }

    private static func response(_ status: Int, headers: [String] = [], body: String) -> String {
        (["HTTP/1.1 \(status) Test", "Content-Length: \(body.utf8.count)"] + headers)
            .joined(separator: "\r\n") + "\r\n\r\n" + body
    }

    private static func item(role: String, type: String, text: String) -> JSONValue {
        .object([
            "type": .string("message"),
            "role": .string(role),
            "content": .array([.object(["type": .string(type), "text": .string(text)])])
        ])
    }
}
