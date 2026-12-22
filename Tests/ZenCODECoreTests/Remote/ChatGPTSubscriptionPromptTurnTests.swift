//
//  ChatGPTSubscriptionPromptTurnTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 22/12/26.
//
//  The prompt turn of the ChatGPT Subscription client from the prompt to the
//  answer, on a scripted WebSocket: the order of requests and events, the
//  requests sent, the text returned, and the conversation the session keeps.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// Environment credentials are never renewed from the stored ones.
private var environmentProvidesNoCredentials: Bool {
    !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "chatgpt")
}

@Suite
struct ChatGPTSubscriptionPromptTurnTests {
    private static let model = "model \(AgentRemoteProvider.chatGPTSubscriptionDisplayTitle) · gpt-test"
    private static let interruption =
        "diagnostic \(ChatGPTSubscriptionGenerationClient.streamInterruptionRetryDiagnostic())"

    /// Six messages of `characters` characters each.
    private static func longHistory(characters: Int) -> [AgentRuntimeMessage] {
        (0..<6).map { index in
            AgentRuntimeMessage(
                role: index.isMultiple(of: 2) ? .user : .assistant,
                content: "\(index) " + String(repeating: "è", count: characters)
            )
        }
    }

    /// The role of each message, the type of every other item.
    private static func types(_ input: [[String: Any]]) -> [String] {
        input.map { $0["role"] as? String ?? $0["type"] as? String ?? "-" }
    }

    @Test
    func textTurn() async throws {
        try await withPromptTurn(replies: [.text("Hello", id: "resp_1")]) { turn in
            let response = try await turn.send("Hi")

            #expect(response.text == "Hello")
            #expect(response.stopReason == "end_turn")
            #expect(response.modelID == "chatgpt:gpt-test")
            // The prompt is in the session before the credentials are loaded.
            #expect(turn.journal.steps == [
                "credentials after user: Hi",
                Self.model,
                "request on 1",
                "content Hello",
                "metrics new=100 cached=0 output=7",
                "context 107/-"
            ])
            let request = try #require(turn.server.requests.first)
            let payload = try request.payload()
            #expect(payload["type"] as? String == "response.create")
            #expect(payload["model"] as? String == "gpt-test")
            #expect(payload["instructions"] as? String == "Be brief.")
            #expect(payload["tools"] == nil)
            #expect(try request.previousResponseID == nil)
            #expect(Self.types(try request.input()) == ["user"])
            #expect(request.headers["Authorization"] == "Bearer access-old")
            #expect(request.headers["thread-id"] == turn.sessionID)
            // The first transport ID is the prompt-cache routing key.
            #expect(request.headers["session-id"] == payload["prompt_cache_key"] as? String)
            #expect(try await turn.transcript() == ["user: Hi", "assistant: Hello"])
            #expect(turn.countedUsage() == (1, 100))
        }
    }

    @Test
    func toolRoundContinuesFromThePreviousResponse() async throws {
        try await withPromptTurn(
            replies: [
                .toolCall(
                    "tool_local_read",
                    arguments: #"{"path":"note.txt"}"#,
                    id: "resp_1",
                    comment: "Let me look.",
                    inputTokens: 2_000
                ),
                .text("It says ciao.", id: "resp_2", inputTokens: 2_100, repeatsText: false)
            ],
            allowedToolNames: ["local.read"]
        ) { turn in
            try Data("ciao".utf8).write(to: turn.workingDirectory.appendingPathComponent("note.txt"))
            let response = try await turn.send("Read the note")

            #expect(response.text == "Let me look.\nIt says ciao.")
            var steps = turn.journal.steps
            // Only the second round expects the cache; its warning comes after
            // the text and before the metrics.
            let warning = try #require(steps.firstIndex { $0.hasPrefix("diagnostic Cache warning: ChatGPT") })
            #expect(steps.remove(at: warning).contains("prompt=2100 cached=0"))
            #expect(warning == 10)
            #expect(steps == [
                "credentials after user: Read the note",
                Self.model,
                "request on 1",
                "content Let me look.",
                "metrics new=2000 cached=0 output=7",
                "context 2007/-",
                "started local.read",
                "finished local.read completed",
                "request on 1",
                "content It says ciao.",
                "metrics new=2100 cached=0 output=7",
                "context 2107/-"
            ])

            let requests = turn.server.requests
            try #require(requests.count == 2)
            #expect(try requests[0].previousResponseID == nil)
            #expect((try requests[0].payload()["tools"] as? [[String: Any]])?.map { $0["name"] as? String }
                == ["tool_local_read"])
            // The second request sends the tool result alone.
            #expect(try requests[1].previousResponseID == "resp_1")
            let delta = try requests[1].input()
            #expect(Self.types(delta) == ["function_call_output"])
            #expect(delta.first?["call_id"] as? String == "call_resp_1")
            #expect(text(requests[1].body).contains("ciao"))
            #expect(turn.countedUsage() == (2, 4_100))
        }
    }

    @Test
    func rejectedContinuationReplaysTheWholeConversation() async throws {
        try await withPromptTurn(
            replies: [
                .toolCall("tool_local_read", arguments: #"{"path":"note.txt"}"#, id: "resp_1"),
                .error("Previous response with id 'resp_1' not found."),
                .text("Done", id: "resp_3")
            ],
            allowedToolNames: ["local.read"]
        ) { turn in
            try Data("ciao".utf8).write(to: turn.workingDirectory.appendingPathComponent("note.txt"))
            #expect(try await turn.send("Read the note").text == "Done")

            #expect(Array(turn.journal.steps.dropFirst(7)) == [
                "request on 1",
                "diagnostic \(ChatGPTSubscriptionGenerationClient.continuationReplayFallbackDiagnostic())",
                "request on 2",
                "content Done",
                "metrics new=100 cached=0 output=7",
                "context 107/-"
            ])
            let requests = turn.server.requests
            try #require(requests.count == 3)
            #expect(try requests.map { try $0.previousResponseID } == [nil, "resp_1", nil])
            #expect(Self.types(try requests[2].input()) == ["user", "function_call", "function_call_output"])
            // A new transport ID, the same prompt-cache routing key.
            #expect(requests[2].headers["session-id"] != requests[0].headers["session-id"])
            #expect(try requests[2].payload()["prompt_cache_key"] as? String
                == requests[0].payload()["prompt_cache_key"] as? String)
            #expect(turn.countedUsage().requests == 2)
        }
    }

    @Test
    func invalidToolArgumentsAreRetriedOnce() async throws {
        try await withPromptTurn(
            replies: [
                .toolCall("tool_local_read", arguments: "{", id: "resp_1", comment: "Draft"),
                .toolCall("tool_local_read", arguments: "{", id: "resp_2", comment: "Draft two")
            ],
            allowedToolNames: ["local.read"]
        ) { turn in
            let error = await #expect(throws: RemoteGenerationClientError.self) {
                try await turn.send("Read the note")
            }
            guard case .invalidToolArguments = error else {
                Issue.record("Unexpected error \(String(describing: error)).")
                return
            }
            // The retry shows only what the first attempt had not shown.
            #expect(Array(turn.journal.steps.dropFirst(2)) == [
                "request on 1",
                "content Draft",
                "diagnostic Invalid tool arguments received. Retrying this generation round once.",
                "request on 2",
                "content  two"
            ])
            let continuations = try turn.server.requests.compactMap { try $0.previousResponseID }
            #expect(continuations.isEmpty)
            let transcript = try await turn.transcript()
            #expect(transcript == ["user: Read the note"])
            // Both discarded rounds were billed: each counts once.
            #expect(turn.countedUsage() == (2, 200))
        }
    }

    @Test
    func contextLimitIsCompactedAndRetriedOnce() async throws {
        let refusal = "Your input exceeds the context window of this model."
        try await withPromptTurn(
            replies: [.error(refusal), .error(refusal)],
            history: Self.longHistory(characters: 1_000),
            contextWindow: 24_000
        ) { turn in
            let error = await #expect(throws: ChatGPTSubscriptionGenerationError.self) {
                try await turn.send("Go on")
            }
            #expect(error?.errorDescription == refusal)
            #expect(Array(turn.journal.steps.dropFirst(2)) == [
                "request on 1",
                "compacted contextLimitRetry",
                "request on 2"
            ])
            let requests = turn.server.requests
            try #require(requests.count == 2)
            #expect(requests[1].body.count < requests[0].body.count)
            #expect(text(requests[1].body).contains("Go on"))
            // The retry compacts against the estimate of the refused request:
            // an unmeasured one would leave 1,010 tokens.
            let compaction = try #require(turn.journal.contextCompactions.first)
            #expect(compaction.originalEstimatedTokenCount > 1_400)
            #expect(compaction.estimatedTokenCount < 1_000)
            #expect(turn.countedUsage().requests == 0)
        }
    }

    @Test
    func preflightCompactionRebuildsTheRequest() async throws {
        try await withPromptTurn(
            replies: [.text("Hello", id: "resp_1")],
            history: Self.longHistory(characters: 1_800),
            contextWindow: 24_000
        ) { turn in
            #expect(try await turn.send("Go on").text == "Hello")

            #expect(turn.journal.steps == [
                "credentials after user: Go on",
                Self.model,
                "compacted automatic",
                "request on 1",
                "content Hello",
                "metrics new=100 cached=0 output=7",
                "context 107/24000"
            ])
            // Three of the six earlier messages are left, before the prompt.
            let request = try #require(turn.server.requests.first)
            #expect(Self.types(try request.input()) == ["assistant", "user", "assistant", "user"])
            #expect(text(request.body).contains("Go on"))
        }
    }

    @Test
    func interruptedStreamIsRetriedOncePerRequest() async throws {
        try await withPromptTurn(
            replies: [
                .interrupted(after: "Lost", id: "resp_1"),
                .toolCall("tool_local_read", arguments: #"{"path":"note.txt"}"#, id: "resp_2"),
                .interrupted(after: "Lost", id: "resp_3"),
                .interrupted(after: "Lost", id: "resp_4")
            ],
            allowedToolNames: ["local.read"]
        ) { turn in
            try Data("ciao".utf8).write(to: turn.workingDirectory.appendingPathComponent("note.txt"))
            await #expect(throws: ChatGPTSubscriptionResponsesClient.ReplayUnsafeStreamFailure.self) {
                try await turn.send("Read the note")
            }
            // The completed request restores the budget the next round spends;
            // the text of an interrupted response is never shown.
            #expect(Array(turn.journal.steps.dropFirst(2)) == [
                "request on 1",
                Self.interruption,
                "request on 2",
                "metrics new=100 cached=0 output=7",
                "context 107/-",
                "started local.read",
                "finished local.read completed",
                "request on 2",
                Self.interruption,
                "request on 3"
            ])
            #expect(try turn.server.requests.map { try $0.previousResponseID } == [nil, nil, "resp_2", nil])
            #expect(turn.countedUsage().requests == 1)
        }
    }

    @Test(.enabled(if: environmentProvidesNoCredentials))
    func refusedCredentialsAreRenewedBeforeTheRetry() async throws {
        try await withPromptTurn(replies: [.refused(status: 401), .text("Hello", id: "resp_2")]) { turn in
            // Another process already renewed the tokens, so the refresh
            // adopts them without a request.
            try AgentSettingsManifestStore.save(AgentSettingsManifest(
                models: [],
                chatGPTSubscriptionCredentials: CodexAgentCredentials(
                    accessToken: "access-new",
                    refreshToken: "refresh-new",
                    expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
                    accountID: "account-test"
                )
            ))
            #expect(try await turn.send("Hi").text == "Hello")

            #expect(Array(turn.journal.steps.dropFirst(2).prefix(4)) == [
                "request on 1",
                "diagnostic \(ChatGPTSubscriptionGenerationClient.authRefreshDiagnostic())",
                Self.interruption,
                "request on 2"
            ])
            #expect(turn.server.requests.map { $0.headers["Authorization"] }
                == ["Bearer access-old", "Bearer access-new"])
        }
    }

    @Test
    func refusedScreenFrameIsReplacedByTheNote() async throws {
        try await withPromptTurn(replies: [
            .error("This model does not support image input."),
            .text("Hello", id: "resp_2"),
            .text("Again", id: "resp_3")
        ]) { turn in
            let owner = Owner(executorID: await turn.client.toolExecutor.screenShareOwnerID, sessionID: turn.sessionID)
            _ = try #require(turn.runtime.screenShare.begin(owner: owner))
            turn.runtime.screenShare.receiveForCapture(SampleScreen.event(sequence: 1))
            #expect(try await turn.send("What do you see?").text == "Hello")

            #expect(Array(turn.journal.steps.dropFirst(2).prefix(4)) == [
                "request on 1",
                "diagnostic " + RemoteGenerationClient.screenFrameRejectedDiagnostic(
                    provider: AgentRemoteProvider.chatGPTSubscriptionDisplayTitle
                ),
                "request on 2",
                "content Hello"
            ])
            // A response to a request that carried the share is not continued.
            #expect(try await turn.send("And now?").text == "Again")
            let requests = turn.server.requests
            try #require(requests.count == 3)
            #expect(requests.map { text($0.body).contains("input_image") } == [true, false, false])
            #expect(try requests.allSatisfy { try $0.previousResponseID == nil })
        }
    }

    @Test
    func cancelledRoundIsCountedButNotKept() async throws {
        try await withPromptTurn(replies: [.text("Hello", id: "resp_1")]) { turn in
            await #expect(throws: CancellationError.self) {
                try await turn.send("Hi") { event in
                    if case .content = event {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
            }
            #expect(turn.journal.steps.last == "content Hello")
            let transcript = try await turn.transcript()
            #expect(transcript == ["user: Hi"])
            #expect(turn.countedUsage() == (1, 100))
        }
    }
}
