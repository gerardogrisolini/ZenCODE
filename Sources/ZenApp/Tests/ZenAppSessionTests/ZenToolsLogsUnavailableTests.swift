//
//  ZenToolsLogsUnavailableTests.swift
//  ZenAppSessionTests
//
//  `/tools logs` in a window over a scripted backend: the shared `/tools`
//  leaves it to the channel, and the app does not offer it (the window shows
//  every tool call as a row), so it gets the answer to any channel command the
//  app does not offer. While a turn runs it is refused as `/tools` is.
//

import Foundation
import Testing
import ZenCODECore
@testable import ZenAppSession

@MainActor
@Suite
struct ZenToolsLogsUnavailableTests {
    private static let unavailableText = "`/tools logs` is not available in the app."

    @Test("At rest, /tools logs answers that it is not available, selects no tool, and runs no turn")
    func atRest() async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            window.draft = "/tools logs"
            window.submitDraft()
            #expect(window.draft.isEmpty)
            #expect(await window.waitUntilIdle())

            let contents = window.transcript.map(\.content)
            #expect(contents.contains(.commandLine("/tools logs")))
            #expect(contents.contains(.local(text: Self.unavailableText, isFailure: true)))
            // Read as a selection, `logs` would have failed as an unknown tool
            // (`TerminalToolSelectionError.unknownToken`), whatever else a
            // notice says.
            let texts = contents.compactMap { content -> String? in
                switch content {
                case let .notice(notice): ChatSessionNoticeText.text(for: notice)
                case let .local(text, _): text
                default: nil
                }
            }
            #expect(!texts.contains { $0.contains("Unknown tool or package") })
            #expect(await backend.prompts.isEmpty)
        }
    }

    @Test("While a turn runs, /tools logs is refused as /tools is, with no case of its own")
    func whileATurnRuns() async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            await backend.hold()
            window.draft = "Long"
            window.submitDraft()
            await backend.waitUntilHeld()
            #expect(window.isBusy)
            #expect(window.refusesNow("/tools logs"))
            #expect(window.refusesNow("/tools"))

            window.draft = "/tools logs"
            window.submitDraft()
            // Refused: the draft is kept, the refusal is the standard one.
            #expect(window.draft == "/tools logs")
            #expect(window.transcript.contains {
                $0.content == .local(
                    text: "ZenCODE: command '/tools' is unavailable while a prompt is running.",
                    isFailure: true
                )
            })
            #expect(!window.transcript.map(\.content).contains(.local(text: Self.unavailableText, isFailure: true)))
            #expect(window.queuedLines.isEmpty)
            #expect(window.isBusy)

            await backend.release()
            #expect(await window.waitUntilIdle())
            #expect(await backend.prompts == ["Long"])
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
    /// temporary support directory and workspace.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-tools-logs-\(UUID().uuidString)", isDirectory: true)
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
