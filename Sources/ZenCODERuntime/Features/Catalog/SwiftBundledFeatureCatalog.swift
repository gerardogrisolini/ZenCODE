//
//  SwiftBundledFeatureCatalog.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import Foundation
import ZenPackageMetadata

/// Runtime metadata and tool declarations for the optional feature packages
/// shipped in the ZenCODE source tree.
///
/// These are **not** executables distributed next to `zen`. Each entry is a
/// self-contained SwiftPM package under `sourceRelativePath` that the user can
/// install from source into `~/.zencode/features/<id>/`, where it behaves
/// exactly like a package created by the local feature Builder.
///
/// Distribution identity (`id`, `productName`, `sourceRelativePath`,
/// `isInstalledOnLinux`) stays in `ZenBundledFeatureCatalog`; only runtime
/// details such as descriptions, schemas, prefixes, aliases, and invocation
/// timeouts live here.
enum SwiftBundledFeatureCatalog {
    /// Optional feature packages that this catalog no longer ships because
    /// their tools are now built into the ZenCODE core, mapped to the core
    /// `/tools` group key that replaced them.
    ///
    /// This is the single list of retired feature ids. Feature discovery
    /// ignores a package installed under the user feature root with one of
    /// these ids, so it is never loaded, listed, or run, and its folder is
    /// left on disk untouched. Persisted `feature:<id>` and `<id>` tool
    /// selections stay readable as aliases of the replacing core group and
    /// are rewritten to its key only when agent profiles are saved.
    static let retiredFeatureCoreGroupKeys: [String: String] = [
        "search-tools": "search"
    ]

    static func isRetiredFeatureID(_ id: String) -> Bool {
        retiredFeatureCoreGroupKeys[id] != nil
    }

    /// Runtime definitions of the optional feature packages. The list is static
    /// metadata, so it is built once and shared by every caller.
    static func definitions() -> [SwiftFeatureRuntime.BundledFeatureDefinition] {
        cachedDefinitions
    }

    private static let cachedDefinitions: [SwiftFeatureRuntime.BundledFeatureDefinition] = makeDefinitions()

    // `feature.promote` inserts new entries before the closing
    // "        ]\n    }\n\n    private static func metadata" of this function,
    // so it must stay the last function before `metadata(for:)`.
    private static func makeDefinitions() -> [SwiftFeatureRuntime.BundledFeatureDefinition] {
        let web = metadata(for: "web-tools")
        let browser = metadata(for: "browser-tools")
        let git = metadata(for: "git-tools")
        let swift = metadata(for: "swift-tools")
        let jira = metadata(for: "jira-tools")
        let confluence = metadata(for: "confluence-tools")
        let xcode = metadata(for: "xcode-tools")
        let figma = metadata(for: "figma-tools")
        let macOS = metadata(for: "macos-tools")

        return [
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: web.id,
                executableName: web.productName,
                description: "Search the web and fetch pages, PDFs, and JSON as Markdown or text.",
                sourceRelativePath: web.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["web."],
                discoversToolsAtRuntime: true,
                invocationTimeoutSeconds: 180
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: browser.id,
                executableName: browser.productName,
                description: "Search Google and visit pages using a real Chrome browser.",
                sourceRelativePath: browser.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["browser."],
                discoversToolsAtRuntime: true,
                invocationTimeoutSeconds: 180
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: git.id,
                executableName: git.productName,
                description: "Run Git operations: status, diff, commit, branch, log, and more.",
                sourceRelativePath: git.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["git."],
                discoversToolsAtRuntime: true
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: swift.id,
                executableName: swift.productName,
                description: "Build, test, run, and inspect SwiftPM packages.",
                sourceRelativePath: swift.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["swift."],
                discoversToolsAtRuntime: true,
                invocationTimeoutSeconds: 3_660
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: jira.id,
                executableName: jira.productName,
                description: "Query and manage Jira issues and projects.",
                sourceRelativePath: jira.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["jira."],
                discoversToolsAtRuntime: true,
                invocationTimeoutSeconds: 660
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: confluence.id,
                executableName: confluence.productName,
                description: "Read Confluence Cloud documentation: spaces, search, pages, hierarchy, history, comments, and attachments.",
                sourceRelativePath: confluence.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["confluence."],
                discoversToolsAtRuntime: true,
                invocationTimeoutSeconds: 180
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: xcode.id,
                executableName: xcode.productName,
                description: "Build, test, preview, and inspect Xcode projects.",
                sourceRelativePath: xcode.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["xcode.", "Xcode"],
                toolNameAliases: [
                    "BuildProject",
                    "DocumentationSearch",
                    "ExecuteSnippet",
                    "GetBuildLog",
                    "GetTestList",
                    "RenderPreview",
                    "RunAllTests",
                    "RunSomeTests"
                ],
                discoversToolsAtRuntime: true,
                supportsPersistentSession: true,
                invocationTimeoutSeconds: 3_660
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: figma.id,
                executableName: figma.productName,
                description: "Inspect Figma files, frames, and design data.",
                sourceRelativePath: figma.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["figma."],
                discoversToolsAtRuntime: true,
                // Sign-in can wait up to 600 s for the user; stay under the
                // feature's own login timeout with headroom.
                invocationTimeoutSeconds: 660
            ),
            SwiftFeatureRuntime.BundledFeatureDefinition(
                id: macOS.id,
                executableName: macOS.productName,
                description: "Personal macOS apps, desktop control, and screen sharing with the model under macos.*.",
                sourceRelativePath: macOS.sourceRelativePath,
                tools: [],
                toolNamePrefixes: ["macos."],
                toolNameAliases: [],
                discoversToolsAtRuntime: true,
                supportsPersistentSession: true,
                invocationTimeoutSeconds: 180.0
            )
,
        SwiftFeatureRuntime.BundledFeatureDefinition(
            id: "github-tools",
            executableName: "github-tools",
            description: "Control GitHub through the REST API: pull requests, issues, Actions runs and logs, releases, and raw API calls.",
            sourceRelativePath: "Sources/Features/GithubTools",
            tools: [],
            toolNamePrefixes: ["github."],
            toolNameAliases: [],
            discoversToolsAtRuntime: true,
            supportsPersistentSession: false,
                        invocationTimeoutSeconds: 660.0
        ),
        SwiftFeatureRuntime.BundledFeatureDefinition(
            id: "gitlab-tools",
            executableName: "gitlab-tools",
            description: "Control GitLab (gitlab.com or self-managed) through the REST API v4 with a per-project login: merge requests, issues, pipelines and job logs, releases, and raw API calls.",
            sourceRelativePath: "Sources/Features/GitlabTools",
            tools: [],
            toolNamePrefixes: ["gitlab."],
            toolNameAliases: [],
            discoversToolsAtRuntime: true,
            supportsPersistentSession: false,
                        invocationTimeoutSeconds: 660.0
        ),
        SwiftFeatureRuntime.BundledFeatureDefinition(
            id: "debug-tools",
            executableName: "debug-tools",
            description: "Interactive debugging without Xcode on macOS and Linux through the Debug Adapter Protocol: lldb-dap, gdb, debugpy, dlv, js-debug, netcoredbg, or any custom DAP adapter.",
            sourceRelativePath: "Sources/Features/DebugTools",
            tools: [],
            toolNamePrefixes: ["debug."],
            toolNameAliases: [],
            discoversToolsAtRuntime: true,
            supportsPersistentSession: true,
                        invocationTimeoutSeconds: 180.0
        )        ]
    }

    private static func metadata(for id: String) -> ZenBundledFeatureMetadata {
        guard let feature = ZenBundledFeatureCatalog.feature(id: id) else {
            preconditionFailure("Missing bundled feature metadata for \(id).")
        }
        return feature
    }
}
