//
//  ZenFeatureWindowTests.swift
//  ZenAppSessionTests
//
//  `/feature` in a window over a scripted backend: its place among the
//  commands, the answer without the Builder agent, the Builder's prompt left
//  in the draft or run, and a confirmation asked in the window's menu. The
//  features live in a feature root named by a UUID.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

@MainActor
@Suite
struct ZenFeatureWindowTests {
    /// The answer to `/feature` without the Builder agent, the terminal's.
    private static let hiddenNotice = ZenTranscriptItem.Content.notice(
        .commandUnavailable(message: TerminalChat.renderFeatureCommandUnavailableForAgent())
    )

    @Test("/feature follows /tools, as in the terminal, and only the Builder sees it")
    func featureIsPlacedAndGated() throws {
        let commands = ZenAppCommands.descriptors.map(\.command)
        let tools = try #require(commands.firstIndex(of: "/tools"))
        #expect(commands[tools + 1] == "/feature")
        #expect(Array(commands.suffix(3)) == ["/telegram", "/voice", "/exit"])
        #expect(Set(commands).count == commands.count)
        for command in commands {
            #expect(ZenAppCommands.registry.descriptor(forLine: command)?.command == command)
        }
        #expect(ZenAppCommands.feature == ChannelFeatureCommand.descriptor)
        #expect(ZenAppCommands.visibleDescriptors(in: .builderAgent).contains(ZenAppCommands.feature))
        #expect(!ZenAppCommands.visibleDescriptors(in: []).contains(ZenAppCommands.feature))
    }

    @Test("Without the Builder agent a window answers /feature with the terminal's hint")
    func featureIsHiddenWithoutTheBuilder() async throws {
        try await withRuntime { runtime, backend, workspace, _ in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())
            #expect(!window.commandContext.contains(.builderAgent))

            window.draft = "/feature status"
            window.submitDraft()
            #expect(await window.waitUntilIdle())

            #expect(await eventually { window.transcript.contains { $0.content == Self.hiddenNotice } })
            #expect(await backend.prompts.isEmpty)
        }
    }

    @Test("With the Builder, /feature edit leaves the Builder's prompt in the draft, and runs it with requirements")
    func editLeavesThePromptInTheDraftOrRunsIt() async throws {
        try await withRuntime { runtime, backend, workspace, features in
            try await Self.scaffold("edit-fixture", in: features)
            let window = try await runtime.openWindow(workspace: workspace)
            try await selectBuilder(in: window)

            window.draft = "/feature edit edit-fixture"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            #expect(window.draft.hasPrefix("Modify the Swift feature `edit-fixture`."))
            #expect(window.draft.hasSuffix("Goal / requirements:"))
            #expect(await backend.prompts.isEmpty)

            window.draft = "/feature edit edit-fixture Add a --verbose flag"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            let prompts = await backend.prompts
            #expect(prompts.count == 1)
            let prompt = try #require(prompts.last)
            #expect(prompt.hasPrefix("Modify the Swift feature `edit-fixture`."))
            #expect(prompt.hasSuffix("Goal / requirements:\nAdd a --verbose flag"))
            // Run as a prompt the operator typed, as the terminal runs it.
            #expect(await eventually {
                window.transcript.contains { $0.content == .userPrompt(text: prompt, attachments: [], origin: .app) }
            })
            #expect(window.draft.isEmpty)
        }
    }

    @Test("/feature delete asks in the window's menu, and No keeps the feature")
    func deleteAsksInTheWindowsMenu() async throws {
        try await withRuntime { runtime, _, workspace, features in
            try await Self.scaffold("delete-fixture", in: features)
            let window = try await runtime.openWindow(workspace: workspace)
            try await selectBuilder(in: window)

            window.draft = "/feature delete delete-fixture"
            window.submitDraft()
            let request = try #require(await Self.pendingRequest(of: window))
            guard case let .chooseOne(title, items, selectedID) = request.kind else {
                Issue.record("the deletion should ask with a menu, not \(request.kind)")
                return
            }
            #expect(title == "Delete generated feature 'delete-fixture' permanently?")
            #expect(items.map(\.id) == ["yes", "no"])
            #expect(selectedID == "no")

            window.answer(request.id, with: .choice("no"))
            #expect(await window.waitUntilIdle())
            #expect(await eventually {
                window.transcript.contains { $0.content == .local(text: "Feature deletion cancelled.", isFailure: false) }
            })
            #expect(FileManager.default.fileExists(
                atPath: features.root.appendingPathComponent("delete-fixture", isDirectory: true).path
            ))
        }
    }

    // MARK: - Helpers

    /// The feature runtime of the app and the root it scaffolds into.
    struct Features: Sendable {
        let runtime: SwiftFeatureRuntime
        let root: URL
    }

    /// Scaffolds `id`, a disabled draft, as the Builder's `feature.scaffold`.
    private static func scaffold(_ id: String, in features: Features) async throws {
        let arguments = ["id": id, "toolName": "\(id.replacingOccurrences(of: "-", with: "_")).run"]
        _ = try await features.runtime.executeManagementTool(toolCall: DirectAgentToolCall(
            id: "scaffold-\(UUID().uuidString)",
            name: "feature.scaffold",
            argumentsObject: arguments,
            argumentsJSON: String(
                data: try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]),
                encoding: .utf8
            ) ?? "{}"
        ))
    }

    /// Selects the Builder agent in `window`, as `/agents builder` typed.
    private func selectBuilder(in window: ZenWindowSession) async throws {
        #expect(await eventually { window.snapshot != nil })
        #expect(await window.waitUntilIdle())
        window.draft = "/agents builder"
        window.submitDraft()
        #expect(await window.waitUntilIdle())
        #expect(await eventually { window.commandContext.contains(.builderAgent) })
    }

    /// The request `window` shows, once it shows one; `nil` after the deadline.
    private static func pendingRequest(of window: ZenWindowSession) async -> ChatPendingRequest? {
        let deadline = ContinuousClock.now + zenTestDeadline
        while ContinuousClock.now < deadline {
            if let request = window.pendingRequest { return request }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return window.pendingRequest
    }

    /// Polls `condition` on the main actor until it holds or the deadline.
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + zenTestDeadline
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A runtime over the scripted backend, a hosted configuration with the
    /// recommended agents, a feature runtime over a feature root, and a
    /// temporary support directory and workspace, all named by a UUID.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL, Features) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-feature-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let featureRoot = root.appendingPathComponent("features", isDirectory: true)
        for directory in [support, workspace, featureRoot] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        // The support directory is task-local: everything below runs in this
        // task and the tasks it creates.
        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            let features = Features(
                runtime: SwiftFeatureRuntime(featureSearchRoots: [featureRoot]),
                root: featureRoot
            )
            try await Self.compose(workspace: workspace, features: features, body: body)
        }
    }

    private static func compose(
        workspace: URL,
        features: Features,
        body: @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL, Features) async throws -> Void
    ) async throws {
        let configuration = try AgentConfiguration(
            hostedModelID: "zen-app-model",
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [
                AgentSettingsModelManifest(
                    id: "zen-app-model",
                    kind: .remoteAPI,
                    modelID: "local/zen-app-model"
                ),
            ],
            workingDirectory: workspace,
            appMode: true
        )
        let backend = ZenScriptedBackend()
        let runtime = await ZenAppRuntime(
            configuration: configuration,
            featureRuntime: features.runtime,
            userHomeDirectoryURL: nil,
            backendFactory: { _, _ in backend },
            openExternal: { _ in }
        )
        do {
            try await body(runtime, backend, workspace, features)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
