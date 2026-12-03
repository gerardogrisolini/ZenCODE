//
//  ZenSharedChatUnreadCountTests.swift
//  ZenAppSessionTests
//
//  The unread count of a window's shared chat, observed on its own for the
//  toolbar's Chat button (`sharedChatUnreadCount`): it follows the arrival of
//  messages, their reading (opening the reader, moving through it, a message
//  read aloud by voice mode), and the reset of a new session; counts with the
//  reader closed and from a sub-agent tab; and is assigned only when it
//  changes, so a message that leaves it as it is does not invalidate the
//  button.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore

@testable import ZenAppSession

/// The encoded shape of `AgentSharedChat.Message`, whose memberwise
/// initializer is internal to the core.
private struct ZenMessageFixture: Encodable {
    let id: UUID
    let roomID: String
    let sender: AgentSharedChat.Participant
    let recipientIDs: [String]
    let text: String
    let sentAt: Date
}

private let fixtureRoomID = "zen-unread-room"
private let fixtureOperatorID = "operator:\(fixtureRoomID)"

private let fixtureAgent = AgentSharedChat.Participant(
    id: "agent-1",
    name: "Worker",
    kind: .agent,
    joinedAt: Date(timeIntervalSinceReferenceDate: 0)
)
private let fixtureOperator = AgentSharedChat.Participant(
    id: fixtureOperatorID,
    name: "Operator",
    kind: .operator,
    joinedAt: Date(timeIntervalSinceReferenceDate: 0)
)

/// A message of `sender` (an agent unless told otherwise) for the operator.
private func message(
    _ text: String,
    from sender: AgentSharedChat.Participant = fixtureAgent
) throws -> AgentSharedChat.Message {
    let fixture = ZenMessageFixture(
        id: UUID(),
        roomID: fixtureRoomID,
        sender: sender,
        recipientIDs: [fixtureOperatorID],
        text: text,
        sentAt: Date(timeIntervalSince1970: 65_109)
    )
    return try JSONDecoder().decode(AgentSharedChat.Message.self, from: JSONEncoder().encode(fixture))
}

@MainActor
@Suite
struct ZenSharedChatUnreadCountTests {
    /// The observed count is the reader's, whatever happened.
    private static func expectCount(
        _ count: Int,
        in window: ZenWindowSession,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(window.sharedChatUnreadCount == count, sourceLocation: sourceLocation)
        #expect(window.sharedChatUnreadCount == window.sharedChat.unreadCount, sourceLocation: sourceLocation)
    }

    @Test("The count follows arrivals, reading, the voice read-aloud, and the reset, and an arrival never opens the reader")
    func followsTheReader() async throws {
        try await withRuntime { runtime, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            Self.expectCount(0, in: window)

            let first = try message("First")
            let second = try message("Second")
            let third = try message("Third")
            window.updateSharedChat { $0.append([first, second]) }
            Self.expectCount(2, in: window)
            // The unread messages are the badge's: the reader stays closed.
            #expect(!window.isSharedChatReaderOpen)
            #expect(!window.sharedChat.isReaderOpen)

            // The operator's own message is never unread.
            let mine = try message("Mine", from: fixtureOperator)
            window.updateSharedChat { $0.append([mine]) }
            Self.expectCount(2, in: window)
            window.updateSharedChat { $0.append([third]) }
            Self.expectCount(3, in: window)
            #expect(!window.isSharedChatReaderOpen)

            // Opening selects the first unread message and reads it.
            window.toggleSharedChatReader()
            #expect(window.isSharedChatReaderOpen)
            Self.expectCount(2, in: window)
            // A message that arrives with the reader open counts as new, and
            // leaves the selection where it is.
            let fourth = try message("Fourth")
            window.updateSharedChat { $0.append([fourth]) }
            Self.expectCount(3, in: window)
            // Moving onto an unread message reads the ones up to it.
            window.navigateSharedChat(.next)
            Self.expectCount(2, in: window)
            window.navigateSharedChat(.last)
            Self.expectCount(0, in: window)
            // Moving back never makes one unread again.
            window.navigateSharedChat(.first)
            Self.expectCount(0, in: window)

            // Closing keeps what was read; the next arrival counts alone.
            window.toggleSharedChatReader()
            #expect(!window.isSharedChatReaderOpen)
            Self.expectCount(0, in: window)
            let fifth = try message("Fifth")
            let sixth = try message("Sixth")
            window.updateSharedChat { $0.append([fifth, sixth]) }
            Self.expectCount(2, in: window)
            #expect(!window.isSharedChatReaderOpen)

            // Voice mode read one aloud: read in the reader too, once.
            window.markSharedChatMessageRead(fifth.id)
            Self.expectCount(1, in: window)
            window.markSharedChatMessageRead(fifth.id)
            window.markSharedChatMessageRead(UUID())
            Self.expectCount(1, in: window)

            // A new or loaded session forgets every message.
            window.resetSharedChat()
            Self.expectCount(0, in: window)
            #expect(window.sharedChat == ZenSharedChatReader())
            #expect(!window.isSharedChatReaderOpen)
            await runtime.shutdown()
        }
    }

    @Test("The count rises from a sub-agent tab, and the Chat button's action selects the conversation and opens the reader")
    func countsFromASubAgentTab() async throws {
        try await withRuntime { runtime, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            window.openSubAgentTab("agent-1")
            #expect(window.selectedTab == .subAgent("agent-1"))

            let one = try message("One")
            let two = try message("Two")
            window.updateSharedChat { $0.append([one, two]) }
            Self.expectCount(2, in: window)
            #expect(window.selectedTab == .subAgent("agent-1"))
            #expect(!window.isSharedChatReaderOpen)

            window.toggleSharedChatReader()
            #expect(window.selectedTab == .chat)
            #expect(window.isSharedChatReaderOpen)
            Self.expectCount(1, in: window)
            await runtime.shutdown()
        }
    }

    @Test("The count is assigned only when it changes: a message that leaves it as it is invalidates nothing")
    func assignedOnlyWhenItChanges() async throws {
        try await withRuntime { runtime, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            let count = ZenObservationCounter { _ = window.sharedChatUnreadCount }
            let reader = ZenObservationCounter { _ = window.sharedChat }
            let isOpen = ZenObservationCounter { _ = window.isSharedChatReaderOpen }

            // The operator's message changes the reader, not the count.
            let mine = try message("Mine", from: fixtureOperator)
            window.updateSharedChat { $0.append([mine]) }
            try await Task.sleep(for: .milliseconds(50))
            #expect(reader.count == 1)
            #expect(count.count == 0)

            // An unread message changes both; a second changes the count again.
            let unread = try message("Unread")
            let unreadToo = try message("Unread too")
            window.updateSharedChat { $0.append([unread]) }
            try await Task.sleep(for: .milliseconds(50))
            #expect(count.count == 1)
            window.updateSharedChat { $0.append([unreadToo]) }
            try await Task.sleep(for: .milliseconds(50))
            #expect(count.count == 2)
            Self.expectCount(2, in: window)

            // A change that is none (the reader is closed, nothing to move,
            // an unknown id, the same message again) assigns nothing.
            let before = (reader.count, count.count)
            window.navigateSharedChat(.next)
            window.markSharedChatMessageRead(UUID())
            window.updateSharedChat { $0.append([]) }
            try await Task.sleep(for: .milliseconds(50))
            #expect((reader.count, count.count) == before)

            // Opening reads one message: the count and the open bit change.
            window.toggleSharedChatReader()
            try await Task.sleep(for: .milliseconds(50))
            #expect(count.count == 3)
            #expect(isOpen.count == 1)
            Self.expectCount(1, in: window)

            // The open reader moves to a message that is already read: the
            // reader changes, the count and the open bit do not.
            window.navigateSharedChat(.first)
            try await Task.sleep(for: .milliseconds(50))
            #expect(count.count == 3)
            #expect(isOpen.count == 1)
            await runtime.shutdown()
        }
    }

    // MARK: - Helpers

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace: never the real `~/.zencode`.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-unread-count-\(UUID().uuidString)", isDirectory: true)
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
        body: @MainActor @Sendable (ZenAppRuntime, URL) async throws -> Void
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
            try await body(runtime, workspace)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
