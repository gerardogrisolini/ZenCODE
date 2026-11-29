//
//  ZenSavedSessionFirstLoadTests.swift
//  ZenAppSessionTests
//
//  The first load of a saved session from the sidebar in a window that just
//  opened: the saved session already exists on disk, written by an earlier
//  run, and the load replaces the window's initial incarnation. While it
//  loads, the window shows the loading indicator in place of the
//  conversation (`loadingSavedSessionName`), with the step the load is at
//  (`loadingSavedSessionStep`).
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

@MainActor
@Suite
struct ZenSavedSessionFirstLoadTests {

    // MARK: - The loading indicator


    @Test("While the first load waits for the model preload, the window shows the loading indicator, at the model step, over an empty transcript")
    func firstLoadShowsTheIndicatorUntilThePreloadEnds() async throws {
        try await withSupport { workspace in
            let name = try await Self.saveSessionInEarlierRun(workspace: workspace, prompt: "Hello")

            try await Self.withRuntime(workspace: workspace) { runtime, backend in
                let window = try await runtime.openWindow(workspace: workspace)
                #expect(await eventually { window.snapshot != nil })
                let gate = ZenGate()
                await backend.holdPreloads(at: gate)
                let initialEpoch = window.current.epoch

                window.loadSavedSession(named: name)
                #expect(await waitUntil("the first load preloads the model") { await gate.reached })
                // The slot already runs the new incarnation; its log is still empty.
                #expect(await eventually { window.current.epoch != initialEpoch && window.epoch == window.current.epoch })
                #expect(window.transcript.isEmpty)
                #expect(window.loadingSavedSessionName == name)
                #expect(await eventually { window.loadingSavedSessionStep == .restoring })
                #expect(window.isBusy)

                await gate.open()
                #expect(await window.waitUntilIdle())
                #expect(await eventually {
                    Self.showsRestored(window, prompt: "Hello", name: name) && window.loadingSavedSessionName == nil
                })
                #expect(window.loadingSavedSessionStep == nil)
                await window.close()
            }
        }
    }



    @Test("A first load whose preload fails clears the indicator and shows the failure; a second load restores the rows")
    func firstLoadWithAFailedPreload() async throws {
        try await withSupport { workspace in
            let name = try await Self.saveSessionInEarlierRun(workspace: workspace, prompt: "Hello")

            try await Self.withRuntime(workspace: workspace) { runtime, backend in
                let window = try await runtime.openWindow(workspace: workspace)
                #expect(await eventually { window.snapshot != nil })
                await backend.failNextPreloads(1)
                let initialEpoch = window.current.epoch

                window.loadSavedSession(named: name)
                #expect(window.loadingSavedSessionName == name)
                #expect(await window.waitUntilIdle())
                #expect(await eventually { window.current.epoch != initialEpoch && window.epoch == window.current.epoch })
                #expect(await eventually {
                    window.loadingSavedSessionName == nil
                        && window.transcript.last?.content == .local(text: "Scripted preload failure", isFailure: true)
                })
                #expect(window.loadingSavedSessionStep == nil)
                #expect(!window.transcript.contains {
                    $0.content == .userPrompt(text: "Hello", attachments: [], origin: .unknown)
                })

                let failedEpoch = window.current.epoch
                window.loadSavedSession(named: name)
                #expect(await window.waitUntilIdle())
                #expect(await eventually { window.current.epoch != failedEpoch })
                #expect(await eventually {
                    Self.showsRestored(window, prompt: "Hello", name: name) && window.loadingSavedSessionName == nil
                })
                await window.close()
            }
        }
    }



    // MARK: - Helpers

    /// The window shows the restored prompt and its answer, and the saved
    /// session's name as its name and title, on the incarnation it follows.
    private static func showsRestored(_ window: ZenWindowSession, prompt: String, name: String) -> Bool {
        window.epoch == window.current.epoch
            && window.snapshot?.epoch == window.current.epoch
            && window.transcript.contains { $0.content == .userPrompt(text: prompt, attachments: [], origin: .unknown) }
            && window.transcript.contains { $0.content == .assistantText("Scripted answer to \(prompt)", isStreaming: false) }
            && window.currentSavedSessionName == name
            && window.sessionTitle == name
    }

    /// An earlier run: a runtime, a window that sends `prompt` and saves,
    /// then the shutdown. Returns the saved session's name.
    private static func saveSessionInEarlierRun(workspace: URL, prompt: String) async throws -> String {
        var savedName: String?
        try await withRuntime(workspace: workspace) { runtime, _ in
            let window = try await runtime.openWindow(workspace: workspace)
            window.draft = prompt
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            window.saveSession()
            #expect(await window.waitUntilIdle())
            let deadline = ContinuousClock.now + zenTestDeadline
            while window.currentSavedSessionName == nil, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            savedName = window.currentSavedSessionName
            await window.close()
        }
        let name = try #require(savedName)
        let onDisk = try TerminalSessionStore.savedSessions(for: workspace)
        #expect(onDisk.map(\.name) == [name])
        return name
    }

    /// Polls `condition` on the main actor until it holds or 10 s pass.
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + zenTestDeadline
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A temporary support directory and workspace, shared by every runtime
    /// `body` composes.
    private func withSupport(
        _ body: @escaping @MainActor @Sendable (URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-first-load-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The support directory is task-local: everything below runs in this
        // task and the tasks it creates.
        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            try await body(workspace)
        }
    }

    /// A runtime over a new scripted backend and a hosted configuration,
    /// shut down after `body`.
    private static func withRuntime(
        workspace: URL,
        _ body: @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend) async throws -> Void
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
            try await body(runtime, backend)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
