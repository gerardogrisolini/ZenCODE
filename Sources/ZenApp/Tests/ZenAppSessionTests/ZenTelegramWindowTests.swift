//
//  ZenTelegramWindowTests.swift
//  ZenAppSessionTests
//
//  `/telegram` in a window over a scripted backend, without any network: the
//  command hidden without Telegram in the settings, its status, `off` without
//  a link and its usage with Telegram configured, and, through the window's
//  internal seams, a dormant window and a turn adopted from Telegram. No test
//  runs `/telegram on` against a configured manifest.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

@MainActor
@Suite
struct ZenTelegramWindowTests {
    /// The host's dormant refusal, without its trailing newline.
    private static let dormantRefusal = ZenTranscriptItem.Content.local(
        text: "ZenCODE: this session is driven from Telegram. Use /telegram off to take it back.",
        isFailure: true
    )
    private static let stopped = ZenTranscriptItem.Content.local(
        text: "Telegram remote control stopped.",
        isFailure: false
    )
    private static let unavailableWhileRunning = ZenTranscriptItem.Content.local(
        text: "ZenCODE: command '/telegram' is unavailable while a prompt is running.",
        isFailure: true
    )

    // MARK: - Without Telegram


    // MARK: - With Telegram, without a link



    // MARK: - Dormant window



    // MARK: - Adopted turn

    @Test("A turn adopted from Telegram runs as the window's line: prompts queue, the commands of a running prompt run beside, and the queue drains once its prompt is released")
    func adoptedTurnKeepsPromptsQueued() async throws {
        try await withRuntime(telegramConfigured: true) { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(await window.waitUntilIdle())
            #expect(await eventually { window.commandContext.contains(ZenAppCommands.telegramEnabled) })
            window.adoptedTelegramTurnSleep = Self.quickSleep

            // The reservation of a turn from Telegram still running when
            // `/telegram off` took the slot back.
            let reservation = try await Self.reservePrompt(in: runtime.sessionHost, slotID: window.slotID)
            window.watchAdoptedTelegramTurn(reservation.promptID)
            #expect(window.adoptedTelegramPromptID == reservation.promptID)

            window.draft = "Queued"
            window.submitDraft()
            #expect(window.draft.isEmpty)
            #expect(window.queuedLines.map(\.text) == ["Queued"])
            #expect(!window.isBusy)

            window.draft = "/models"
            window.submitDraft()
            #expect(window.draft == "/models")
            #expect(window.transcript.last?.content == .local(
                text: "ZenCODE: command '/models' is unavailable while a prompt is running.",
                isFailure: true
            ))
            window.draft = "/telegram on"
            window.submitDraft()
            #expect(window.transcript.last?.content == Self.unavailableWhileRunning)
            window.draft = "/help"
            window.submitDraft()
            #expect(await eventually { window.transcript.contains { Self.isHelpNotice($0.content) } })

            // Several polls later the turn still runs: the queue waits.
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.queuedLines.map(\.text) == ["Queued"])
            #expect(window.adoptedTelegramPromptID == reservation.promptID)
            #expect(await backend.prompts.isEmpty)

            // The channel releases the turn's prompt.
            await Self.releasePrompt(reservation, in: runtime.sessionHost)
            #expect(await window.waitUntilIdle())
            #expect(window.adoptedTelegramPromptID == nil)
            let prompts = await backend.prompts
            #expect(prompts.count == 1)
            #expect(prompts.last?.contains("Queued") == true)
        }
    }




    // MARK: - Helpers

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

    @ChatSessionActor
    private static func activePromptID(in sessionHost: ChatSessionHost, slotID: ChatSlotID) -> UUID? {
        sessionHost.incarnation(in: slotID)?.activePromptID
    }

    private static func isHelpNotice(_ content: ZenTranscriptItem.Content) -> Bool {
        if case let .notice(notice) = content, case .help = notice {
            return true
        }
        return false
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

    /// Telegram settings that enable it (paired, routing current, one
    /// route), so `/telegram` is visible; nothing here reaches the network.
    private nonisolated static let telegramSettings = AgentTelegramSettingsManifest(
        enabled: true,
        botToken: "123456:zen-app-test-token",
        linkedChatID: 4242,
        linkedChatTitle: "ZenApp tests",
        ownerUserID: 7,
        routingVersion: AgentTelegramSettingsManifest.currentRoutingVersion,
        routes: [AgentTelegramRouteManifest(roomID: "default")]
    )

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace; the settings enable
    /// Telegram when `telegramConfigured`.
    private func withRuntime(
        telegramConfigured: Bool,
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-telegram-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The support directory is task-local: everything below runs in this
        // task and the tasks it creates.
        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            if telegramConfigured {
                try AgentSettingsManifestStore.save(
                    AgentSettingsManifest(
                        models: [Self.model],
                        selectedModelID: Self.model.id,
                        telegram: Self.telegramSettings
                    ),
                    to: AgentSettingsManifestStore.settingsURL()
                )
            }
            try await Self.compose(workspace: workspace, body: body)
        }
    }

    private nonisolated static let model = AgentSettingsModelManifest(
        id: "zen-app-model",
        kind: .remoteAPI,
        modelID: "local/zen-app-model"
    )

    private static func compose(
        workspace: URL,
        body: @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let configuration = try AgentConfiguration(
            hostedModelID: model.id,
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [model],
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
