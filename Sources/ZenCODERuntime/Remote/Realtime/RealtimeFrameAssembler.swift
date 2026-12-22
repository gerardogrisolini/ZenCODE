//
//  RealtimeFrameAssembler.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization

/// Creates a connected socket. It throws when the connection cannot be
/// established; any error is mapped with `RealtimeFailure.transportFailure`.
package typealias RealtimeSocketFactory = @Sendable () async throws -> any RealtimeSocket

// MARK: - Frame assembler

/// Reassembles the WebSocket frames of one connection into complete text
/// messages. It is a pure value: it never touches the network.
///
/// Text and binary frames are joined with their `continuation` frames until the
/// final one. A binary message must be valid UTF-8. A message above
/// ``maximumMessageBytes`` is an `.overflow` failure. Ping and pong frames are
/// ignored: the transport already answers a ping with a pong. The close reason
/// is never kept or shown; only the close code is evidence. The one use of the
/// reason is to tell a depleted quota from a server error on a 1011 close (see
/// ``closeFailure(code:reason:)``), by matching it against a closed list of
/// tokens.
package struct RealtimeFrameAssembler: Sendable, Equatable {
    /// The longest reassembled message accepted by default.
    package static let defaultMaximumMessageBytes = 16 * 1_024 * 1_024

    /// What a frame contributed.
    package enum Output: Sendable, Equatable {
        /// No complete message yet: a fragment was stored, or the frame was a
        /// control frame without effect.
        case pending
        /// A complete message.
        case message(String)
        /// The peer closed the connection cleanly.
        case closed
    }

    package let maximumMessageBytes: Int
    /// The bytes of the fragmented message in progress.
    private var fragments: Data?

    package init(maximumMessageBytes: Int = RealtimeFrameAssembler.defaultMaximumMessageBytes) {
        self.maximumMessageBytes = maximumMessageBytes
    }

    /// Takes the next frame. Throws a `RealtimeFailure` for a message that is
    /// invalid (`.invalidEvent`: not UTF-8, or fragments out of sequence), too
    /// long (`.overflow`), or a close that is not clean (see
    /// ``closeFailure(code:reason:)``).
    package mutating func append(_ frame: RemoteWebSocketFrame) throws -> Output {
        switch frame {
        case let .text(text, final):
            guard fragments == nil else {
                throw RealtimeFailure(.invalidEvent)
            }
            guard text.utf8.count <= maximumMessageBytes else {
                throw RealtimeFailure(.overflow)
            }
            if final {
                return .message(text)
            }
            fragments = Data(text.utf8)
            return .pending

        case let .binary(data, final):
            guard fragments == nil else {
                throw RealtimeFailure(.invalidEvent)
            }
            guard data.count <= maximumMessageBytes else {
                throw RealtimeFailure(.overflow)
            }
            if final {
                return .message(try Self.text(of: data))
            }
            fragments = data
            return .pending

        case let .continuation(data, final):
            guard var message = fragments else {
                throw RealtimeFailure(.invalidEvent)
            }
            // Release the stored copy first, so that appending does not copy.
            fragments = nil
            guard message.count + data.count <= maximumMessageBytes else {
                throw RealtimeFailure(.overflow)
            }
            message.append(data)
            if final {
                return .message(try Self.text(of: message))
            }
            fragments = message
            return .pending

        case .ping, .pong:
            return .pending

        case let .close(code, reason):
            fragments = nil
            if let failure = Self.closeFailure(code: code, reason: reason) {
                throw failure
            }
            return .closed
        }
    }

    /// The failure of a close frame with `code`, or `nil` when the close is
    /// clean (no code, or 1000).
    ///
    /// - 1003, 1007 and 1008: the provider refused the configuration or the
    ///   data, so it is a `.providerError`, which a retry would only repeat.
    /// - 1011 whose `reason` reports a depleted quota, balance, or billing
    ///   limit (see ``quotaCloseReasonTokens``): a `.quota`. Gemini Live ends a
    ///   session this way when the prepaid credits run out, right after the
    ///   setup, and a retry would only repeat it.
    /// - Any other 1011, and 1012 and 1013: a `.serverError`.
    /// - Any other code, including 1001 (going away): `.webSocketClosed`.
    ///
    /// The `reason` is only matched, never stored: the failure carries the code
    /// alone. The rule is not specific to Gemini: it applies to the close of
    /// every live provider.
    ///
    /// Trade-off: the reason is free text, and a close frame has no status code
    /// like the `error` message of Gemini Live, which tells a rate limit
    /// (`RESOURCE_EXHAUSTED` with code 429, `.rateLimited`) from a depleted
    /// quota. A rate limit whose text names the quota, such as the standard
    /// text of a Gemini 429 ("You exceeded your current quota, please check
    /// your plan and billing details."), that ends in a 1011 close is therefore
    /// a `.quota`: the user is told to check the plan and billing instead of to
    /// wait a moment. Neither is a recoverable drop, so a reconnection behaves
    /// the same; only the message differs, and it is closer to the cause than
    /// the `.serverError` that the close was before.
    package static func closeFailure(code: UInt16?, reason: String? = nil) -> RealtimeFailure? {
        guard let code else {
            return nil
        }
        let closeCode = Int(code)
        switch code {
        case 1000:
            return nil
        case 1003, 1007, 1008:
            return RealtimeFailure(.providerError, closeCode: closeCode)
        case 1011 where reportsQuotaDepletion(reason):
            return RealtimeFailure(.quota, closeCode: closeCode)
        case 1011, 1012, 1013:
            return RealtimeFailure(.serverError, closeCode: closeCode)
        default:
            return RealtimeFailure.webSocketClosed(code: closeCode)
        }
    }

    /// The lowercase fragments of a close reason that name a depleted quota,
    /// balance, or billing limit. Anything else in a reason is ignored.
    package static let quotaCloseReasonTokens = [
        "credits are depleted", "quota", "billing", "resource_exhausted"
    ]

    private static func reportsQuotaDepletion(_ reason: String?) -> Bool {
        guard let reason = reason?.lowercased(), !reason.isEmpty else {
            return false
        }
        return quotaCloseReasonTokens.contains { reason.contains($0) }
    }

    private static func text(of data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else {
            throw RealtimeFailure(.invalidEvent)
        }
        return text
    }
}
