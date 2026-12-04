//
//  ZenToolLogsWindowTests.swift
//  ZenAppSessionTests
//
//  `/tools logs` in a window over a scripted backend: the line the shared
//  `/tools` leaves to the channel opens the system log viewer through the
//  closure the runtime was given (nothing is opened for real), answers where
//  the records are or why the viewer did not open, runs beside a running turn,
//  and leaves every other `/tools` line to the core.
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

/// The closure a test gives the runtime to open the viewer: counts the
/// openings and fails them when asked.
final class ZenLogViewerRecorder: Sendable {
    struct Failure: LocalizedError {
        var errorDescription: String? { "Console.app is not installed." }
    }

    private let state = Mutex<(openings: Int, fails: Bool)>((0, false))

    /// How many times the viewer was opened.
    var openings: Int { state.withLock { $0.openings } }

    /// The next openings throw ``Failure`` when `fails`.
    func setFails(_ fails: Bool) {
        state.withLock { $0.fails = fails }
    }

    var open: @Sendable () async throws -> Void {
        { [self] in
            let fails = state.withLock { state in
                state.openings += 1
                return state.fails
            }
            if fails { throw Failure() }
        }
    }
}

@Suite("/tools logs, the line")
struct ZenToolLogsRequestTests {
    @Test("Only /tools with the single word logs is the log viewer, whatever its case")
    func requests() {
        for line in ["/tools logs", "  /tools   logs  ", "/tools LOGS", "/tools Logs", "/tools\tlogs"] {
            #expect(ZenAppCommands.isToolLogsRequest(line), "\(line)")
        }
        for line in [
            "/tools", "/tools all", "/tools logs extra", "/tools log", "/tools logsx", "/toolslogs",
            "/toolsx logs", "/TOOLS logs", "tools logs", "logs", "/skills logs", "", " ",
        ] {
            #expect(!ZenAppCommands.isToolLogsRequest(line), "\(line)")
        }
    }

    @Test("It selects nothing, so it does not read the status facts again; the other /tools lines do")
    func statusFacts() {
        #expect(!ZenAppCommands.changesStatusFacts("/tools logs"))
        #expect(!ZenAppCommands.changesStatusFacts("/tools LOGS"))
        #expect(ZenAppCommands.changesStatusFacts("/tools"))
        #expect(ZenAppCommands.changesStatusFacts("/tools all"))
        #expect(ZenAppCommands.changesStatusFacts("/tools logs extra"))
    }
}

@MainActor
@Suite
struct ZenToolLogsWindowTests {
    @Test("/tools logs opens the viewer, answers where the records are, and runs no turn")
    func opensTheViewer() async throws {
        let recorder = ZenLogViewerRecorder()
        try await withRuntime(recorder.open) { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            window.draft = "/tools logs"
            window.submitDraft()
            #expect(window.draft.isEmpty)
            #expect(await window.waitUntilIdle())

            #expect(recorder.openings == 1)
            let contents = window.transcript.map(\.content)
            #expect(contents.contains(.local(text: ZenWindowSession.toolLogsOpenedText, isFailure: false)))
            // The line is the app's now: it never answers that it is not available.
            #expect(!contents.contains { content in
                if case let .local(text, _) = content { return text.contains("is not available in the app") }
                return false
            })
            #expect(await backend.prompts.isEmpty)
        }
    }

    @Test("A viewer that does not open is reported as a failure with the reason")
    func reportsAFailure() async throws {
        let recorder = ZenLogViewerRecorder()
        recorder.setFails(true)
        try await withRuntime(recorder.open) { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            window.draft = "/tools logs"
            window.submitDraft()
            #expect(await window.waitUntilIdle())

            #expect(recorder.openings == 1)
            let contents = window.transcript.map(\.content)
            #expect(contents.contains(.local(
                text: "ZenCODE: unable to open the system log viewer: Console.app is not installed.",
                isFailure: true
            )))
            #expect(!contents.contains(.local(text: ZenWindowSession.toolLogsOpenedText, isFailure: false)))
            #expect(await backend.prompts.isEmpty)

            // A failure leaves the window as it was: the next one opens.
            recorder.setFails(false)
            window.draft = "/tools logs"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            #expect(recorder.openings == 2)
            #expect(window.transcript.map(\.content)
                .contains(.local(text: ZenWindowSession.toolLogsOpenedText, isFailure: false)))
        }
    }

    @Test("A runtime given no way to open the viewer reports that none is available")
    func withoutAViewer() async throws {
        try await withRuntime(nil) { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            window.draft = "/tools logs"
            window.submitDraft()
            #expect(await window.waitUntilIdle())

            #expect(window.transcript.map(\.content).contains(.local(
                text: "ZenCODE: no system log viewer is available.",
                isFailure: true
            )))
        }
    }

    @Test("It runs beside a running turn; the other /tools lines are refused")
    func runsBesideARunningTurn() async throws {
        let recorder = ZenLogViewerRecorder()
        try await withRuntime(recorder.open) { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            await backend.hold()
            window.draft = "Long"
            window.submitDraft()
            await backend.waitUntilHeld()
            #expect(window.isBusy)
            #expect(!window.refusesNow("/tools logs"))
            #expect(window.refusesNow("/tools"))
            #expect(window.refusesNow("/tools all"))
            #expect(window.refusesNow("/tools logs extra"))

            window.draft = "/tools logs"
            window.submitDraft()
            #expect(window.draft.isEmpty)
            #expect(await eventually { recorder.openings == 1 })
            #expect(await eventually {
                window.transcript.contains {
                    $0.content == .local(text: ZenWindowSession.toolLogsOpenedText, isFailure: false)
                }
            })
            // Beside the turn: nothing waits behind it, and it still runs.
            #expect(window.queuedLines.isEmpty)
            #expect(window.isBusy)

            window.draft = "/tools all"
            window.submitDraft()
            #expect(window.draft == "/tools all")
            #expect(window.transcript.contains {
                $0.content == .local(
                    text: "ZenCODE: command '/tools' is unavailable while a prompt is running.",
                    isFailure: true
                )
            })
            #expect(recorder.openings == 1)

            await backend.release()
            #expect(await window.waitUntilIdle())
            #expect(await backend.prompts == ["Long"])
        }
    }

    @Test("A /tools line with other arguments is a tool selection, not the viewer")
    func otherArgumentsAreASelection() async throws {
        let recorder = ZenLogViewerRecorder()
        try await withRuntime(recorder.open) { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())

            window.draft = "/tools logs extra"
            window.submitDraft()
            #expect(await window.waitUntilIdle())

            #expect(recorder.openings == 0)
            #expect(await backend.prompts.isEmpty)
            #expect(!window.transcript.map(\.content)
                .contains(.local(text: ZenWindowSession.toolLogsOpenedText, isFailure: false)))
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
    /// temporary support directory and workspace; `open` is the closure the
    /// runtime opens the viewer with, `nil` the default of a host without one.
    private func withRuntime(
        _ open: (@Sendable () async throws -> Void)?,
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-tool-logs-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The support directory is task-local: everything below runs in this
        // task and the tasks it creates.
        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            try await Self.compose(workspace: workspace, open: open, body: body)
        }
    }

    private static func compose(
        workspace: URL,
        open: (@Sendable () async throws -> Void)?,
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
        let runtime: ZenAppRuntime
        if let open {
            runtime = await ZenAppRuntime(
                configuration: configuration,
                featureRuntime: nil,
                userHomeDirectoryURL: nil,
                backendFactory: { _, _ in backend },
                openExternal: { _ in },
                openSystemLogViewer: open
            )
        } else {
            runtime = await ZenAppRuntime(
                configuration: configuration,
                featureRuntime: nil,
                userHomeDirectoryURL: nil,
                backendFactory: { _, _ in backend },
                openExternal: { _ in }
            )
        }
        do {
            try await body(runtime, backend, workspace)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
