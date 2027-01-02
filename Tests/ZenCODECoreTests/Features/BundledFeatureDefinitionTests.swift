//
//  BundledFeatureDefinitionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
@testable import ZenCODERuntime
import ToolCore
import Testing

/// The runtime definition of every bundled feature, field by field.
///
/// The definitions are decoded from the generated catalog. Their values end up
/// in installed `feature.json` files, in `/tools` and in the invocation
/// timeouts, so a change here must be a deliberate one.
@Suite
struct BundledFeatureDefinitionTests {
    @Test
    func definitionsMatchTheExpectedValues() {
        let definitions = SwiftFeatureRuntime.bundledFeatureDefinitions().map(DefinitionValues.init)
        #expect(definitions.map(\.id).sorted() == Self.expected.map(\.id).sorted())
        for expected in Self.expected {
            #expect(definitions.filter { $0.id == expected.id } == [expected])
        }
    }

    @Test
    func noBundledDefinitionIsCoreOrDeclaresStaticTools() {
        for definition in SwiftFeatureRuntime.bundledFeatureDefinitions() {
            #expect(!definition.isCore)
            #expect(definition.tools.isEmpty)
        }
    }

    private struct DefinitionValues: Equatable {
        var id: String
        var executableName: String
        var description: String?
        var sourceRelativePath: String?
        var toolNamePrefixes: [String]
        var toolNameAliases: [String] = []
        var discoversToolsAtRuntime = true
        var supportsPersistentSession = false
        var invocationTimeoutSeconds: TimeInterval?

        init(
            id: String,
            executableName: String,
            description: String,
            sourceRelativePath: String,
            toolNamePrefixes: [String],
            toolNameAliases: [String] = [],
            supportsPersistentSession: Bool = false,
            invocationTimeoutSeconds: TimeInterval?
        ) {
            self.id = id
            self.executableName = executableName
            self.description = description
            self.sourceRelativePath = sourceRelativePath
            self.toolNamePrefixes = toolNamePrefixes
            self.toolNameAliases = toolNameAliases
            self.supportsPersistentSession = supportsPersistentSession
            self.invocationTimeoutSeconds = invocationTimeoutSeconds
        }

        init(_ definition: SwiftFeatureRuntime.BundledFeatureDefinition) {
            id = definition.id
            executableName = definition.executableName
            description = definition.description
            sourceRelativePath = definition.sourceRelativePath
            toolNamePrefixes = definition.toolNamePrefixes
            toolNameAliases = definition.toolNameAliases
            discoversToolsAtRuntime = definition.discoversToolsAtRuntime
            supportsPersistentSession = definition.supportsPersistentSession
            invocationTimeoutSeconds = definition.invocationTimeoutSeconds
        }
    }

    private static let expected: [DefinitionValues] = [
        DefinitionValues(
            id: "web-tools",
            executableName: "web-tools-feature",
            description: "Search the web and fetch pages, PDFs, and JSON as Markdown or text.",
            sourceRelativePath: "Sources/Features/WebTools",
            toolNamePrefixes: ["web."],
            invocationTimeoutSeconds: 180
        ),
        DefinitionValues(
            id: "browser-tools",
            executableName: "browser-tools-feature",
            description: "Search Google and visit pages using a real Chrome browser.",
            sourceRelativePath: "Sources/Features/BrowserTools",
            toolNamePrefixes: ["browser."],
            invocationTimeoutSeconds: 180
        ),
        DefinitionValues(
            id: "git-tools",
            executableName: "git-tools-feature",
            description: "Read a Git repository: status, diff, log, show, and blame.",
            sourceRelativePath: "Sources/Features/GitTools",
            toolNamePrefixes: ["git."],
            invocationTimeoutSeconds: nil
        ),
        DefinitionValues(
            id: "swift-tools",
            executableName: "swift-tools-feature",
            description: "Build, test, run, and inspect SwiftPM packages.",
            sourceRelativePath: "Sources/Features/SwiftTools",
            toolNamePrefixes: ["swift."],
            invocationTimeoutSeconds: 3_660
        ),
        DefinitionValues(
            id: "jira-tools",
            executableName: "jira-tools-feature",
            description: "Query and manage Jira issues and projects.",
            sourceRelativePath: "Sources/Features/JiraTools",
            toolNamePrefixes: ["jira."],
            invocationTimeoutSeconds: 660
        ),
        DefinitionValues(
            id: "confluence-tools",
            executableName: "confluence-tools-feature",
            description: "Read Confluence Cloud documentation: spaces, search, pages, hierarchy, history, comments, and attachments.",
            sourceRelativePath: "Sources/Features/ConfluenceTools",
            toolNamePrefixes: ["confluence."],
            invocationTimeoutSeconds: 180
        ),
        DefinitionValues(
            id: "xcode-tools",
            executableName: "xcode-tools-feature",
            description: "Build, test, preview, and inspect Xcode projects.",
            sourceRelativePath: "Sources/Features/XcodeTools",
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
            supportsPersistentSession: true,
            invocationTimeoutSeconds: 3_660
        ),
        DefinitionValues(
            id: "figma-tools",
            executableName: "figma-tools-feature",
            description: "Inspect Figma files, frames, and design data.",
            sourceRelativePath: "Sources/Features/FigmaTools",
            toolNamePrefixes: ["figma."],
            invocationTimeoutSeconds: 660
        ),
        DefinitionValues(
            id: "macos-tools",
            executableName: "macos-tools-feature",
            description: "Personal macOS apps, desktop control, screen sharing with the model, and drawing on the screen under macos.*.",
            sourceRelativePath: "Sources/Features/MacosTools",
            toolNamePrefixes: ["macos."],
            supportsPersistentSession: true,
            invocationTimeoutSeconds: 180
        ),
        DefinitionValues(
            id: "gpt-live-tools",
            executableName: "gpt-live-tools",
            description: "WebRTC audio and screen video of a GPT-Live call for the /live command. It adds no tools for the model.",
            sourceRelativePath: "Sources/Features/GPTLiveTools",
            toolNamePrefixes: [],
            invocationTimeoutSeconds: nil
        ),
        DefinitionValues(
            id: "github-tools",
            executableName: "github-tools",
            description: "Control GitHub through the REST API: pull requests, issues, Actions runs and logs, releases, and raw API calls.",
            sourceRelativePath: "Sources/Features/GithubTools",
            toolNamePrefixes: ["github."],
            invocationTimeoutSeconds: 660
        ),
        DefinitionValues(
            id: "gitlab-tools",
            executableName: "gitlab-tools",
            description: "Control GitLab (gitlab.com or self-managed) through the REST API v4 with a per-project login: merge requests, issues, pipelines and job logs, releases, and raw API calls.",
            sourceRelativePath: "Sources/Features/GitlabTools",
            toolNamePrefixes: ["gitlab."],
            invocationTimeoutSeconds: 660
        ),
        DefinitionValues(
            id: "debug-tools",
            executableName: "debug-tools",
            description: "Interactive debugging without Xcode on macOS and Linux through the Debug Adapter Protocol: lldb-dap, gdb, debugpy, dlv, js-debug, netcoredbg, or any custom DAP adapter.",
            sourceRelativePath: "Sources/Features/DebugTools",
            toolNamePrefixes: ["debug."],
            supportsPersistentSession: true,
            invocationTimeoutSeconds: 180
        )
    ]
}
