//
//  AgentSharedChatCoordinatorTests+Observers.swift
//  ZenCODE
//
//  Tests for multi-observer ownership, bounded transcript replay and observer
//  detachment in AgentSharedChatCoordinator.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

extension AgentSharedChatCoordinatorTests {

    /// Two observers answering the same broadcast concurrently: exactly one
    /// claim is granted and the room records that single owner.
    @Test
    func twoObserversRacingOneTriggerProduceExactlyOneOwner() async throws {
        let room = "room-\(UUID().uuidString)"
        let chat = try await makeChat(roomID: room, agents: ["planner"])
        let coordinator = makeCoordinator(chat: chat, pollInterval: .seconds(60))
        let firstSubscription = await coordinator.observeSubscription(roomID: room)
        let secondSubscription = await coordinator.observeSubscription(roomID: room)
        let first = await Observation.make(stream: firstSubscription.events)
        let second = await Observation.make(stream: secondSubscription.events)

        try await chat.send(
            roomID: room,
            senderID: "planner",
            destination: .coordinator,
            text: "race me"
        )
        await coordinator.poll(roomID: room)
        let firstEvents = await first.wait(untilAtLeast: 1) { $0.contains { $0.autoTrigger != nil } }
        let secondEvents = await second.wait(untilAtLeast: 1) { $0.contains { $0.autoTrigger != nil } }
        let trigger = try #require(firstEvents.compactMap(\.autoTrigger).first)
        #expect(secondEvents.compactMap(\.autoTrigger).first == trigger)

        async let firstClaim = coordinator.resolveAutoTrigger(
            id: trigger.id,
            observation: firstSubscription,
            resolution: .started
        )
        async let secondClaim = coordinator.resolveAutoTrigger(
            id: trigger.id,
            observation: secondSubscription,
            resolution: .started
        )
        let claims = await [firstClaim, secondClaim]
        #expect(claims.filter { $0 == .acquired }.count == 1)

        let ownerID = await coordinator.claimedAutoTriggerOwnerID(roomID: room)
        let expectedOwnerID = claims[0] == .acquired
            ? firstSubscription.id
            : secondSubscription.id
        #expect(ownerID == expectedOwnerID)
        #expect(await coordinator.activeAutoTrigger(roomID: room)?.id == nil)
        await first.cancel()
        await second.cancel()
        await coordinator.stopAll()
    }

    // MARK: - Close

    @Test
    func detachingOneObserverKeepsTheOtherObserverAndRoomMonitorAlive() async throws {
        let room = "room-\(UUID().uuidString)"
        let chat = try await makeChat(roomID: room, agents: ["planner"])
        let coordinator = makeCoordinator(chat: chat, pollInterval: .seconds(60))
        let firstSubscription = await coordinator.observeSubscription(roomID: room)
        let secondSubscription = await coordinator.observeSubscription(roomID: room)
        let first = await Observation.make(stream: firstSubscription.events)
        let second = await Observation.make(stream: secondSubscription.events)

        await coordinator.detach(firstSubscription)
        #expect(await first.waitUntilFinished())
        #expect(await coordinator.isMonitoring(roomID: room))

        try await chat.send(
            roomID: room,
            senderID: "planner",
            destination: .coordinator,
            text: "the remaining observer is still live"
        )
        await coordinator.poll(roomID: room)
        let events = await second.wait(untilAtLeast: 1) {
            $0.contains { $0.renderedMessages?.map(\.text) == ["the remaining observer is still live"] }
        }
        #expect(events.contains {
            $0.renderedMessages?.map(\.text) == ["the remaining observer is still live"]
        })

        await coordinator.detach(secondSubscription)
        #expect(await second.waitUntilFinished())
    }
}

private extension AgentSharedChatCoordinatorEvent {
    var autoTrigger: AgentSharedChatAutoTrigger? {
        guard case let .autoTrigger(trigger) = self else { return nil }
        return trigger
    }

    var renderedMessages: [AgentSharedChat.Message]? {
        guard case let .messages(messages) = self else { return nil }
        return messages
    }
}
