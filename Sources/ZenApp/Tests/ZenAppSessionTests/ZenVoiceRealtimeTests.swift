//
//  ZenVoiceRealtimeTests.swift
//  ZenAppSessionTests
//
//  How the app's voice mode follows the model of the active window: a window
//  reports a model preload and voice follows its model only while it is the
//  active one, and a model without live voice neither starts anything nor
//  stops the dictation that runs.
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODECore

@testable import ZenAppSession

/// The factories of a test voice session: they build test controllers, which
/// record nothing, and count every call, so a test tells whether the app
/// asked for one. A scripted backend runs no live model, so the live voice
/// factory is never reached.
private final class ZenVoiceFactoryProbe: Sendable {
    private struct State: Sendable {
        var dictationCreations = 0
        var realtimeCreations = 0
        var controllers: [ZenTestVoiceController] = []
    }

    private let state = Mutex(State())

    var dictationCreations: Int {
        state.withLock { $0.dictationCreations }
    }

    var realtimeCreations: Int {
        state.withLock { $0.realtimeCreations }
    }

    var controllers: [ZenTestVoiceController] {
        state.withLock { $0.controllers }
    }

    var latest: ZenTestVoiceController? {
        controllers.last
    }

    /// The session `/voice on` starts its controllers with.
    func makeSession() -> VoiceModeSession {
        VoiceModeSession(
            makeController: { [self] callbacks in
                let controller = ZenTestVoiceController(callbacks: callbacks)
                state.withLock {
                    $0.dictationCreations += 1
                    $0.controllers.append(controller)
                }
                return .ready(controller)
            },
            makeRealtimeController: { [self] _, _ in
                state.withLock { $0.realtimeCreations += 1 }
                return .unavailable("ZenCODE: live voice is not available in this test.\n")
            }
        )
    }
}

/// The requests the app's voice context heard, in order.
private final class ZenVoiceRequestRecorder: Sendable {
    private let storage = Mutex<[ZenVoiceRequest]>([])

    var requests: [ZenVoiceRequest] {
        storage.withLock { $0 }
    }

    func record(_ request: ZenVoiceRequest) {
        storage.withLock { $0.append(request) }
    }

    /// The windows whose model was asked to be followed.
    var followedHosts: [ZenWindowVoiceHost] {
        requests.compactMap { request in
            guard case let .followModel(host) = request else { return nil }
            return host
        }
    }
}

@MainActor
@Suite
struct ZenVoiceRealtimeTests {
    /// The two workspaces the tests open a window on.
    private struct Workspaces: Sendable {
        let active: URL
        let other: URL
    }

    @Test("A window that is not the active one cannot make voice mode follow its model")
    func inactiveWindowIsIgnored() async throws {
        try await withRuntime { runtime, workspaces, probe in
            let active = try await runtime.openWindow(workspace: workspaces.active)
            let other = try await runtime.openWindow(workspace: workspaces.other)
            runtime.windowDidBecomeActive(active)
            await waitUntil("voice mode follows the active window") {
                runtime.activeVoiceWindowID == active.id
            }

            other.voiceHost.post(.followModel(host: other.voiceHost))
            await runtime.waitForVoice()

            // Neither factory was asked for a controller, and voice mode is
            // still the one of the active window.
            #expect(probe.dictationCreations == 0)
            #expect(probe.realtimeCreations == 0)
            #expect(probe.controllers.isEmpty)
            #expect(runtime.voiceState == .off)
            #expect(runtime.activeVoiceWindowID == active.id)
        }
    }

    @Test("On the active window a model without live voice starts nothing and keeps the dictation running")
    func activeWindowWithoutLiveVoice() async throws {
        try await withRuntime { runtime, workspaces, probe in
            let window = try await runtime.openWindow(workspace: workspaces.active)
            await runtime.runVoiceCommand("/voice on", from: window)
            let controller = try #require(probe.latest)
            #expect(probe.dictationCreations == 1)
            await waitUntil("voice mode is on") {
                runtime.voiceState.isOn
            }

            window.voiceHost.post(.followModel(host: window.voiceHost))
            await runtime.waitForVoice()

            // The model has no live voice: no controller starts, and the
            // dictation that runs is left alone.
            #expect(probe.dictationCreations == 1)
            #expect(probe.realtimeCreations == 0)
            #expect(probe.controllers.count == 1)
            let isActive = await controller.isActive
            let isPaused = await controller.isPaused
            #expect(isActive)
            #expect(!isPaused)
            #expect(runtime.voiceState.isOn)
            #expect(!runtime.voiceState.isPaused)
        }
    }

    @Test("A model preload of the window asks voice mode to follow its model")
    func preloadAsksToFollowTheModel() async throws {
        try await withRuntime { runtime, workspaces, probe in
            let window = try await runtime.openWindow(workspace: workspaces.active)
            runtime.windowDidBecomeActive(window)
            await waitUntil("voice mode follows the active window") {
                runtime.activeVoiceWindowID == window.id
            }
            let recorder = ZenVoiceRequestRecorder()
            await runtime.voice.setRequestWillHandle { request in
                recorder.record(request)
            }

            // Both hooks of the session the window runs ask voice mode to
            // follow its model, naming the window.
            await window.hooks.modelDidPreload("zen-app-model", reason: .modelChanged)
            await window.hooks.incarnationDidChange(reason: .newSessionDidStart)
            await runtime.waitForVoice()

            #expect(recorder.followedHosts.count == 2)
            #expect(recorder.followedHosts.allSatisfy { $0 === window.voiceHost })
            // The model has no live voice: following it starts nothing.
            #expect(probe.dictationCreations == 0)
            #expect(probe.realtimeCreations == 0)
        }
    }

    // MARK: - A window always follows its model as it becomes active

    @Test("A window on a live model starts live voice as it becomes active, after a window without live voice")
    func activatingALiveWindowStartsLiveVoice() async throws {
        try await withRuntime { runtime, workspaces, probe in
            let text = try await runtime.openWindow(workspace: workspaces.active)
            let live = try await runtime.openWindow(workspace: workspaces.other)
            await Self.stub(text, "text-z", isLive: false)
            await Self.stub(live, "live-a", isLive: true)

            runtime.windowDidBecomeActive(text)
            await runtime.waitForVoice()
            // A model without live voice starts nothing.
            #expect(await Self.attachRequests(text) == 0)
            #expect(await Self.attachRequests(live) == 0)
            #expect(probe.dictationCreations == 0)

            runtime.windowDidBecomeActive(live)
            await runtime.waitForVoice()
            await waitUntil("voice mode follows the live window") {
                runtime.activeVoiceWindowID == live.id
            }

            // Live voice was asked of the window that became active; the
            // scripted backend has no link to give, so nothing runs.
            #expect(await Self.attachRequests(live) == 1)
            #expect(await Self.attachRequests(text) == 0)
            #expect(probe.dictationCreations == 0)
            #expect(runtime.voiceState == .off)
        }
    }

    @Test("A window whose model was loaded before it became active starts live voice when it does")
    func preloadBeforeActivation() async throws {
        try await withRuntime { runtime, workspaces, _ in
            let live = try await runtime.openWindow(workspace: workspaces.active)
            await Self.stub(live, "live-a", isLive: true)

            // The preload of a window that is not the active one is ignored.
            live.voiceHost.post(.followModel(host: live.voiceHost))
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(live) == 0)

            runtime.windowDidBecomeActive(live)
            await runtime.waitForVoice()

            #expect(await Self.attachRequests(live) == 1)
        }
    }

    @Test("A window whose model is loaded after it became active starts live voice when the preload ends")
    func activationBeforePreload() async throws {
        try await withRuntime { runtime, workspaces, _ in
            let window = try await runtime.openWindow(workspace: workspaces.active)
            await Self.stub(window, "live-a", isLive: false)

            // The window is key before its model is loaded: nothing to follow.
            runtime.windowDidBecomeActive(window)
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(window) == 0)

            await Self.stub(window, "live-a", isLive: true)
            window.voiceHost.post(.followModel(host: window.voiceHost))
            await runtime.waitForVoice()

            #expect(await Self.attachRequests(window) == 1)
        }
    }

    @Test("Going from a live window to a text window starts no voice, and dictation goes on")
    func activatingATextWindowStartsNothing() async throws {
        try await withRuntime { runtime, workspaces, probe in
            let live = try await runtime.openWindow(workspace: workspaces.active)
            let text = try await runtime.openWindow(workspace: workspaces.other)
            await Self.stub(live, "live-a", isLive: true)
            await Self.stub(text, "text-z", isLive: false)

            runtime.windowDidBecomeActive(live)
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(live) == 1)

            runtime.windowDidBecomeActive(text)
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(live) == 1)
            #expect(await Self.attachRequests(text) == 0)
            #expect(probe.dictationCreations == 0)
            #expect(runtime.voiceState == .off)

            // Dictation started in the text window stays across another text
            // window, and gives way to the live voice of a live one.
            await runtime.runVoiceCommand("/voice on", from: text)
            let controller = try #require(probe.latest)
            await waitUntil("voice mode is on") { runtime.voiceState.isOn }
            let other = try await runtime.openWindow(workspace: workspaces.other)
            await Self.stub(other, "text-y", isLive: false)
            runtime.windowDidBecomeActive(other)
            await runtime.waitForVoice()
            #expect(probe.dictationCreations == 1)
            let isRunning = await controller.isActive
            #expect(isRunning)
            #expect(runtime.voiceState.isOn)

            runtime.windowDidBecomeActive(live)
            await runtime.waitForVoice()
            let isActive = await controller.isActive
            #expect(!isActive)
            #expect(await Self.attachRequests(live) == 2)
        }
    }

    // MARK: - Voice mode that was switched off stays off

    @Test("/voice off stays off across windows until /voice on or a window with another live model")
    func voiceOffIsRememberedAcrossWindows() async throws {
        try await withRuntime { runtime, workspaces, _ in
            let first = try await runtime.openWindow(workspace: workspaces.active)
            let second = try await runtime.openWindow(workspace: workspaces.active)
            let third = try await runtime.openWindow(workspace: workspaces.other)
            await Self.stub(first, "live-a", isLive: true)
            await Self.stub(second, "live-a", isLive: true)
            await Self.stub(third, "live-c", isLive: true)

            // The line decides on voice mode itself: the window it runs in
            // does not start live voice first.
            await runtime.runVoiceCommand("/voice off", from: first)
            #expect(await Self.attachRequests(first) == 0)

            // The same model in another window, and back: still off.
            runtime.windowDidBecomeActive(second)
            runtime.windowDidBecomeActive(first)
            runtime.windowDidBecomeActive(second)
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(first) == 0)
            #expect(await Self.attachRequests(second) == 0)
            // A model preload of the active window is no request either.
            second.voiceHost.post(.followModel(host: second.voiceHost))
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(second) == 0)

            // Another live model: the window's own voice.
            runtime.windowDidBecomeActive(third)
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(third) == 1)

            // `/voice on` ends it for every window.
            await runtime.runVoiceCommand("/voice off", from: first)
            await runtime.runVoiceCommand("/voice on", from: second)
            #expect(await Self.attachRequests(second) == 1)
            runtime.windowDidBecomeActive(first)
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(first) == 1)
        }
    }

    @Test("Voice mode that stopped by itself stays off, also across windows")
    func voiceThatStoppedByItselfStaysOff() async throws {
        try await withRuntime { runtime, workspaces, probe in
            let first = try await runtime.openWindow(workspace: workspaces.active)
            let second = try await runtime.openWindow(workspace: workspaces.other)
            let live = try await runtime.openWindow(workspace: workspaces.other)
            await Self.stub(first, "text-z", isLive: false)
            await Self.stub(second, "text-y", isLive: false)
            await Self.stub(live, "live-a", isLive: true)
            await runtime.runVoiceCommand("/voice on", from: first)
            let controller = try #require(probe.latest)
            await waitUntil("voice mode is on") { runtime.voiceState.isOn }

            // The controller gives up on its own, as on an idle timeout.
            await controller.stop()
            runtime.windowDidBecomeActive(second)
            await runtime.waitForVoice()
            await waitUntil("voice mode is off") { !runtime.voiceState.isOn }
            #expect(probe.dictationCreations == 1)

            // A model preload does not start it again; another live model
            // is the user's choice of a voice.
            second.voiceHost.post(.followModel(host: second.voiceHost))
            await runtime.waitForVoice()
            #expect(probe.dictationCreations == 1)
            runtime.windowDidBecomeActive(live)
            await runtime.waitForVoice()
            #expect(await Self.attachRequests(live) == 1)
        }
    }

    // MARK: - Helpers

    /// Makes `window` report a model, live or not, that attaches no link.
    private static func stub(_ window: ZenWindowSession, _ identifier: String, isLive: Bool) async {
        await window.voiceHost.setModelStub(.init(identifier: identifier, isLive: isLive))
    }

    /// How many times voice mode asked `window` for its live voice.
    private static func attachRequests(_ window: ZenWindowSession) async -> Int {
        await window.voiceHost.stubbedAttachRequests
    }

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspaces: never the real
    /// `~/.zencode`.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, Workspaces, ZenVoiceFactoryProbe) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-voice-model-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspaces = Workspaces(
            active: root.appendingPathComponent("active", isDirectory: true),
            other: root.appendingPathComponent("other", isDirectory: true)
        )
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        for workspace in [workspaces.active, workspaces.other] {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            try await Self.compose(workspaces: workspaces, body: body)
        }
    }

    private static func compose(
        workspaces: Workspaces,
        body: @MainActor @Sendable (ZenAppRuntime, Workspaces, ZenVoiceFactoryProbe) async throws -> Void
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
            workingDirectory: workspaces.active,
            appMode: true
        )
        let backend = ZenScriptedBackend()
        let probe = ZenVoiceFactoryProbe()
        let runtime = await ZenAppRuntime(
            configuration: configuration,
            featureRuntime: nil,
            userHomeDirectoryURL: nil,
            backendFactory: { _, _ in backend },
            voiceSession: probe.makeSession(),
            openExternal: { _ in }
        )
        do {
            try await body(runtime, workspaces, probe)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
