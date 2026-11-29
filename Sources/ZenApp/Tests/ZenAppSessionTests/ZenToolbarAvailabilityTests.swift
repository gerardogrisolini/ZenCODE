//
//  ZenToolbarAvailabilityTests.swift
//  ZenAppSessionTests
//
//  What the window says it would refuse now (`refusesNow(_:)`), which the
//  toolbar reads to show its buttons disabled: nothing while the window is
//  idle, the commands that do not run while a prompt is running while a line
//  runs (a turn, a command waiting on a menu, a turn adopted from Telegram),
//  and nothing again once the line ends. Asking changes nothing, and the
//  refusal itself is unchanged.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

@MainActor
@Suite
struct ZenToolbarAvailabilityTests {
    /// The commands of the toolbar that the window refuses while a line runs:
    /// the buttons, then the items of the Changes menu.
    private static let refusedWhileRunning = [
        "/agents", "/models", "/think", "/tools", "/skills",
        "/changes", "/changes diff", "/undo", "/review",
    ]
    /// The commands of the toolbar that run beside a running line.
    private static let allowedWhileRunning = ["/tasks", "/artifacts"]
    private static let toolbarCommands = refusedWhileRunning + allowedWhileRunning

    // MARK: - A turn




    // MARK: - A command waiting on a menu



    // MARK: - A turn adopted from Telegram

    @Test("While a turn adopted from Telegram runs, the commands are refused as for a turn; once its prompt is released, they are enabled again")
    func anAdoptedTurnRefusesTheOtherCommands() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())
            window.adoptedTelegramTurnSleep = Self.quickSleep

            let reservation = try await Self.reservePrompt(in: runtime.sessionHost, slotID: window.slotID)
            window.watchAdoptedTelegramTurn(reservation.promptID)
            #expect(!window.isBusy)
            #expect(Self.refused(by: window) == Self.refusedWhileRunning)
            for command in Self.allowedWhileRunning {
                #expect(!window.refusesNow(command), "\(command)")
            }

            await Self.releasePrompt(reservation, in: runtime.sessionHost)
            #expect(await window.waitUntilIdle())
            #expect(window.adoptedTelegramPromptID == nil)
            #expect(Self.refused(by: window).isEmpty)
        }
    }

    // MARK: - Observation



    // MARK: - Helpers

    /// The commands of the toolbar `window` would refuse now, in order.
    private static func refused(by window: ZenWindowSession) -> [String] {
        toolbarCommands.filter { window.refusesNow($0) }
    }

    /// A short real sleep between two reads of an adopted turn's reservation.
    private static let quickSleep: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .milliseconds(5))
    }

    @ChatSessionActor
    private static func reservePrompt(in sessionHost: ChatSessionHost, slotID: ChatSlotID) throws -> ChatPromptReservation {
        try sessionHost.reservePrompt(in: slotID)
    }

    @ChatSessionActor
    private static func releasePrompt(_ reservation: ChatPromptReservation, in sessionHost: ChatSessionHost) {
        sessionHost.releasePrompt(reservation)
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

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-toolbar-\(UUID().uuidString)", isDirectory: true)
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
