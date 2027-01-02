//
//  LiveCallError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  The failures of a GPT-Live call, and the cleaning of the server's texts
//  that they show.
//

import Foundation
import ToolCore

/// A failure of a GPT-Live call: of its creation (``LiveCallSignaling``) or of
/// its control channel (``LiveCallSideband``).
///
/// A text that comes from the server went through ``LiveCallServerText``, so a
/// failure never holds a session description, a token, or a header, and its
/// description is safe to show or log.
package enum LiveCallError: Error, LocalizedError, Equatable, Sendable {
    /// HTTP 401: the sign-in expired, and renewing it did not help or was not
    /// possible. On the control channel the headers are the ones of the call, so
    /// a new call, which loads the credentials again, may still work.
    case signInExpired
    /// There are no usable credentials: no sign-in, or one that cannot be read.
    case signInUnavailable(message: String)
    /// HTTP 403: the plan does not include GPT-Live.
    case accessDenied(message: String?)
    /// HTTP 429: a usage or rate limit, with the time it ends when it is known.
    case limitReached(message: String)
    /// Any other HTTP status than a success.
    case http(status: Int, message: String?)
    /// The server accepted the call, but without a usable answer or call ID.
    case invalidAnswer
    case timeout
    case network
    /// The commands waiting to be sent reached their limit: this one was not
    /// queued. The control channel stays open.
    case queueFull
    /// The control channel is not open, or not any more.
    case channelClosed

    /// The failure of a connection, without the texts of the server.
    init(_ failure: RealtimeFailure) {
        switch failure.httpStatus {
        case 401:
            self = .signInExpired
        case 403:
            self = .accessDenied(message: nil)
        case 429:
            self = .limitReached(message: Self.limitReachedText)
        case let status?:
            self = .http(status: status, message: nil)
        case nil:
            self = failure.cause == .timeout ? .timeout : .network
        }
    }

    /// The failure of a call that the server refused with `status` and the body
    /// `output`.
    init(status: Int, output: String, headers: RemoteHTTPHeaders, serverText: LiveCallServerText) {
        let message = serverText.message(in: output)
        switch status {
        case 401:
            self = .signInExpired
        case 403:
            self = .accessDenied(message: message)
        case 429:
            // The helper puts the time the limit ends before the whole body: only
            // the message of the body is shown.
            let enriched = ChatGPTSubscriptionResponsesClient.enrichedLimitOutput(
                status: status,
                output: output,
                headers: headers
            )
            let resumption = output.isEmpty ? enriched : enriched.replacingOccurrences(of: output, with: "")
            let parts = [resumption.trimmingCharacters(in: .whitespacesAndNewlines), message ?? ""]
            self = .limitReached(
                message: parts.filter { !$0.isEmpty }.joined(separator: " ").nilIfBlank ?? Self.limitReachedText
            )
        default:
            self = .http(status: status, message: message)
        }
    }

    /// The HTTP status of a refusal.
    package var httpStatus: Int? {
        switch self {
        case .signInExpired: 401
        case .accessDenied: 403
        case .limitReached: 429
        case let .http(status, _): status
        case .signInUnavailable, .invalidAnswer, .timeout, .network, .queueFull, .channelClosed: nil
        }
    }

    /// Whether the server refused the content of the offer (HTTP 400, 415, or
    /// 422): one without video may be accepted.
    package var refusesOffer: Bool {
        [400, 415, 422].contains(httpStatus)
    }

    package var errorDescription: String? {
        switch self {
        case .signInExpired:
            return "The ChatGPT Subscription sign-in has expired. Sign in again with zen --setup."
        case let .signInUnavailable(message):
            return message
        case let .accessDenied(message):
            return Self.text("GPT-Live is not available with this ChatGPT plan (HTTP 403)", message)
        case let .limitReached(message):
            return message
        case let .http(status, message):
            return Self.text("The GPT-Live request failed with HTTP \(status)", message)
        case .invalidAnswer:
            return "GPT-Live returned an invalid answer."
        case .timeout:
            return "GPT-Live is not responding. Try again shortly."
        case .network:
            return "GPT-Live cannot be reached. Check the network connection."
        case .queueFull:
            return "Too many messages are waiting to be sent to GPT-Live."
        case .channelClosed:
            return "The GPT-Live call is not connected."
        }
    }

    private static let limitReachedText = "The ChatGPT Subscription limit has been reached. Try again later."

    private static func text(_ summary: String, _ message: String?) -> String {
        message.map { "\(summary): \($0)" } ?? "\(summary)."
    }
}

// MARK: - Server texts

/// Makes a text of the server safe to show: the server may repeat what it was
/// sent, and neither the headers nor the session descriptions may reach a
/// message or a log.
struct LiveCallServerText: Sendable {
    private static let maximumCharacters = 500

    // The matchers are classes: describing this value prints no secret.
    private let headerValues: ToolOutputSecretMatcher
    private let descriptionLines: ToolOutputSecretMatcher

    /// - Parameters:
    ///   - headers: The headers the server received.
    ///   - descriptions: The session descriptions (SDP) of the call.
    init(headers: [RemoteHTTPHeader], descriptions: [String]) {
        let values = headers.map(\.value)
        let tokens = values.compactMap { $0.split(separator: " ").last.map(String.init) }
        headerValues = ToolOutputSecretMatcher(secrets: Set(values + tokens))
        let lines = descriptions.flatMap { $0.split(whereSeparator: \.isNewline) }
        // A value may be quoted without its name, such as the one of `ice-pwd`.
        let attributes = lines.compactMap { line in
            line.firstIndex(of: ":").map { line[line.index(after: $0)...] }
        }
        descriptionLines = ToolOutputSecretMatcher(secrets: Set((lines + attributes).map(String.init)))
    }

    /// The error message of the response body `output`; `nil` without one, and
    /// for a web page.
    func message(in output: String) -> String? {
        let detail = RealtimeWireJSON.decodeValue(output)?.objectValue?["detail"]
        let message = detail?.stringValue ?? detail?.objectValue?["message"]?.stringValue
            ?? RemoteStreamTransport.responseErrorMessage(from: output)
        return message.flatMap { $0.contains("<html") || $0.hasPrefix("<") ? nil : cleaned($0) }
    }

    /// `text` without the values of the headers and anything that looks like a
    /// credential, cut to a readable length. A text that quotes a session
    /// description is left out whole.
    func cleaned(_ text: String) -> String? {
        guard descriptionLines.redact(text) == text else {
            return nil
        }
        return String(ZenSecretRedactor.redact(headerValues.redact(text)).prefix(Self.maximumCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank
    }
}
