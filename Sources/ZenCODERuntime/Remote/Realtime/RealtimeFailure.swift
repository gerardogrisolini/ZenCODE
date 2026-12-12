//
//  RealtimeFailure.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The closed failure vocabulary of a live (realtime) voice connection. A
//  failure carries a cause and optional numeric evidence only: never provider
//  text, message bodies, URLs, or credentials.
//

import Foundation
import ToolCore

/// A failure of a live connection, independent of the provider dialect.
///
/// Only closed categories and numeric evidence are stored. The provider's own
/// error text, the body of a rejected WebSocket upgrade, URLs, and API keys
/// never reach a failure, so its description is safe to show or log.
package struct RealtimeFailure: Error, LocalizedError, Equatable, Sendable {
    package enum Cause: String, Sendable, CaseIterable {
        case quota
        case rateLimited = "rate_limited"
        case authRejected = "auth_rejected"
        case accessDenied = "access_denied"
        case modelUnavailable = "model_unavailable"
        case serverError = "server_error"
        case httpRejected = "http_rejected"
        case providerError = "provider_error"
        case offline
        case network
        case timeout
        case sessionExpired = "session_expired"
        case webSocketClosed = "websocket_closed"
        case invalidEvent = "invalid_event"
        case overflow
        case disconnected
        case unknown
    }

    package let cause: Cause
    /// HTTP status of a rejected WebSocket upgrade.
    package let httpStatus: Int?
    /// WebSocket close code received from the peer.
    package let closeCode: Int?
    /// Numeric error code reported by the provider.
    package let providerCode: Int?
    /// A provider status token already matched against an allowlist by the
    /// dialect (for example `RESOURCE_EXHAUSTED`); never free text.
    package let providerStatus: String?
    /// Display name of the provider the failure is attributed to.
    package let providerName: String?

    package init(
        _ cause: Cause,
        httpStatus: Int? = nil,
        closeCode: Int? = nil,
        providerCode: Int? = nil,
        providerStatus: String? = nil,
        providerName: String? = nil
    ) {
        self.cause = cause
        self.httpStatus = httpStatus
        self.closeCode = closeCode
        self.providerCode = providerCode
        self.providerStatus = providerStatus
        self.providerName = providerName
    }

    /// A copy attributed to `providerName`; a blank name clears the attribution.
    package func attributed(to providerName: String) -> RealtimeFailure {
        RealtimeFailure(
            cause,
            httpStatus: httpStatus,
            closeCode: closeCode,
            providerCode: providerCode,
            providerStatus: providerStatus,
            providerName: providerName.nilIfBlank
        )
    }

    /// Whether the connection dropped in a way a new connection may recover
    /// from, as opposed to a rejection or a protocol failure that a retry
    /// would only repeat.
    package var isRecoverableDrop: Bool {
        switch cause {
        case .network, .timeout, .sessionExpired, .webSocketClosed, .disconnected:
            return true
        case .quota, .rateLimited, .authRejected, .accessDenied, .modelUnavailable,
             .serverError, .httpRejected, .providerError, .offline, .invalidEvent,
             .overflow, .unknown:
            return false
        }
    }

    // MARK: - Mapping

    /// The failure of a rejected WebSocket upgrade with HTTP `status`.
    package static func httpFailure(status: Int) -> RealtimeFailure {
        switch status {
        case 401:
            return RealtimeFailure(.authRejected, httpStatus: status)
        case 403:
            return RealtimeFailure(.accessDenied, httpStatus: status)
        case 404:
            return RealtimeFailure(.modelUnavailable, httpStatus: status)
        case 429:
            return RealtimeFailure(.rateLimited, httpStatus: status)
        case 500...599:
            return RealtimeFailure(.serverError, httpStatus: status)
        default:
            return RealtimeFailure(.httpRejected, httpStatus: status)
        }
    }

    /// The failure of a WebSocket that the peer closed, with its close code
    /// when one was received.
    package static func webSocketClosed(code: Int?) -> RealtimeFailure {
        RealtimeFailure(.webSocketClosed, closeCode: code)
    }

    /// Maps any error thrown by the transport to a failure. The body of a
    /// rejected upgrade is discarded: only its HTTP status is kept.
    package static func transportFailure(_ error: any Error) -> RealtimeFailure {
        if let failure = error as? RealtimeFailure {
            return failure
        }
        guard let transportError = error as? RemoteTransportError else {
            return RealtimeFailure(.unknown)
        }
        switch transportError {
        case .timeout:
            return RealtimeFailure(.timeout)
        case let .upgradeRejected(status, _):
            return httpFailure(status: status)
        case .closed:
            return RealtimeFailure(.webSocketClosed)
        case .connectionFailure, .tlsFailure, .protocolViolation, .shutdown:
            return RealtimeFailure(.network)
        case .invalidURL, .unsupportedScheme, .invalidHTTPMethod, .invalidHeader,
             .invalidWebSocketFrameSize, .bodyAlreadyConsumed, .concurrentBodyRead,
             .concurrentWebSocketReceive:
            return RealtimeFailure(.unknown)
        }
    }

    // MARK: - Description

    /// Fixed text per cause. It names the provider and may include the numeric
    /// HTTP status, and never contains provider text, URLs, or credentials.
    package var errorDescription: String? {
        let name = providerName ?? Self.defaultProviderName
        let possessive = providerName.map { "\($0)'s" } ?? "\(Self.defaultProviderName)'s"
        switch cause {
        case .quota:
            return "\(name) reports that the quota or billing limit has been reached. Check the plan and billing details."
        case .rateLimited:
            return "\(name) is receiving too many requests. Wait a moment and try again."
        case .authRejected:
            return "\(name) rejected the API key. Update it with zen --setup."
        case .accessDenied:
            return "\(name) denied access. Check the permissions of the API key."
        case .modelUnavailable:
            return "\(name) does not offer this live model to the API key. Choose another model."
        case .serverError:
            return "\(name) reported a server error. Try again shortly."
        case .httpRejected:
            if let httpStatus {
                return "\(name) rejected the connection (HTTP \(httpStatus))."
            }
            return "\(name) rejected the connection."
        case .providerError:
            return "\(name) rejected the request."
        case .offline:
            return "\(name) cannot be reached: there is no internet connection."
        case .network:
            return "\(name) cannot be reached. Check the network connection."
        case .timeout:
            return "\(name) is not responding. Try again shortly."
        case .sessionExpired:
            return "\(possessive) live session reached its maximum duration."
        case .webSocketClosed:
            return "\(name) closed the connection."
        case .invalidEvent:
            return "\(name) sent an invalid response."
        case .overflow:
            return "\(possessive) live session stopped because the buffer limit was reached."
        case .disconnected:
            return "\(possessive) live connection was interrupted."
        case .unknown:
            return "\(possessive) live connection failed for an unknown reason."
        }
    }

    private static let defaultProviderName = "The live model provider"
}
