//
//  ZenSharedChatReaderTests.swift
//  ZenAppSessionTests
//
//  The shared-chat reader without a window (the bound, the unread messages,
//  the selection, the header), and the observation supervisor over a real
//  coordinator (the recovery, its backoff, the room change, the stop, and the
//  chain of its busy declarations and operations).
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

// MARK: - Fixtures

/// A real room bus, its messages sent through the public API: an agent's
/// with `send`, the operator's through the bridge of a sub-agent runtime.
private struct ZenRoomFixture {
    static let roomID = "zen-reader-room"
    static let agentID = "agent-1"

    let runtime = DirectSubAgentRuntime(backendFactory: { ZenScriptedBackend() }, profileResolver: { _ in nil })

    func setUp() async throws -> AgentSharedChat {
        let chat = await runtime.sharedChat
        try await chat.registerCoordinator(roomID: Self.roomID)
        try await chat.registerAgent(id: Self.agentID, name: "Worker", roomID: Self.roomID)
        return chat
    }

    /// `count` messages of the agent for the operator.
    func agentMessages(_ count: Int, prefix: String = "Agent") async throws -> [AgentSharedChat.Message] {
        let chat = try await setUp()
        var messages: [AgentSharedChat.Message] = []
        for index in 0..<count {
            let delivery = try await chat.send(
                roomID: Self.roomID,
                senderID: Self.agentID,
                destination: .operator,
                text: "\(prefix) \(index)"
            )
            messages.append(delivery.message)
        }
        return messages
    }

    func operatorMessage(_ text: String) async throws -> AgentSharedChat.Message {
        _ = try await setUp()
        return try await runtime.sendSharedChatMessage(
            text: text,
            destination: .coordinator,
            rootSessionID: Self.roomID
        ).message
    }
}

// MARK: - Reader

@Suite
struct ZenSharedChatReaderTests {
    @Test("Messages are kept once per id, and append returns only the new ones")
    func deduplicates() async throws {
        let fixture = ZenRoomFixture()
        let messages = try await fixture.agentMessages(3)
        var reader = ZenSharedChatReader()
        #expect(reader.append(Array(messages.prefix(2))).map(\.id) == messages.prefix(2).map(\.id))
        #expect(reader.append([messages[1], messages[2], messages[2]]).map(\.id) == [messages[2].id])
        #expect(reader.append(messages).isEmpty)
        #expect(reader.messages.map(\.id) == messages.map(\.id))
        #expect(reader.unreadCount == 3)
    }







}

// MARK: - Observation supervisor

/// What the supervisor did, recorded by its environment.
private final class ZenObservationLog: Sendable {
    private let state = Mutex<(backoffs: [Int], busy: [Bool], detached: Int)>(([], [], 0))

    var backoffs: [Int] { state.withLock { $0.backoffs } }
    var busy: [Bool] { state.withLock { $0.busy } }
    var detached: Int { state.withLock { $0.detached } }

    func backoff(_ attempt: Int) { state.withLock { $0.backoffs.append(attempt) } }
    func declare(_ isBusy: Bool) { state.withLock { $0.busy.append(isBusy) } }
    func detach() { state.withLock { $0.detached += 1 } }
}

/// What the window answers the supervisor, changed by the test.
@MainActor
private final class ZenObservationSwitches {
    var mayRecover = true
    var isBusy = true
}

/// The calls of the chain a fake environment received, in the order they
/// reached it: the busy declarations and the operations run on the chain.
private final class ZenChainLog: Sendable {
    enum Entry: Equatable, Sendable {
        case busy(Bool)
        case operation(String)
    }

    private let state = Mutex<[Entry]>([])

    var entries: [Entry] { state.withLock { $0 } }

    func append(_ entry: Entry) { state.withLock { $0.append(entry) } }
}

/// Set by a test task on the main actor in the same step as its call of
/// ``ZenSharedChatObservation/serialized(_:)``, which takes its place on
/// the chain before it suspends: once set, the place is taken.
@MainActor
private final class ZenCallMark {
    private(set) var isCalled = false

    func mark() { isCalled = true }
}

@MainActor
@Suite
struct ZenSharedChatObservationTests {
    private static func coordinator() -> AgentSharedChatCoordinator {
        AgentSharedChatCoordinator(source: AgentSharedChatCoordinator.Source(
            drainCoordinatorMessages: { _ in [] },
            participants: { _ in [] },
            allRoomMessages: { _ in [] }
        ))
    }

    private static func supervisor(
        _ coordinator: AgentSharedChatCoordinator,
        log: ZenObservationLog
    ) -> ZenSharedChatObservation {
        ZenSharedChatObservation(environment: ZenSharedChatObservation.Environment(
            attach: { roomID in await coordinator.observeSubscription(roomID: roomID) },
            detach: { observation in
                log.detach()
                await coordinator.detach(observation)
            },
            setConsumerBusy: { isBusy, observation in
                log.declare(isBusy)
                await coordinator.setConsumerBusy(isBusy, observation: observation)
            },
            backoff: { attempt in log.backoff(attempt) }
        ))
    }




    /// A supervisor whose environment records the chain in `log`; every busy
    /// declaration of `true` waits at `hold` once recorded, so the test can
    /// keep the chain waiting.
    private static func chainSupervisor(
        _ coordinator: AgentSharedChatCoordinator,
        log: ZenChainLog,
        hold: ZenGate
    ) -> ZenSharedChatObservation {
        let supervisor = ZenSharedChatObservation(environment: ZenSharedChatObservation.Environment(
            attach: { roomID in await coordinator.observeSubscription(roomID: roomID) },
            detach: { observation in await coordinator.detach(observation) },
            setConsumerBusy: { isBusy, _ in
                log.append(.busy(isBusy))
                if isBusy {
                    await hold.pass()
                }
            },
            backoff: { _ in }
        ))
        supervisor.handlers = ZenSharedChatObservation.Handlers(
            consumerIsBusy: { false },
            didAttach: { _ in },
            handle: { _, _ in },
            mayRecover: { _ in false }
        )
        return supervisor
    }


}
