//
//  ChatGPTSubscriptionResponsesClient.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/07/26.
//

import Foundation
import ToolCore

public struct ChatGPTSubscriptionResponsesClient: Sendable {
    public struct StreamCompletion: Sendable {
        public let responseID: String?
        public let didActivateHTTPFallback: Bool

        init(
            responseID: String?,
            didActivateHTTPFallback: Bool = false
        ) {
            self.responseID = responseID
            self.didActivateHTTPFallback = didActivateHTTPFallback
        }
    }

    typealias HTTPFallbackOverride = @Sendable (
        JSONValue,
        String
    ) async throws -> StreamCompletion

    struct WebSocketLease {
        let sessionID: String
        let task: any ChatGPTSubscriptionWebSocketTask
        let isCached: Bool
        let isReused: Bool
        /// Fences a late release from changing the ownership of a later lease
        /// that happens to reuse the same task.
        let leaseID: UInt64
    }

    private struct WebSocketIdleTimeoutError: LocalizedError {
        let timeoutNanoseconds: UInt64

        var errorDescription: String? {
            let seconds = timeoutNanoseconds / 1_000_000_000
            return "WebSocket idle timeout after \(seconds)s"
        }
    }

    private struct WebSocketStreamFailure: Error {
        let underlying: Error
        let receivedReplayUnsafeEvent: Bool
        /// True when the request frame carrying `previous_response_id` may have
        /// reached the server before the failure. A retry must then replay the
        /// full conversation: the server may have consumed or invalidated that
        /// continuation state, and re-sending it yields an invalid-response_id
        /// rejection.
        let didSendContinuationPayload: Bool
    }

    /// Preserves the replay boundary when a lower-level transport failure is
    /// returned to the generation runner. The localized description delegates
    /// to the original error so backend request IDs remain visible to users.
    struct ReplayUnsafeStreamFailure: LocalizedError {
        let underlying: Error

        var errorDescription: String? {
            underlying.localizedDescription
        }
    }

    /// Provenance-preserving representation of a structured transient failure
    /// emitted by the Responses backend. Text alone is not enough to make a
    /// callback or a different provider error retryable.
    struct RetryableBackendFailure: LocalizedError {
        let message: String
        let retryDelayNanoseconds: UInt64?

        init(
            message: String,
            retryDelayNanoseconds: UInt64? = nil
        ) {
            self.message = message
            self.retryDelayNanoseconds = retryDelayNanoseconds
        }

        var errorDescription: String? {
            message
        }
    }

    public let credentials: CodexAgentCredentials
    public let baseURL: URL
    public let webSocketPool: ChatGPTSubscriptionWebSocketPool
    private let retrySleep: @Sendable (Int) async throws -> Void
    private let retryDelaySleep: @Sendable (UInt64) async throws -> Void
    private let httpFallbackOverride: HTTPFallbackOverride?

    /// Matches Codex's default Responses stream retry budget. Keeping the
    /// shorter 200 ms exponential base preserves a bounded fallback delay while
    /// giving brief backend overloads more opportunities to recover.
    static let maxRetries = 5
    static let baseRetryDelayNanoseconds: UInt64 = 200_000_000
    static let webSocketBetaHeader = "responses_websockets=2026-02-06"
    static let webSocketIdleTimeoutNanoseconds: UInt64? = nil

    public init(
        credentials: CodexAgentCredentials,
        baseURL: URL = URL(string: "https://chatgpt.com/backend-api")!,
        webSocketPool: ChatGPTSubscriptionWebSocketPool =
            ChatGPTSubscriptionWebSocketPool()
    ) {
        self.init(
            credentials: credentials,
            baseURL: baseURL,
            webSocketPool: webSocketPool,
            retrySleep: { attempt in
                try await Self.sleepForRetry(attempt: attempt)
            }
        )
    }

    init(
        credentials: CodexAgentCredentials,
        baseURL: URL,
        webSocketPool: ChatGPTSubscriptionWebSocketPool,
        retrySleep: @escaping @Sendable (Int) async throws -> Void,
        retryDelaySleep: @escaping @Sendable (UInt64) async throws -> Void = {
            try await Task.sleep(nanoseconds: $0)
        },
        httpFallbackOverride: HTTPFallbackOverride? = nil
    ) {
        self.credentials = credentials
        self.baseURL = baseURL
        self.webSocketPool = webSocketPool
        self.retrySleep = retrySleep
        self.retryDelaySleep = retryDelaySleep
        self.httpFallbackOverride = httpFallbackOverride
    }

    public func streamEvents(
        input: JSONValue,
        model: String,
        instructions: String,
        reasoningEffort: String?,
        preservesCatalogReasoningEffort: Bool = false,
        textVerbosity: String,
        sessionID: String,
        threadID: String? = nil,
        fallbackScopeID: String? = nil,
        promptCacheKey: String? = nil,
        cachedWebSocketInput: JSONValue? = nil,
        previousResponseID: String? = nil,
        allowsFreshWebSocketContinuation: Bool = false,
        toolPayloads: JSONValue = .array([]),
        maxOutputTokens: Int? = nil,
        onEvent: ([String: Any]) async throws -> Void
    ) async throws -> StreamCompletion {
        let body = ChatGPTSubscriptionRequestBuilder.requestBody(
            input: input,
            model: model,
            instructions: instructions,
            reasoningEffort: reasoningEffort,
            preservesCatalogReasoningEffort: preservesCatalogReasoningEffort,
            textVerbosity: textVerbosity,
            sessionID: sessionID,
            promptCacheKey: promptCacheKey,
            toolPayloads: toolPayloads,
            maxOutputTokens: maxOutputTokens
        )

        let resolvedThreadID = threadID?.nilIfBlank ?? sessionID
        let resolvedFallbackScopeID = fallbackScopeID?.nilIfBlank
            ?? resolvedThreadID

        var attempt = 0
        var suppressContinuationReplay = false
        while true {
            try Task.checkCancellation()
            let acquisition = webSocketPool.acquire(
                sessionID: sessionID,
                request: webSocketRequest(
                    sessionID: sessionID,
                    threadID: resolvedThreadID
                ),
                fallbackScopeID: resolvedFallbackScopeID
            )
            let lease: WebSocketLease
            switch acquisition {
            case let .acquired(acquiredLease):
                lease = acquiredLease
            case .useHTTPFallback:
                return try await streamEventsOverHTTPWithRetry(
                    body: body,
                    sessionID: sessionID,
                    threadID: resolvedThreadID,
                    fallbackScopeID: resolvedFallbackScopeID,
                    didActivateHTTPFallback: false,
                    onEvent: onEvent
                )
            case .closed:
                throw CancellationError()
            }

            do {
                return try await streamEventsOverWebSocket(
                    body: body,
                    cachedInput: suppressContinuationReplay ? nil : cachedWebSocketInput,
                    previousResponseID: suppressContinuationReplay ? nil : previousResponseID,
                    allowsFreshContinuation: allowsFreshWebSocketContinuation,
                    lease: lease,
                    onEvent: onEvent
                )
            } catch let failure as WebSocketStreamFailure {
                if Self.shouldActivateHTTPFallback(
                    failure.underlying,
                    receivedReplayUnsafeEvent: failure.receivedReplayUnsafeEvent,
                    attempt: attempt
                ) {
                    let didActivateHTTPFallback = webSocketPool.activateHTTPFallback(
                        scopeID: resolvedFallbackScopeID
                    )
                    return try await streamEventsOverHTTPWithRetry(
                        body: body,
                        sessionID: sessionID,
                        threadID: resolvedThreadID,
                        fallbackScopeID: resolvedFallbackScopeID,
                        didActivateHTTPFallback: didActivateHTTPFallback,
                        onEvent: onEvent
                    )
                }
                guard Self.shouldRetryWebSocketFailure(
                    failure.underlying,
                    receivedReplayUnsafeEvent: failure.receivedReplayUnsafeEvent,
                    attempt: attempt
                ) else {
                    if failure.receivedReplayUnsafeEvent {
                        throw ReplayUnsafeStreamFailure(
                            underlying: failure.underlying
                        )
                    }
                    throw failure.underlying
                }
                if failure.didSendContinuationPayload {
                    // The failed attempt may have consumed the previous
                    // response state server-side. `body` always carries the
                    // full conversation input, so later attempts fall back to
                    // a complete replay instead of a stale previous_response_id.
                    suppressContinuationReplay = true
                }
                try await sleepForRetry(
                    failure.underlying,
                    attempt: attempt
                )
                attempt += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard Self.shouldRetryTransportError(error, attempt: attempt) else {
                    throw error
                }
                try await retrySleep(attempt)
                attempt += 1
            }
        }
    }

    private func sleepForRetry(
        _ error: Error,
        attempt: Int
    ) async throws {
        if let failure = error as? RetryableBackendFailure,
           let retryDelayNanoseconds = failure.retryDelayNanoseconds {
            try await retryDelaySleep(retryDelayNanoseconds)
            return
        }
        try await retrySleep(attempt)
    }

    private func streamEventsOverWebSocket(
        body: [String: Any],
        cachedInput: JSONValue?,
        previousResponseID: String?,
        allowsFreshContinuation: Bool,
        lease: WebSocketLease,
        onEvent: ([String: Any]) async throws -> Void
    ) async throws -> StreamCompletion {
        var keepConnection = false
        var responseID: String?
        var didReceiveTerminalEvent = false
        var didReceiveReplayUnsafeEvent = false
        var didSendContinuationPayload = false

        defer {
            webSocketPool.release(
                lease,
                keepAlive: keepConnection && didReceiveTerminalEvent
            )
        }

        do {
            try await withTaskCancellationHandler {
                let payloadObject = Self.webSocketRequestPayload(
                    body: body,
                    cachedInput: cachedInput,
                    previousResponseID: previousResponseID,
                    useCachedContinuation: lease.isReused || allowsFreshContinuation
                )
                let includesContinuation =
                    payloadObject["previous_response_id"] != nil
                let payload = try JSONValue(
                    jsonObject: payloadObject
                ).jsonData(
                    outputFormatting: [.withoutEscapingSlashes]
                )
                guard let text = String(data: payload, encoding: .utf8) else {
                    throw ChatGPTSubscriptionGenerationError.invalidResponse
                }

                // Probe fresh and reused sockets: a pooled connection can die
                // between heartbeats, and this exposes it before the payload is
                // committed. The task awaits a matching pong, not just a write.
                try await webSocketPool.waitUntilReady(lease.task)

                // Conservatively record continuation delivery before the frame
                // goes out: a mid-send failure may still have delivered it.
                didSendContinuationPayload = includesContinuation
                try await lease.task.send(.text(text))

                while !didReceiveTerminalEvent {
                    try Task.checkCancellation()
                    let message = try await Self.receiveWebSocketMessage(
                        from: lease.task,
                        timeoutNanoseconds: Self.webSocketIdleTimeoutNanoseconds
                    )
                    guard let data = Self.webSocketData(from: message) else {
                        continue
                    }
                    let objects = try Self.decodedJSONObjectSequence(from: data)
                    for object in objects {
                        if responseID == nil {
                            responseID = ChatGPTSubscriptionGenerationClient.responseID(
                                from: object
                            )
                        }
                        if let failure = Self.retryableBackendFailure(from: object) {
                            throw failure
                        }
                        if Self.isReplayUnsafeStreamEvent(object) {
                            didReceiveReplayUnsafeEvent = true
                        }
                        try await onEvent(object)
                        if Self.isTerminalEvent(object) {
                            didReceiveTerminalEvent = true
                        }
                    }
                }
            } onCancel: {
                lease.task.cancel(
                    with: ChatGPTSubscriptionWebSocketCloseCode.goingAway,
                    reason: nil
                )
            }

            keepConnection = true
            return StreamCompletion(responseID: responseID)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Self.isCancellationError(error) || Task.isCancelled {
                throw CancellationError()
            }
            throw WebSocketStreamFailure(
                underlying: error,
                receivedReplayUnsafeEvent: didReceiveReplayUnsafeEvent,
                didSendContinuationPayload: didSendContinuationPayload
            )
        }
    }

    private func streamEventsOverHTTPWithRetry(
        body: [String: Any],
        sessionID: String,
        threadID: String,
        fallbackScopeID: String,
        didActivateHTTPFallback: Bool,
        onEvent: ([String: Any]) async throws -> Void
    ) async throws -> StreamCompletion {
        var attempt = 0
        while true {
            guard !webSocketPool.isHTTPFallbackScopeClosed(
                scopeID: fallbackScopeID
            ) else {
                throw CancellationError()
            }

            do {
                return try await streamEventsOverHTTP(
                    body: body,
                    sessionID: sessionID,
                    threadID: threadID,
                    fallbackScopeID: fallbackScopeID,
                    didActivateHTTPFallback: didActivateHTTPFallback,
                    onEvent: onEvent
                )
            } catch {
                guard Self.shouldRetryHTTPFailure(error, attempt: attempt) else {
                    throw error
                }
                try await sleepForRetry(error, attempt: attempt)
                attempt += 1
            }
        }
    }

    private func streamEventsOverHTTP(
        body: [String: Any],
        sessionID: String,
        threadID: String,
        fallbackScopeID: String,
        didActivateHTTPFallback: Bool,
        onEvent: ([String: Any]) async throws -> Void
    ) async throws -> StreamCompletion {
        if let httpFallbackOverride {
            let completion = try await httpFallbackOverride(
                JSONValue(jsonObject: body),
                sessionID
            )
            return StreamCompletion(
                responseID: completion.responseID,
                didActivateHTTPFallback: didActivateHTTPFallback
            )
        }

        let lease = try await webSocketPool.openHTTPStream(
            try request(
                for: body,
                sessionID: sessionID,
                threadID: threadID
            ),
            scopeID: fallbackScopeID
        )
        defer { webSocketPool.releaseHTTPStream(lease) }
        let response = lease.response
        guard (200..<300).contains(response.status) else {
            let output = try await RemoteStreamTransport.collectErrorBody(
                from: response.body
            )
            throw ChatGPTSubscriptionGenerationError.http(
                status: response.status,
                output: Self.enrichedLimitOutput(
                    status: response.status,
                    output: output,
                    headers: response.headers
                )
            )
        }

        var responseID: String?
        var didReceiveTerminalEvent = false
        var didReceiveReplayUnsafeEvent = false
        // An explicit iterator, not `for try await`: when the loop leaves on
        // `[DONE]` or on the terminal event, the rest of the body must still be
        // read from the same iterator for the connection to be reusable.
        var eventIterator = response.body.sseEvents().makeAsyncIterator()
        do {
            eventLoop: while let event = try await eventIterator.next() {
                try Task.checkCancellation()
                let payload = event.data.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if payload.isEmpty {
                    continue
                }
                if payload == "[DONE]" {
                    break
                }
                let objects = try Self.decodedJSONObjectSequence(
                    from: Data(payload.utf8)
                )
                for object in objects {
                    if responseID == nil {
                        responseID = ChatGPTSubscriptionGenerationClient.responseID(
                            from: object
                        )
                    }
                    if let failure = Self.retryableBackendFailure(from: object) {
                        throw failure
                    }
                    if Self.isReplayUnsafeStreamEvent(object) {
                        didReceiveReplayUnsafeEvent = true
                    }
                    try await onEvent(object)
                    if Self.isTerminalEvent(object) {
                        didReceiveTerminalEvent = true
                        break eventLoop
                    }
                }
            }
            if didReceiveTerminalEvent {
                // The terminal event ends the response, but the body (a
                // trailing `[DONE]`, the chunked terminator) is not read yet,
                // and only a body read to its end lets the connection return
                // to the keep-alive pool. The read is bounded and never
                // throws: whatever its outcome the completion is already
                // known, and on failure the connection is closed as before.
                await eventIterator.drainToEnd()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if didReceiveReplayUnsafeEvent {
                throw ReplayUnsafeStreamFailure(underlying: error)
            }
            throw error
        }

        guard didReceiveTerminalEvent else {
            let error = ChatGPTSubscriptionGenerationError.invalidResponse
            if didReceiveReplayUnsafeEvent {
                throw ReplayUnsafeStreamFailure(underlying: error)
            }
            throw error
        }

        return StreamCompletion(
            responseID: responseID,
            didActivateHTTPFallback: didActivateHTTPFallback
        )
    }

    static func receiveWebSocketMessage(
        from task: any ChatGPTSubscriptionWebSocketTask,
        timeoutNanoseconds: UInt64?
    ) async throws -> ChatGPTSubscriptionWebSocketMessage {
        guard let timeoutNanoseconds, timeoutNanoseconds > 0 else {
            return try await task.receive()
        }
        return try await withThrowingTaskGroup(
            of: ChatGPTSubscriptionWebSocketMessage.self
        ) { group in
            group.addTask(name: "ChatGPT WebSocket receive") {
                try await task.receive()
            }
            group.addTask(name: "ChatGPT WebSocket idle timeout") {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                task.cancel(
                    with: ChatGPTSubscriptionWebSocketCloseCode.normalClosure,
                    reason: nil
                )
                throw WebSocketIdleTimeoutError(
                    timeoutNanoseconds: timeoutNanoseconds
                )
            }

            do {
                guard let message = try await group.next() else {
                    throw ChatGPTSubscriptionGenerationError.invalidResponse
                }
                group.cancelAll()
                return message
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    static func webSocketData(
        from message: ChatGPTSubscriptionWebSocketMessage
    ) -> Data? {
        switch message {
        case let .binary(data):
            return data
        case let .text(text):
            return Data(text.utf8)
        }
    }
}
