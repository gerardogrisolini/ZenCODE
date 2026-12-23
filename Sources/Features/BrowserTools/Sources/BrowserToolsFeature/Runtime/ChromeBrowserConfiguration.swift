//
//  ChromeBrowserConfiguration.swift
//  BrowserToolsFeature
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import FeatureKit
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Configuration

/// Process-level Browser configuration. It is intentionally resolved from the
/// feature context rather than exposing security switches as model-controlled
/// tool arguments.
struct ChromeBrowserConfiguration: Sendable {
    let portOverride: Int?
    let profileDirectory: URL
    let environment: [String: String]
    let launchesHeadless: Bool
    let allowsUnsandboxedRoot: Bool

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        profileDirectory: URL? = nil,
        portOverride: Int? = nil
    ) {
        self.environment = environment
        self.portOverride = portOverride ?? Self.positivePort(environment["ZENCODE_BROWSER_CDP_PORT"])
        self.profileDirectory = profileDirectory ?? Self.defaultProfileDirectory(environment: environment)
        self.launchesHeadless = Self.enabled(environment["ZENCODE_BROWSER_HEADLESS"])
        self.allowsUnsandboxedRoot = Self.enabled(environment["ZENCODE_BROWSER_ALLOW_UNSANDBOXED_ROOT"])
    }

    private static func positivePort(_ rawValue: String?) -> Int? {
        guard let rawValue,
              let port = Int(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65_535).contains(port)
        else {
            return nil
        }
        return port
    }

    private static func enabled(_ rawValue: String?) -> Bool {
        ["1", "true", "yes", "on"].contains(rawValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func defaultProfileDirectory(environment: [String: String]) -> URL {
        FeatureSupportDirectory.url(environment: environment).appendingPathComponent("browser", isDirectory: true)
    }
}

// MARK: - Tab info

/// Metadata for a page target exposed by Chrome's `/json/list` and `/json/new` endpoints.
struct CDPTabInfo: Sendable, Equatable {
    let id: String
    let title: String
    let url: String
    let webSocketDebuggerURL: URL
}

struct CDPVersionInfo: Decodable {
    let webSocketDebuggerURL: String

    enum CodingKeys: String, CodingKey {
        case webSocketDebuggerURL = "webSocketDebuggerUrl"
    }
}

struct CDPHTTPPageInfo: Decodable {
    let id: String
    let type: String
    let title: String?
    let url: String?
    let webSocketDebuggerURL: String?

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case title
        case url
        case webSocketDebuggerURL = "webSocketDebuggerUrl"
    }

    func tabInfo(expectedPort: Int) throws -> CDPTabInfo {
        guard let webSocketDebuggerURL,
              let webSocketURL = URL(string: webSocketDebuggerURL),
              ChromeBrowserManager.isTrustedDebuggerURL(webSocketURL, expectedPort: expectedPort)
        else {
            throw ChromeBrowserError.invalidTabResponse("Missing or untrusted webSocketDebuggerUrl")
        }
        return CDPTabInfo(
            id: id,
            title: ChromeBrowserManager.unescapedTargetTitle(title ?? ""),
            url: url ?? "",
            webSocketDebuggerURL: webSocketURL
        )
    }
}
