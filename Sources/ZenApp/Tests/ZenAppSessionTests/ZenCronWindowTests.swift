//
//  ZenCronWindowTests.swift
//  ZenAppSessionTests
//
//  `/cron` in a window over a scripted backend: its place among the commands,
//  and the usage a malformed line answers. The app's command runs on the
//  user's crontab, so these tests only run lines that are refused before the
//  crontab is read; the crontab work itself is tested on stand-ins in
//  ZenCODECoreTests (ChannelCronCommandTests).
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

@MainActor
@Suite
struct ZenCronWindowTests {
    @Test("/cron follows /review, as in the terminal, and every agent sees it")
    func cronIsPlacedAndVisible() throws {
        let commands = ZenAppCommands.descriptors.map(\.command)
        let review = try #require(commands.firstIndex(of: "/review"))
        #expect(commands[review + 1] == "/cron")
        #expect(Array(commands.suffix(3)) == ["/telegram", "/voice", "/exit"])
        #expect(ZenAppCommands.cron == ChannelCronCommand.descriptor)
        #expect(ZenAppCommands.registry.descriptor(forLine: "/cron list") == ZenAppCommands.cron)
        #expect(ZenAppCommands.visibleDescriptors(in: []).contains(ZenAppCommands.cron))
        #expect(!ZenAppCommands.registry.isAvailableDuringGeneration("/cron list"))
    }

    @Test("A malformed /cron answers the terminal's usage in the window")
    func aMalformedCronAnswersTheUsage() async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            // Neither line reads the crontab: an unknown subcommand, and a
            // schedule of four fields.
            for line in ["/cron frobnicate", "/cron add 0 9 * *"] {
                window.draft = line
                window.submitDraft()
                #expect(await window.waitUntilIdle())
            }

            #expect(await eventually {
                window.transcript.filter { item in
                    if case .local(let text, true) = item.content { return text.hasPrefix("Usage: /cron [list] | add ") }
                    return false
                }.count == 2
            })
            #expect(!window.transcript.contains { item in
                if case let .local(text, _) = item.content { return text.contains("not available in the app") }
                return false
            })
            #expect(await backend.prompts.isEmpty)
        }
    }

    // MARK: - Helpers

    /// Polls `condition` on the main actor until it holds or the deadline.
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + zenTestDeadline
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace, named by a UUID.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-cron-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The support directory is task-local: everything below runs in this
        // task and the tasks it creates.
        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            try await Self.compose(workspace: workspace, body: body)
        }
    }

    private static func compose(
        workspace: URL,
        body: @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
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
            featureRuntime: nil,
            userHomeDirectoryURL: nil,
            backendFactory: { _, _ in backend },
            openExternal: { _ in }
        )
        do {
            try await body(runtime, backend, workspace)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
