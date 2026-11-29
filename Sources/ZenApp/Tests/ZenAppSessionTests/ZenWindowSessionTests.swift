//
//  ZenWindowSessionTests.swift
//  ZenAppSessionTests
//
//  The composition of the app over a scripted backend: a runtime, a window,
//  commands, prompts, the queue, a cancel, the sub-agent overview, hidden
//  prompts, the task graph, the artifacts sidebar, the sub-agent tabs, and the
//  close.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

@MainActor
@Suite
struct ZenWindowSessionTests {






    @Test("A new session is a new incarnation: the transcript starts over")
    func newSessionReplacesTheIncarnation() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            let firstEpoch = window.current.epoch
            window.draft = "Hello"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            #expect(await eventually { window.sessionTitle == "Hello" })

            window.startNewSession()
            #expect(await window.waitUntilIdle())
            #expect(await eventually { window.current.epoch != firstEpoch && window.snapshot?.epoch == window.current.epoch })
            #expect(await eventually { window.transcript.contains { $0.content == .notice(.sessionStarted) } })
            #expect(!window.transcript.contains {
                $0.content == .userPrompt(text: "Hello", attachments: [], origin: .app)
            })
            #expect(window.current.sessionID.hasPrefix("\(ChatSlotDescriptor.defaultSessionIDPrefix)-"))
            await runtime.shutdown()
        }
    }





    @Test("Shutdown fences every window before it cancels their work, closes them at once, and runs once")
    func shutdownClosesEveryWindow() async throws {
        try await withRuntime { runtime, backend, workspace in
            let first = try await runtime.openWindow(workspace: workspace)
            let second = try await runtime.openWindow(workspace: workspace)
            await backend.hold()
            first.draft = "Long"
            first.submitDraft()
            await backend.waitUntilHeld()
            first.draft = "Queued"
            first.submitDraft()
            let transcript = first.transcript

            await runtime.shutdown()
            // Each window's runner shut its backend down, fencing the turns,
            // before the window's line, and its held turn, was cancelled.
            let events = backend.lifecycle.events
            #expect(events.filter { $0 == .backendShutDown }.count == 2)
            #expect(events.filter { $0 == .heldTurnCancelled }.count == 1)
            #expect(events.last == .heldTurnCancelled)
            #expect(first.isClosed)
            #expect(second.isClosed)
            #expect(!first.isBusy)
            #expect(first.queuedLines.isEmpty)
            #expect(await first.waitUntilIdle())
            #expect(runtime.windows.isEmpty)
            #expect(await runtime.sessionHost.isShutDown)
            await backend.release()
            await waitUntil("the held turn ended") { await !backend.isHolding }
            try await Task.sleep(for: .milliseconds(100))
            #expect(first.transcript == transcript)
            #expect(await backend.prompts == ["Long"])
            await runtime.shutdown()
            await #expect(throws: ChatSessionHostError.shutDown) {
                _ = try await runtime.openWindow(workspace: workspace)
            }
        }
    }

    // MARK: - Helpers

    /// Sets the language a lock decides, so the test does not depend on the
    /// machine's language.
    @ChatSessionActor
    private static func fixLanguage(of hooks: ZenWindowHooks, to name: String) {
        hooks.languageNameResolver = { name }
    }

    /// A running sub-agent of the root session `root`.
    private static func subAgent(_ id: String, root: String) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: id,
            rootSessionID: root,
            name: "Worker \(id)",
            status: .running,
            pending: true,
            latestOutput: nil,
            latestError: nil,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    /// Polls `condition` on the main actor until it holds or 10 s pass.
    func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + zenTestDeadline
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace.
    func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        try await withRuntime(models: Self.defaultModels, body)
    }

    /// The hosted model of the ordinary fixture.
    static let defaultModels = [
        AgentSettingsModelManifest(
            id: "zen-app-model",
            kind: .remoteAPI,
            modelID: "local/zen-app-model"
        ),
    ]

    /// ``withRuntime(_:)`` with the hosted `models`, the first one the launch
    /// model.
    func withRuntime(
        models: [AgentSettingsModelManifest],
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-session-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The support directory is task-local: everything below runs in this
        // task and the tasks it creates.
        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            try await Self.compose(workspace: workspace, models: models, body: body)
        }
    }

    private static func compose(
        workspace: URL,
        models: [AgentSettingsModelManifest],
        body: @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let configuration = try AgentConfiguration(
            hostedModelID: models[0].id,
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: models,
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
