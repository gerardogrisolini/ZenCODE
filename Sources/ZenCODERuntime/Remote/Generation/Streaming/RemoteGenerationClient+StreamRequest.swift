//
//  RemoteGenerationClient+StreamRequest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/07/26.
//

import Foundation

extension RemoteGenerationClient {
    // MARK: - Stream transport + accumulation

    public func streamRequest(
        path: String,
        body: [String: Any],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void,
        eventParser: @escaping ([String: Any]) -> [ParsedRemoteStreamEvent]
    ) async throws -> RemoteStreamResult {
        let request = try RemoteStreamTransport.buildHTTPStreamingRequest(
            path: path,
            body: body,
            provider: provider,
            apiKey: apiKey,
            endpointBaseURLOverride: streamEndpointBaseURLOverride
        )

        if !configuration.appMode {
            await onEvent(.diagnostic(
                "Remote request: \(provider.displayTitle) \(provider.modelID)."
            ))
        }
        let requestStartedAt = Date()
        let response = try await openStream(for: request)
        try await RemoteStreamTransport.validateHTTPResponse(response)

        var accumulator = RemoteStreamAccumulator()
        var didReceiveDone = false
        // An explicit iterator, not `for try await`: after `[DONE]` it must
        // read the rest of the body, which a second iterator cannot do
        // (`bodyAlreadyConsumed`).
        var eventIterator = response.body.sseEvents().makeAsyncIterator()
        while let event = try await eventIterator.next() {
            try Task.checkCancellation()
            let payload = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
            if payload == "[DONE]" {
                didReceiveDone = true
                // The connection goes back to the keep-alive pool only when
                // its body was read to the end, and the response normally
                // ends right after the marker. Whatever the outcome of this
                // bounded read, the result is already complete: when it fails
                // or runs out of budget the connection is closed, as before.
                await eventIterator.drainToEnd(
                    budget: streamDrainBudget,
                    maximumBytes: streamDrainMaximumBytes
                )
                break
            }
            guard let object = RemoteStreamTransport.jsonObject(from: payload) else {
                continue
            }
            for event in eventParser(object) {
                try await accumulator.ingest(event, onEvent: onEvent)
            }
        }
        if isKimiChatCompletions, !didReceiveDone {
            throw RemoteGenerationClientError.remoteFailure(
                "Kimi streaming response ended before the [DONE] marker."
            )
        }
        await accumulator.finish(onEvent: onEvent)
        do {
            return try accumulator.result(requestStartedAt: requestStartedAt)
        } catch RemoteGenerationClientError.invalidToolArguments {
            // Ended with usage (billed) but invalid tool arguments: the prompt loop discards and
            // retries the round, so no result reaches it to be counted.
            recordUsageStatistics(accumulator.completedStats(requestStartedAt: requestStartedAt))
            throw RemoteGenerationClientError.invalidToolArguments
        }
    }

    /// Retries only while opening the transport before its response head. Once
    /// `RemoteTransportCore` returns a head, failures propagate from the body
    /// so partial text or tool calls are never replayed by issuing the
    /// streaming POST again.
    func openStream(
        for request: RemoteHTTPStreamingRequest
    ) async throws -> RemoteHTTPStreamingResponse {
        var attempt = 0
        while true {
            do {
                // `openHTTPStream` resolves only after the response head, so
                // the retry loop cannot observe a post-head/body failure.
                return try await transport.openHTTPStream(request)
            } catch {
                guard RemoteStreamTransport.shouldRetryStreamOpening(
                    error: error,
                    attempt: attempt
                ) else {
                    throw error
                }
                try Task.checkCancellation()
                try await Task.sleep(
                    nanoseconds: RemoteStreamTransport
                        .streamOpeningRetryDelayNanoseconds(attempt: attempt)
                )
                attempt += 1
            }
        }
    }
}
