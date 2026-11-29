//
//  ChatGPTSubscriptionContinuationTests+Part2.swift
//  ZenCODE
//
//  Second part of the ChatGPT Subscription continuation tests: encrypted
//  reasoning replay, the Codex WebSocket handshake and pool, connection-limit
//  and rate-limit retries, and the NIO client fallback to HTTP, with their
//  private pool harness.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension RemoteSessionSnapshotTests {
    @Test
    func chatGPTSubscriptionReplayStripsReasoningContentWhenEncrypted() throws {
        let reasoningItems: [[String: Any]] = [
            [
                "type": "reasoning",
                "id": "rs_1",
                "summary": [],
                "encrypted_content": "encrypted-state",
                "content": [
                    [
                        "type": "reasoning_text",
                        "text": "hidden thought"
                    ]
                ]
            ]
        ]
        let reasoningData = try JSONValue(jsonObject: reasoningItems).jsonData(
            outputFormatting: [.withoutEscapingSlashes]
        )
        let messages: [[String: Any]] = [
            ["role": "system", "content": "System prompt"],
            ["role": "user", "content": "First prompt"],
            [
                "role": "assistant",
                "content": "Visible answer",
                "reasoning_items": String(decoding: reasoningData, as: UTF8.self)
            ],
            ["role": "user", "content": "Second prompt"]
        ]
        let payload = ChatGPTSubscriptionRequestBuilder.requestInputPayload(
            from: messages,
            continuation: nil
        )
        let reasoningItem = try #require(
            payload.input.compactMap { $0 as? [String: Any] }
                .first { $0["type"] as? String == "reasoning" }
        )

        #expect(reasoningItem["id"] == nil)
        #expect(reasoningItem["encrypted_content"] as? String == "encrypted-state")
        #expect(reasoningItem["summary"] != nil)
        #expect(reasoningItem["content"] == nil)
    }

    @Test
    func chatGPTSubscriptionWebSocketUsesCodexHandshakeHeaders() {
        let client = ChatGPTSubscriptionResponsesClient(
            credentials: chatGPTSubscriptionTestCredentials()
        )

        let request = client.webSocketRequest(
            sessionID: "session-chatgpt",
            threadID: "logical-session"
        )

        #expect(
            request.headerValue(for: "session-id") == "session-chatgpt"
        )
        #expect(
            request.headerValue(for: "thread-id") == "logical-session"
        )
        #expect(request.headerValue(for: "session_id") == nil)
        #expect(
            request.headerValue(for: "OpenAI-Beta")
                == "responses_websockets=2026-02-06"
        )
        #expect(
            request.headerValue(for: "x-client-request-id")
                == "logical-session"
        )
    }

    @Test
    func chatGPTSubscriptionWebSocketPoolReopensExpiredIdleSocketWithCurrentRequest() async throws {
        let harness = ChatGPTSubscriptionWebSocketPoolHarness(
            maximumConnectionAge: .seconds(10)
        )
        defer { await harness.pool.shutdown() }
        let oldRequest = harness.request(authorization: "Bearer stale")
        let firstLease = try harness.acquire(
            sessionID: "session-age-boundary",
            request: oldRequest
        )
        harness.pool.release(firstLease, keepAlive: true)

        harness.advance(by: .seconds(9))
        let underBoundaryLease = try harness.acquire(
            sessionID: "session-age-boundary",
            request: harness.request(authorization: "Bearer ignored")
        )
        #expect(underBoundaryLease.isReused)
        #expect(underBoundaryLease.task === firstLease.task)
        harness.pool.release(underBoundaryLease, keepAlive: true)

        harness.advance(by: .seconds(1))
        let currentRequest = harness.request(authorization: "Bearer current")
        let renewedLease = try harness.acquire(
            sessionID: "session-age-boundary",
            request: currentRequest
        )

        #expect(!renewedLease.isReused)
        #expect(renewedLease.task !== firstLease.task)
        #expect(harness.closeCount(for: firstLease.task) == 1)
        #expect(harness.createdRequests().count == 2)
        #expect(
            harness.createdRequests().last?.headerValue(
                for: "Authorization"
            ) == "Bearer current"
        )

        harness.pool.release(renewedLease, keepAlive: false)
        #expect(harness.closeCount(for: renewedLease.task) == 1)
    }
}

private final class ChatGPTSubscriptionWebSocketPoolHarness: @unchecked Sendable {
    let pool: ChatGPTSubscriptionWebSocketPool

    private let state: ChatGPTSubscriptionWebSocketPoolHarnessState

    init(maximumConnectionAge: Duration) {
        let state = ChatGPTSubscriptionWebSocketPoolHarnessState()

        self.state = state
        self.pool = ChatGPTSubscriptionWebSocketPool(
            heartbeatIntervalNanoseconds: UInt64.max,
            maximumConnectionAge: maximumConnectionAge,
            monotonicClock: {
                state.clock.withLock { $0 }
            },
            webSocketTaskFactory: { request in
                state.requests.withLock { $0.append(request) }
                return ChatGPTSubscriptionTestWebSocketTask()
            },
            closeWebSocketTask: { task in
                state.closeCounts.withLock {
                    $0[ObjectIdentifier(task), default: 0] += 1
                }
                task.cancel(
                    with: ChatGPTSubscriptionWebSocketCloseCode.normalClosure,
                    reason: nil
                )
            }
        )
    }

    func request(authorization: String? = nil) -> RemoteWebSocketRequest {
        var headers: [RemoteHTTPHeader] = []
        if let authorization {
            headers.append(
                RemoteHTTPHeader(name: "Authorization", value: authorization)
            )
        }
        return RemoteWebSocketRequest(
            url: URL(string: "wss://example.invalid/responses")!,
            headers: headers
        )
    }

    /// A lease from the production acquire path, under a fallback scope that
    /// never routes to HTTP.
    func acquire(
        sessionID: String,
        request: RemoteWebSocketRequest
    ) throws -> ChatGPTSubscriptionResponsesClient.WebSocketLease {
        struct NotAcquired: Error {}
        guard case let .acquired(lease) = pool.acquire(
            sessionID: sessionID,
            request: request,
            fallbackScopeID: sessionID
        ) else {
            throw NotAcquired()
        }
        return lease
    }

    func advance(by duration: Duration) {
        state.clock.withLock {
            $0 = $0.advanced(by: duration)
        }
    }

    func createdRequests() -> [RemoteWebSocketRequest] {
        state.requests.withLock { $0 }
    }

    func closeCount(
        for task: any ChatGPTSubscriptionWebSocketTask
    ) -> Int {
        state.closeCounts.withLock { $0[ObjectIdentifier(task), default: 0] }
    }
}

private final class ChatGPTSubscriptionWebSocketPoolHarnessState: @unchecked Sendable {
    let clock = Mutex(ContinuousClock.now)
    let requests = Mutex<[RemoteWebSocketRequest]>([])
    let closeCounts = Mutex<[ObjectIdentifier: Int]>([:])
}

private extension RemoteWebSocketRequest {
    func headerValue(for name: String) -> String? {
        headers.first {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }?.value
    }
}
