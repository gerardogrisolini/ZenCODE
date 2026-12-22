//
//  BrowserResetStateTool.swift
//  BrowserToolsFeature
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import FeatureKit
import ToolCore
import Foundation

struct BrowserResetStateTool: FeatureTool {
    struct Input: Decodable, Sendable {
        let pageId: String?
        let page_id: String?
        let id: String?
        let scope: String?

        var resolvedPageID: String? {
            BrowserPageInput.resolve(pageID: pageId, pageIDSnakeCase: page_id, id: id)
        }
    }

    static let name = "browser.reset_state"
    static let description = "Resets Browser state for the current page's validated origin by default. Set scope to profile only for a destructive reset that also affects other managed Browser pages; Browser never deletes the profile directory."
    static let inputSchema = buildInputSchema(
        [
            .string("pageId", description: "pageId returned by browser.open or browser.pages."),
            .string("page_id", description: "Snake-case alias for pageId."),
            .string("scope", enumValues: ["origin", "profile"], description: "Defaults to origin. profile is destructive for other managed Browser pages."),
        ],
        required: ["pageId"]
    )

    func run(_ input: Input, context: FeatureContext) async throws -> BrowserResetStateOutput {
        guard let pageID = input.resolvedPageID else { throw BrowserToolsFeatureError.missingArgument("pageId") }
        let scope = try BrowserResetScope.resolve(input.scope)

        switch scope {
        case .origin:
            return try await resetOrigin(pageID: pageID, context: context)
        case .profile:
            return try await resetProfile(pageID: pageID, context: context)
        }
    }

    private func resetOrigin(pageID: String, context: FeatureContext) async throws -> BrowserResetStateOutput {
        try await BrowserToolsRunner.withPage(pageID: pageID, context: context) { session, tab in
            // A missing origin fails closed here. It is never converted into a
            // global/profile wipe merely because the default scope could not be
            // resolved.
            let origin = try await session.requiredBrowserStorageOrigin()
            try await session.clearBrowserStorage(for: origin)
            try session.snapshotStateStore.remove(pageID: tab.id)
            try await session.resetBrowserInstrumentation()
            try await session.reloadIgnoringCache()
            let page = (try? await session.pageMetadata(pageID: tab.id)) ?? BrowserPage(tab: tab)
            return BrowserResetStateOutput(
                page: page,
                scope: .origin,
                origin: origin,
                clearedOrigins: [origin],
                resetPageCount: 1,
                reloadedSelectedPage: true
            )
        }
    }

    private func resetProfile(pageID: String, context: FeatureContext) async throws -> BrowserResetStateOutput {
        let browser = ChromeBrowserManager(configuration: ChromeBrowserConfiguration(environment: context.environment))

        do {
            try await browser.ensureRunning()
            let selectedTab = try await browser.tab(id: pageID)
            let tabs = try await browser.listTabs()
            var pageStates: [BrowserProfileResetPageState] = []

            for tab in tabs {
                let state = try await BrowserToolsRunner.withTab(
                    tab,
                    context: context,
                    preparePage: false,
                    enforceNetworkPolicy: false
                ) { session, managedTab in
                    try await session.enablePageAndRuntime()
                    let origin = try await session.browserStorageOrigin()
                    try session.snapshotStateStore.remove(pageID: managedTab.id)
                    try await session.resetBrowserInstrumentation()
                    return BrowserProfileResetPageState(origin: origin)
                }
                pageStates.append(state)
            }

            let origins = Array(Set(pageStates.compactMap(\.origin))).sorted()
            try await BrowserToolsRunner.withTab(
                selectedTab,
                context: context,
                preparePage: false,
                validateCurrentDocument: false
            ) { session, _ in
                try await session.enablePageAndRuntime()
                try await session.clearBrowserProfileNetworkState()
                for origin in origins {
                    try await session.clearBrowserStorage(for: origin)
                }
                try await session.reloadIgnoringCache()
            }

            return BrowserResetStateOutput(
                page: BrowserPage(tab: selectedTab),
                scope: .profile,
                origin: nil,
                clearedOrigins: origins,
                resetPageCount: pageStates.count,
                reloadedSelectedPage: true
            )
        } catch let error as CDPError {
            throw BrowserToolsFeatureError.browserError(error.localizedDescription)
        } catch let error as ChromeBrowserError {
            throw BrowserToolsFeatureError.browserError(error.localizedDescription)
        }
    }
}

extension CDPSession {
    func enablePageAndRuntime() async throws {
        _ = try await send(method: "Page.enable")
        _ = try await send(method: "Runtime.enable")
    }

    /// Returns nil only for an unsupported/non-web current document. Transport
    /// and runtime failures still surface to callers rather than becoming a
    /// misleading profile-wide fallback.
    func browserStorageOrigin() async throws -> String? {
        let href = try await evalString("location.href || ''")
        return BrowserStorageOrigin.resolve(href)
    }

    func requiredBrowserStorageOrigin() async throws -> String {
        let href = try await evalString("location.href || ''")
        return try BrowserStorageOrigin.require(href)
    }

    func clearBrowserStorage(for origin: String) async throws {
        _ = try await send(
            method: "Storage.clearDataForOrigin",
            params: [
                "origin": origin,
                "storageTypes": BrowserResetStorage.storageTypes,
            ]
        )
    }

    func clearBrowserProfileNetworkState() async throws {
        _ = try await send(method: "Network.clearBrowserCache")
        _ = try await send(method: "Network.clearBrowserCookies")
    }

    /// State reset must affect the live document as well as on-disk storage;
    /// otherwise a SPA can continue exposing stale authenticated state from
    /// memory. The reload is fixed host behavior, not model-controlled CDP.
    func reloadIgnoringCache() async throws {
        _ = try await send(method: "Page.reload", params: ["ignoreCache": true])
        try await waitNavigatedReady()
    }

    func resetBrowserInstrumentation() async throws {
        _ = try await evalString(BrowserResetStorage.instrumentationResetScript)
    }
}

// MARK: - Shared input resolution

enum BrowserPageInput {
    static func resolve(pageID: String?, pageIDSnakeCase: String?, id: String? = nil) -> String? {
        pageID?.nilIfBlank ?? pageIDSnakeCase?.nilIfBlank ?? id?.nilIfBlank
    }
}

// MARK: - Semantic presentation

extension BrowserViewportTool {
    static var presentation: ToolPresentationDefinition {
        .standard(title: "Browser viewport", action: "Set", kind: .manage, targetKeyPaths: ["pageId", "page_id", "preset"])
    }
}

extension BrowserResetStateTool {
    static var presentation: ToolPresentationDefinition {
        .standard(title: "Browser state", action: "Reset", kind: .delete, targetKeyPaths: ["pageId", "page_id", "scope"])
    }
}

extension BrowserWaitTool {
    static var presentation: ToolPresentationDefinition {
        .standard(title: "Browser condition", action: "Wait", kind: .read, targetKeyPaths: ["condition", "value", "pageId", "page_id"])
    }
}

extension BrowserAssertTool {
    static var presentation: ToolPresentationDefinition {
        .standard(title: "Browser condition", action: "Assert", kind: .inspect, targetKeyPaths: ["condition", "value", "pageId", "page_id"])
    }
}
