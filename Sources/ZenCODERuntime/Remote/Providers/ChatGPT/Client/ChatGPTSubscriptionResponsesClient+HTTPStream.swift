//
//  ChatGPTSubscriptionResponsesClient+HTTPStream.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/07/26.
//

import Foundation

extension ChatGPTSubscriptionResponsesClient {
    func streamEventsOverHTTP(
        body: [String: Any],
        sessionID: String,
        threadID: String,
        fallbackScopeID: String,
        didActivateHTTPFallback: Bool,
        onEvent: ([String: Any]) async throws -> Void
    ) async throws -> StreamCompletion {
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
