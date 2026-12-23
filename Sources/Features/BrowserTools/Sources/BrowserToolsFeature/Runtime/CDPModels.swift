//
//  CDPModels.swift
//  BrowserTools
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Errors

enum CDPError: LocalizedError {
    case notConnected
    case commandFailed(String)
    case javaScriptError(String)
    case invalidResponse(String)
    case disconnected
    case navigateFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "CDP session is not connected"
        case let .commandFailed(message):
            "CDP command failed: \(message)"
        case let .javaScriptError(message):
            "JavaScript evaluation failed: \(message)"
        case let .invalidResponse(message):
            "Invalid CDP response: \(message)"
        case .disconnected:
            "CDP session disconnected"
        case let .navigateFailed(message):
            "Navigation failed: \(message)"
        }
    }
}

/// A protocol notification emitted by Chrome. Responses carry an `id`; events
/// do not, so they must be routed separately from pending command continuations.
/// The raw params JSON is stored as `Data` (Sendable) rather than
/// `[String: Any]` so the struct is naturally Sendable without `@unchecked`.
struct CDPEvent: Sendable {
    let method: String
    private let paramsData: Data
    let sessionID: String?

    init(method: String, paramsData: Data, sessionID: String?) {
        self.method = method
        self.paramsData = paramsData
        self.sessionID = sessionID
    }

    /// Parses the raw params JSON payload into a dictionary. Re-parses on each
    /// access, so callers that need multiple fields should store the result in
    /// a local variable.
    var params: [String: Any] {
        (try? JSONSerialization.jsonObject(with: paramsData) as? [String: Any]) ?? [:]
    }
}

/// Limits for a single CDP page session. They are host configuration, never
/// model-controlled tool arguments, so a page cannot stretch the Browser
/// process lifetime or memory budget through a prompt-injected call.
struct CDPSessionConfiguration: Sendable {
    let commandTimeoutNanoseconds: UInt64
    let maximumMessageSize: Int

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let timeoutSeconds = Self.positiveInt(
            environment["ZENCODE_BROWSER_CDP_COMMAND_TIMEOUT_SECONDS"],
            fallback: 30,
            range: 1...120
        )
        self.commandTimeoutNanoseconds = UInt64(timeoutSeconds) * 1_000_000_000
        self.maximumMessageSize = Self.positiveInt(
            environment["ZENCODE_BROWSER_CDP_MAX_MESSAGE_BYTES"],
            fallback: 8 * 1024 * 1024,
            range: 64 * 1024...32 * 1024 * 1024
        )
    }

    private static func positiveInt(_ rawValue: String?, fallback: Int, range: ClosedRange<Int>) -> Int {
        guard let rawValue,
              let value = Int(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              range.contains(value)
        else {
            return fallback
        }
        return value
    }
}
