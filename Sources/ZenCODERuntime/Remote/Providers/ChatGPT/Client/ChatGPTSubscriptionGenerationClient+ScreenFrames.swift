//
//  ChatGPTSubscriptionGenerationClient+ScreenFrames.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The shared screen on the ChatGPT Subscription requests. A request that
//  carries it replays the whole conversation, and its response never becomes
//  the continuation of the next one: with `previous_response_id` the server
//  would keep the frame in the state every later request builds on.
//

import Foundation
import ToolCore

extension ChatGPTSubscriptionGenerationClient {
    /// The input of one request and the payload it comes from.
    ///
    /// Without a screen attachment the payload is
    /// ``ChatGPTSubscriptionRequestBuilder/requestInputPayload(from:continuation:)``
    /// of `continuation` and `outgoingInput` is its `input`, unchanged. With
    /// one, the payload is built without the continuation (no
    /// `previous_response_id`, no delta) and `outgoingInput` is the full input
    /// followed by the attachment
    /// (``RemoteGenerationClient/responsesInput(_:appendingScreenAttachment:)``).
    /// `payload.input` never holds the attachment: it is what the estimate and
    /// the compaction measure.
    static func screenAwareRequestPayload(
        from wireMessages: [[String: Any]],
        continuation: ChatGPTSubscriptionContinuationState?,
        screenAttachment: RemoteScreenAttachment?
    ) -> (
        payload: (instructions: String?, input: [Any], cachedWebSocketInput: [Any]?, previousResponseID: String?),
        outgoingInput: [Any]
    ) {
        let payload = ChatGPTSubscriptionRequestBuilder.requestInputPayload(
            from: wireMessages,
            continuation: screenAttachment == nil ? continuation : nil
        )
        return (
            payload,
            RemoteGenerationClient.responsesInput(
                payload.input,
                appendingScreenAttachment: screenAttachment
            )
        )
    }

    /// The response ID a completed round records, on its assistant message and
    /// as the continuation of the next request: none when the request carried
    /// the shared screen, so that neither the next request nor a session
    /// restored from the history continues from a response whose server-side
    /// state holds the frame.
    static func continuationResponseID(
        _ responseID: String?,
        carriedScreenAttachment: Bool
    ) -> String? {
        carriedScreenAttachment ? nil : responseID?.nilIfBlank
    }

    /// Whether a request that carried a frame was refused because of the image
    /// (``RemoteGenerationClient/isScreenFrameRejectedError(_:)``, plus the
    /// HTTP and `response.failed` errors of this provider). Cancellations and
    /// failures after output that cannot be replayed never qualify.
    static func isScreenFrameRejectedError(_ error: Error, isCancelled: Bool) -> Bool {
        guard !isCancelled,
              !ChatGPTSubscriptionResponsesClient.isCancellationError(error),
              !(error is ChatGPTSubscriptionResponsesClient.ReplayUnsafeStreamFailure) else {
            return false
        }
        if RemoteGenerationClient.isScreenFrameRejectedError(error) {
            return true
        }
        switch error as? ChatGPTSubscriptionGenerationError {
        case let .http(_, output)?, let .responseFailed(output)?:
            return RemoteGenerationClient.messageIndicatesScreenFrameRejection(output)
        default:
            return false
        }
    }
}
