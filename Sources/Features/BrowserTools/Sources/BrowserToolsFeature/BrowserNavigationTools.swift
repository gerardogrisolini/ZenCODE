//
//  BrowserNavigationTools.swift
//  BrowserToolsFeature
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import FeatureKit
import ToolCore
import Foundation

// MARK: - Errors

enum BrowserToolsFeatureError: LocalizedError {
    case missingArgument(String)
    case browserError(String)

    var errorDescription: String? {
        switch self {
        case let .missingArgument(argument):
            "Missing required argument: \(argument)"
        case let .browserError(message):
            message
        }
    }
}

// MARK: - browser.google_search

/// Searches Google using a real Chrome browser and returns the visible results
/// as markdown.
struct BrowserGoogleSearchTool: FeatureTool {
    struct Input: Decodable, Sendable {
        let query: String?
    }

    static let name = "browser.google_search"
    static let description = """
    Searches Google using a real Chrome browser and returns visible links \
    plus a text snapshot as markdown. A visible Chrome window is launched on \
    first use.
    """
    static let inputSchema = buildInputSchema([.string("query", description: "Google search query.")], required: ["query"])

    func run(_ input: Input, context: FeatureContext) async throws -> String {
        guard let query = input.query?.nilIfBlank else { throw BrowserToolsFeatureError.missingArgument("query") }

        var components = URLComponents(string: "https://www.google.com/search")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let googleURL = components.url?.absoluteString else {
            throw BrowserToolsFeatureError.browserError("Unable to build Google search URL")
        }

        return try await BrowserToolsRunner.runInEphemeralTab(url: googleURL, context: context) { session in
            // This is deliberately limited to the Google-owned search flow.
            // Page-reading tools never click generic “agree” controls on an
            // arbitrary website.
            try await session.clickGoogleConsentIfNeeded()
            return try await session.extractSearchResults()
        }
    }
}

// MARK: - browser.visit_page

/// Visits a page in a real Chrome browser, waits for dynamic content to load,
/// and returns the rendered content as markdown.
struct BrowserVisitPageTool: FeatureTool {
    struct Input: Decodable, Sendable {
        let url: String?
    }

    static let name = "browser.visit_page"
    static let description = """
    Visits an http or https page in a real Chrome browser, scrolls to load \
    dynamic content, and returns rendered content as markdown. The Browser \
    feature blocks restricted private-network destinations unless its host-side \
    policy explicitly permits them.
    """
    static let inputSchema = buildInputSchema([.string("url", description: "HTTP or HTTPS URL to visit.")], required: ["url"])

    func run(_ input: Input, context: FeatureContext) async throws -> String {
        guard let rawURL = input.url?.nilIfBlank else { throw BrowserToolsFeatureError.missingArgument("url") }
        let url = try BrowserURLPolicy(environment: context.environment).validate(rawURL)

        return try await BrowserToolsRunner.runInEphemeralTab(url: url.absoluteString, context: context) { session in
            try await session.scrollDynamicPage()
            return try await session.extractPageContent()
        }
    }
}

// MARK: - Persistent page tools

struct BrowserOpenTool: FeatureTool {
    struct Input: Decodable, Sendable {
        let url: String?
    }

    static let name = "browser.open"
    static let description = """
    Opens a persistent Browser page and returns its pageId. Reuse pageId with \
    browser.goto, browser.read, and later Browser actions. Supply an HTTP or \
    HTTPS URL to navigate immediately, or omit url for a blank page.
    """
    static let inputSchema = buildInputSchema([
        .string("url", description: "Optional HTTP or HTTPS URL to open.")
    ])

    func run(_ input: Input, context: FeatureContext) async throws -> BrowserPage {
        let requestedURL = try input.url?.nilIfBlank.map {
            try BrowserURLPolicy(environment: context.environment).validate($0)
        }
        let browser = ChromeBrowserManager(configuration: ChromeBrowserConfiguration(environment: context.environment))
        do {
            try await browser.ensureRunning()
            let tab = try await browser.createTab()
            do {
                let allowsLoopback = requestedURL.map {
                    BrowserURLPolicy(environment: context.environment).isLoopbackURL($0.absoluteString)
                } ?? false
                // When a URL is requested the blank page is left immediately,
                // so waiting for its readiness first would only add latency.
                return try await BrowserToolsRunner.withTab(
                    tab,
                    context: context,
                    waitForReady: requestedURL == nil,
                    allowsLoopback: allowsLoopback
                ) { session, resolvedTab in
                    if let url = requestedURL {
                        try await session.navigate(to: url.absoluteString)
                    }
                    return try await session.pageMetadata(pageID: resolvedTab.id)
                }
            } catch {
                // A page becomes persistent only after successful setup. Do
                // not leave a partially initialized target behind on failures
                // or task cancellation.
                await BrowserToolsRunner.closeTabAfterOperation(browser, id: tab.id)
                throw error
            }
        } catch let error as CDPError {
            throw BrowserToolsFeatureError.browserError(error.localizedDescription)
        } catch let error as ChromeBrowserError {
            throw BrowserToolsFeatureError.browserError(error.localizedDescription)
        }
    }
}
