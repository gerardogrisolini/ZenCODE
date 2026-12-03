//
//  ZenSharedChatWindowTests.swift
//  ZenAppSessionTests
//
//  The shared chat of a window over a scripted backend and a real room bus:
//  the reader, the hidden coordinator turn, a trigger declined while busy,
//  the claims (acquired while a line starts, not granted, acquired as the
//  window closes, kept while a line without a Core turn ends, on its way
//  across a new session), a trigger of an observation the window left, the
//  live mentions, a new session, the reload of the active session, a stream
//  that ends, and the close.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

/// A test observer of a room: the auto-triggers the Core offers it, in
/// order. It never answers them.
@MainActor
private final class ZenRoomProbe {
    private(set) var triggers: [AgentSharedChatAutoTrigger] = []
    private let runner: AgentCoreSessionRunner
    private let observation: AgentSharedChatCoordinator.Observation
    private var task: Task<Void, Never>?

    private init(runner: AgentCoreSessionRunner, observation: AgentSharedChatCoordinator.Observation) {
        self.runner = runner
        self.observation = observation
    }

    static func attach(to roomID: String, runner: AgentCoreSessionRunner) async -> ZenRoomProbe {
        let probe = ZenRoomProbe(
            runner: runner,
            observation: await runner.attachSharedChatObservation(rootSessionID: roomID)
        )
        let events = probe.observation.events
        probe.task = Task { [weak probe] in
            for await event in events {
                if case let .autoTrigger(trigger) = event {
                    probe?.triggers.append(trigger)
                }
            }
        }
        return probe
    }

    /// Whether a trigger offered so far carries the message `text`.
    func wasOffered(_ text: String) -> Bool {
        triggers.contains { $0.messages.contains { $0.text == text } }
    }

    func detach() async {
        task?.cancel()
        await runner.detachSharedChatObservation(observation)
    }
}

/// The detach a step of the window started, for the test to await.
@MainActor
private final class ZenDetachBox {
    private(set) var didRetire = false
    private(set) var detach: Task<Void, Never>?

    func retire(_ observation: ZenSharedChatObservation) {
        didRetire = true
        detach = observation.retire()
    }
}

@MainActor
@Suite
struct ZenSharedChatWindowTests {
    static let agentID = "agent-1"
    static let agentName = "Worker"

    @Test("A claim acquired as the window closes is given back: the batch is offered to the next observer")
    func claimAcquiredAsTheWindowCloses() async throws {
        try await withRoom { _, backend, window, room, chat in
            let claim = ZenGate()
            let giveBack = ZenGate()
            // Open from the start: it only tells that the give-back began.
            await giveBack.open()
            window.sharedChatClaimWillResolve = { resolution in
                if resolution == .started {
                    await claim.pass()
                } else {
                    await giveBack.pass()
                }
            }
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .coordinator, text: "Need a decision")
            await waitUntil("the claim is on its way") { await claim.reached }

            window.markClosed()
            await claim.open()
            await waitUntil("the closed window gives the claim back") { await giveBack.reached }
            // The give-back is on the chain: once flushed, it reached the Core.
            await window.sharedChatObservation.flushConsumerBusy()

            let probe = await ZenRoomProbe.attach(to: room, runner: window.runner)
            await waitUntil("the batch is offered to the next observer") { probe.wasOffered("Need a decision") }
            #expect(await backend.prompts == ["Hello"])
            #expect(!window.isBusy)
            await probe.detach()
        }
    }






    @Test("A new session resets the reader and observes the new session's room")
    func newSessionMovesTheObservation() async throws {
        try await withRoom { runtime, _, window, room, chat in
            _ = try await Self.agentHandle(in: window)
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .operator, text: "Old room")
            await waitUntil("the message reaches the reader") { window.sharedChat.messages.count == 1 }
            window.toggleSharedChatReader()
            #expect(window.isSharedChatReaderOpen)
            #expect(window.isSharedChatReaderOpen == window.sharedChat.isReaderOpen)
            let attaches = window.sharedChatObservation.attachCount
            let firstEpoch = window.current.epoch

            window.startNewSession()
            await waitUntil("the new session is followed") {
                window.current.epoch != firstEpoch
                    && window.sharedChatObservation.observation != nil
                    && window.sharedChatObservation.roomID != room
            }
            #expect(await window.waitUntilIdle())
            let newRoom = try #require(await runtime.sessionHost.incarnation(in: window.slotID)?.sessionID)
            #expect(newRoom != room)
            #expect(window.sharedChatObservation.roomID == newRoom)
            #expect(window.sharedChatObservation.attachCount == attaches + 1)
            #expect(window.sharedChatObservation.detachCount >= 1)
            #expect(window.sharedChat == ZenSharedChatReader())
            #expect(!window.isSharedChatReaderOpen)
            #expect(window.isSharedChatReaderOpen == window.sharedChat.isReaderOpen)
            #expect(window.mentionSuggestions == ZenWindowSession.emptyMentionSuggestions)
            #expect(window.sharedChatParticipants[Self.agentID] == nil)

            // The old room is no longer shown; the new one is.
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .operator, text: "Old again")
            try await chat.registerCoordinator(roomID: newRoom)
            try await chat.registerAgent(id: "agent-2", name: "Helper", roomID: newRoom)
            try await chat.send(roomID: newRoom, senderID: "agent-2", destination: .operator, text: "New room")
            await waitUntil("the new room's message reaches the reader") { !window.sharedChat.messages.isEmpty }
            try await Task.sleep(for: .milliseconds(300))
            #expect(window.sharedChat.messages.map(\.text) == ["New room"])
            await waitUntil("the new roster") { window.sharedChatParticipants["agent-2"] != nil }
        }
    }


    @Test("A message that arrives raises the unread count and leaves the reader closed; reading it, or a new session, brings the count down")
    func arrivalRaisesTheUnreadCountWithoutOpeningTheReader() async throws {
        try await withRoom { _, _, window, room, chat in
            _ = try await Self.agentHandle(in: window)
            #expect(window.sharedChatUnreadCount == 0)

            try await chat.send(roomID: room, senderID: Self.agentID, destination: .operator, text: "First")
            await waitUntil("the first message is counted") { window.sharedChatUnreadCount == 1 }
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .operator, text: "Second")
            await waitUntil("the second message is counted") { window.sharedChatUnreadCount == 2 }
            #expect(window.sharedChat.messages.map(\.text) == ["First", "Second"])
            #expect(window.sharedChatUnreadCount == window.sharedChat.unreadCount)
            // The reader never opens by itself.
            #expect(!window.isSharedChatReaderOpen)
            #expect(!window.sharedChat.isReaderOpen)

            // Opening it reads the first message; moving to the last reads
            // the rest.
            window.toggleSharedChatReader()
            #expect(window.sharedChatUnreadCount == 1)
            window.navigateSharedChat(.last)
            #expect(window.sharedChatUnreadCount == 0)
            window.toggleSharedChatReader()
            #expect(!window.isSharedChatReaderOpen)

            // A message that arrives after reading, with the reader closed,
            // counts again.
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .operator, text: "Third")
            await waitUntil("the third message is counted") { window.sharedChatUnreadCount == 1 }
            #expect(!window.isSharedChatReaderOpen)

            // A new session forgets the messages and their count.
            let firstEpoch = window.current.epoch
            window.startNewSession()
            await waitUntil("the new session is followed") {
                window.current.epoch != firstEpoch
                    && window.sharedChatObservation.observation != nil
                    && window.sharedChatObservation.roomID != room
            }
            #expect(await window.waitUntilIdle())
            #expect(window.sharedChatUnreadCount == 0)
            #expect(window.sharedChat == ZenSharedChatReader())
        }
    }

    @Test("A stream that ends on its own is replaced while the room is current; close detaches")
    func recoveryAndClose() async throws {
        try await withRoom { _, _, window, room, chat in
            let attaches = window.sharedChatObservation.attachCount
            await window.runner.stopSharedChatObservation(rootSessionID: room)
            await waitUntil("the observation is replaced") {
                window.sharedChatObservation.recoveryCount == 1 && window.sharedChatObservation.observation != nil
            }
            #expect(window.sharedChatObservation.attachCount == attaches + 1)
            #expect(window.sharedChatObservation.roomID == room)

            // The replacement still delivers.
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .operator, text: "Still here")
            await waitUntil("the message reaches the reader") {
                window.sharedChat.messages.map(\.text) == ["Still here"]
            }

            await window.close()
            #expect(window.sharedChatObservation.isStopped)
            #expect(window.sharedChatObservation.observation == nil)
            #expect(window.sharedChatObservation.detachCount == window.sharedChatObservation.attachCount)
            // A closed window does nothing with the chat.
            window.toggleSharedChatReader()
            #expect(!window.sharedChat.isReaderOpen)
            window.draft = "@coordinator late"
            window.submitDraft()
            #expect(window.draft == "@coordinator late")
        }
    }


    // MARK: - Helpers

    /// Sends `text` to the coordinator and waits for its turn, which must be
    /// the next one and carry `text` without `earlier`: a batch left behind
    /// or given back twice would run before it or with it.
    static func expectNextTurnCarriesOnly(
        _ text: String,
        notCarrying earlier: String,
        window: ZenWindowSession,
        backend: ZenScriptedBackend,
        chat: AgentSharedChat,
        room: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let count = await backend.prompts.count
        do {
            try await chat.send(roomID: room, senderID: agentID, destination: .coordinator, text: text)
        } catch {
            Issue.record(error, sourceLocation: sourceLocation)
            return
        }
        await waitUntil("the turn for \(text) runs", sourceLocation: sourceLocation) {
            await backend.prompts.count > count
        }
        #expect(await window.waitUntilIdle(), sourceLocation: sourceLocation)
        let prompts = await backend.prompts
        #expect(prompts.count == count + 1, sourceLocation: sourceLocation)
        #expect(prompts.last?.contains(text) == true, sourceLocation: sourceLocation)
        #expect(prompts.last?.contains(earlier) == false, sourceLocation: sourceLocation)
    }

    /// The agent's mention as the composer offers it (`@handle `), once the
    /// roster shows it.
    static func agentHandle(in window: ZenWindowSession) async throws -> String {
        await waitUntil("the agent's mention is offered") {
            window.mentionSuggestions.contains { $0.target == .agent(name: agentName) }
        }
        let suggestion = try #require(window.mentionSuggestions.first { $0.target == .agent(name: agentName) })
        return suggestion.command
    }

    /// A window whose session ran one prompt (so the backend exists), and its
    /// room with the coordinator and one agent registered.
    func withRoom(
        _ body: @escaping @MainActor @Sendable (
            ZenAppRuntime,
            ZenScriptedBackend,
            ZenWindowSession,
            String,
            AgentSharedChat
        ) async throws -> Void
    ) async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            window.draft = "Hello"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            await waitUntil("the room is observed") { window.sharedChatObservation.observation != nil }
            let room = try #require(await runtime.sessionHost.incarnation(in: window.slotID)?.sessionID)
            #expect(window.sharedChatObservation.roomID == room)
            let chat = await backend.sharedChat()
            try await chat.registerCoordinator(roomID: room)
            try await chat.registerAgent(id: Self.agentID, name: Self.agentName, roomID: room)
            try await body(runtime, backend, window, room, chat)
            await runtime.shutdown()
        }
    }

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-shared-chat-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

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
