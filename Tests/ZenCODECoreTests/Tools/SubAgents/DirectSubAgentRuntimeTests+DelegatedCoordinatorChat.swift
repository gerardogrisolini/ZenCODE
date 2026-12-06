//
//  DirectSubAgentRuntimeTests+DelegatedCoordinatorChat.swift
//  ZenCODE
//
//  The routing of the live chat while a delegated coordinator is active:
//  `agent.message` with `to: "coordinator"` from a sub-agent of the delegate
//  reaches the delegate's mailbox and not the root's, and the delegate's direct
//  reply to the sub-agent is what its `awaitReply` call returns. The delegate
//  itself, the agents the root created, and every sub-agent once the delegate
//  is no longer active still address the root. A direct message of the delegate
//  to a closed agent is refused before delivery, as it is for the root.
//
//  When the delegate's role really ends (closed, failed, interrupted), a
//  sub-agent's message sent while its sub-agents are being closed reaches the
//  root, a message for the failed delegate stays in its mailbox without
//  replacing its error, and a sub-agent awaiting its reply stops waiting
//  cleanly. The root's `agent.wait` ignores the delegate's mailbox, and a
//  sub-agent's message wakes an idle delegate.
//
//  The delegate and its sub-agents are created through the delegate's own
//  executor; a sub-agent's calls are the borrowed ones of its sender ID.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {
    private static let chatRoomID = "root"
    private static let delegateName = "lead"
    private static let scoutName = "scout"

    /// An active delegated coordinator with one sub-agent, in a root whose
    /// coordinator has joined the chat room. Both agents have a blocked turn:
    /// each is `.running`, so the delegate's mailbox is never drained behind
    /// the test's back and the sub-agent may await a reply.
    private struct DelegatedChatScene {
        let fixture: DelegatedCoordinatorFixture
        let delegate: DirectSubAgentRuntime.AgentSnapshot
        let executor: DelegatedCoordinatorExecutor
        let scout: DirectSubAgentRuntime.AgentSnapshot
        let sharedChat: AgentSharedChat

        var rootCoordinatorID: String { AgentSharedChat.coordinatorID(for: DirectSubAgentRuntimeTests.chatRoomID) }

        /// Runs `agent.message` with `arguments` as the sub-agent.
        func scoutMessages(_ arguments: [String: Any]) async throws -> String {
            try await executeBorrowedTool("agent.message", arguments, as: scout.id, in: fixture)
        }

        /// Removes and returns the messages in the mailbox of `participantID`.
        func drain(_ participantID: String) async -> [AgentSharedChat.Message] {
            await sharedChat.drain(
                roomID: DirectSubAgentRuntimeTests.chatRoomID,
                participantID: participantID,
                limit: AgentSharedChat.maximumMessagesPerInjectedPrompt
            )
        }

        func hasPendingMessages(_ participantID: String) async -> Bool {
            await sharedChat.hasPendingMessages(
                roomID: DirectSubAgentRuntimeTests.chatRoomID,
                participantID: participantID
            )
        }
    }

    private static func withDelegatedChatScene(
        _ operation: (DelegatedChatScene) async throws -> Void
    ) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let backend = CapturingSubAgentRuntimeBackend(blocksPrompts: true)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                backend: backend
            )
            let delegate = try await createDelegatedCoordinator(
                in: fixture,
                name: delegateName,
                ["prompt": .string("Coordinate")]
            )
            await backend.waitUntilSentPromptCount(1)
            let executor = try await makeDelegatedCoordinatorExecutor(in: fixture)
            _ = try await executor.run("agent.create", ["agents": [[
                "name": scoutName,
                "profileRole": "planner",
                "complexity": 3,
                "prompt": "Investigate",
            ]]])
            await backend.waitUntilSentPromptCount(2)
            let scout = try #require(await fixture.runtime.snapshots().first { $0.name == scoutName })
            #expect(scout.parentAgentID == delegate.id)
            let sharedChat = await fixture.runtime.sharedChat
            try await sharedChat.registerCoordinator(roomID: chatRoomID)

            let scene = DelegatedChatScene(
                fixture: fixture,
                delegate: delegate,
                executor: executor,
                scout: scout,
                sharedChat: sharedChat
            )
            do {
                try await operation(scene)
            } catch {
                await executor.shutdown()
                await fixture.runtime.shutdown()
                throw error
            }
            await executor.shutdown()
            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Sub-agent of the delegate

    @Test
    func aSubAgentMessagingTheCoordinatorReachesTheDelegateAndNotTheRoot() async throws {
        try await Self.withDelegatedChatScene { scene in
            _ = try await scene.scoutMessages([
                "to": "coordinator",
                "message": "Which API do I use?",
            ])

            // The root's mailbox stays empty, whichever way it is read.
            #expect(!(await scene.hasPendingMessages(scene.rootCoordinatorID)))
            #expect(await scene.fixture.runtime.drainCoordinatorSharedChatMessages(rootSessionID: Self.chatRoomID).isEmpty)

            // The delegate holds the one message, from the sub-agent, for it alone.
            #expect(await scene.hasPendingMessages(scene.delegate.id))
            let received = await scene.drain(scene.delegate.id)
            #expect(received.count == 1)
            #expect(received.first?.sender.id == scene.scout.id)
            #expect(received.first?.recipientIDs == [scene.delegate.id])
            #expect(received.first?.text == "Which API do I use?")
        }
    }

    @Test
    func theDeliverySummaryNamesTheDelegateAsAnAgentRecipient() async throws {
        try await Self.withDelegatedChatScene { scene in
            let output = try await scene.scoutMessages([
                "to": "coordinator",
                "message": "Status?",
            ])

            // The recipient is the delegate, qualified as an agent with its
            // ID; the root coordinator's own identity is `Coordinator (id: …)`.
            #expect(output == "Delivered live message to Agent (id: \(scene.delegate.id), name: \(Self.delegateName)).")
            #expect(!output.contains("Coordinator (id:"))
        }
    }

    @Test
    func aSubAgentAwaitingTheCoordinatorGetsTheDelegatesDirectReply() async throws {
        try await Self.withDelegatedChatScene { scene in
            let delegateID = scene.delegate.id
            let scoutID = scene.scout.id
            let fixture = scene.fixture

            // The observation exists before the sub-agent sends: a delivery to
            // the delegate's mailbox can never be missed, and the stream ends
            // with the call, so a misrouted message fails the test instead of
            // hanging it.
            let (deliveries, deliveryContinuation) = AsyncStream<Void>.makeStream()
            let observation = scene.sharedChat.deliverySignal.observe(participantID: delegateID) {
                deliveryContinuation.yield()
            }
            defer { scene.sharedChat.deliverySignal.cancel(observation) }

            let waiting = Task {
                defer { deliveryContinuation.finish() }
                return try await executeBorrowedTool(
                    "agent.message",
                    [
                        "to": "coordinator",
                        "message": "Which API do I use?",
                        "awaitReply": true,
                        "replyTimeoutSeconds": 30,
                    ],
                    as: scoutID,
                    in: fixture
                )
            }
            var iterator = deliveries.makeAsyncIterator()
            try #require(
                await iterator.next() != nil,
                "The message did not reach the delegate's mailbox"
            )

            // The delegate reads its mailbox, then answers the sub-agent by ID
            // through its own executor.
            let question = await scene.drain(delegateID)
            #expect(question.map(\.sender.id) == [scoutID])
            let sent = try await scene.executor.run("agent.message", [
                "id": scoutID,
                "message": "Use the v2 API",
            ])
            #expect(sent == "Delivered live message to Agent (id: \(scoutID), name: \(Self.scoutName)).")

            let output = try await waiting.value
            #expect(output.hasPrefix(
                "Delivered live message to Agent (id: \(delegateID), name: \(Self.delegateName)).\n\n"
                    + "[Live chat reply received while you were waiting]\n"
            ))
            #expect(output.contains("Use the v2 API"))
            // Nothing reached the root, and the reply was consumed by the wait.
            #expect(!(await scene.hasPendingMessages(scene.rootCoordinatorID)))
            #expect(!(await scene.hasPendingMessages(scoutID)))
        }
    }

    // MARK: - Delegate and root's own agents

    @Test
    func theDelegateMessagingTheCoordinatorReachesTheRoot() async throws {
        try await Self.withDelegatedChatScene { scene in
            let output = try await scene.executor.run("agent.message", [
                "to": "coordinator",
                "message": "The plan is ready",
            ])

            #expect(output == "Delivered live message to Coordinator (id: \(scene.rootCoordinatorID)).")
            let received = await scene.fixture.runtime.drainCoordinatorSharedChatMessages(rootSessionID: Self.chatRoomID)
            #expect(received.count == 1)
            #expect(received.first?.sender.id == scene.delegate.id)
            #expect(received.first?.text == "The plan is ready")
            // Not to itself, and not to its sub-agent.
            #expect(!(await scene.hasPendingMessages(scene.delegate.id)))
            #expect(!(await scene.hasPendingMessages(scene.scout.id)))
        }
    }

    @Test
    func anAgentTheRootCreatedBeforeTheDelegateStillReachesTheRoot() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            // The root's agent finishes its turn, which releases its taskless
            // reservation of the root: only then may the root delegate.
            let fixture = await makeDelegatedCoordinatorFixture(workingDirectory: workingDirectory)
            _ = try await fixture.runtime.createAgents(
                arguments: [
                    "name": .string("root-worker"),
                    "profile": .string("Developer"),
                    "prompt": .string("Work"),
                ],
                workingDirectory: workingDirectory,
                parentAllowedToolNames: nil,
                rootSessionID: Self.chatRoomID
            )
            let worker = try #require(await fixture.runtime.snapshots().first)
            await fixture.runtime.waitForDirectSubAgentTestWorkLoops(agentID: worker.id)
            try await fixture.runtime.sharedChat.registerCoordinator(roomID: Self.chatRoomID)
            let delegate = try await createDelegatedCoordinator(in: fixture, name: Self.delegateName)
            #expect(worker.parentAgentID == nil)

            let output = try await executeBorrowedTool(
                "agent.message",
                ["to": "coordinator", "message": "Done"],
                as: worker.id,
                in: fixture
            )

            let rootCoordinatorID = AgentSharedChat.coordinatorID(for: Self.chatRoomID)
            #expect(output == "Delivered live message to Coordinator (id: \(rootCoordinatorID)).")
            let received = await fixture.runtime.drainCoordinatorSharedChatMessages(rootSessionID: Self.chatRoomID)
            #expect(received.count == 1)
            #expect(received.first?.sender.id == worker.id)
            #expect(received.first?.recipientIDs == [rootCoordinatorID])
            #expect(
                !(await fixture.runtime.sharedChat.hasPendingMessages(
                    roomID: Self.chatRoomID,
                    participantID: delegate.id
                ))
            )

            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Delegate no longer active

    @Test
    func aSubAgentMessagingTheCoordinatorReachesTheRootOnceTheDelegateIsNoLongerActive() async throws {
        try await Self.withDelegatedChatScene { scene in
            // The delegate fails. Only its status changes: how its sub-agents
            // end with it is the business of the end of the role, not of the
            // chat, which here must only find the delegate inactive.
            await scene.fixture.runtime.mutateAgent(scene.delegate.id) { $0.status = .failed }
            #expect(await scene.fixture.runtime.activeDelegatedCoordinator(rootSessionID: Self.chatRoomID) == nil)

            let output = try await scene.scoutMessages([
                "to": "coordinator",
                "message": "Anyone there?",
            ])

            #expect(output == "Delivered live message to Coordinator (id: \(scene.rootCoordinatorID)).")
            let received = await scene.fixture.runtime.drainCoordinatorSharedChatMessages(rootSessionID: Self.chatRoomID)
            #expect(received.count == 1)
            #expect(received.first?.sender.id == scene.scout.id)
            #expect(received.first?.text == "Anyone there?")
            #expect(!(await scene.hasPendingMessages(scene.delegate.id)))
        }
    }

    /// `byFailure`: the delegate's turn fails; otherwise the root closes it.
    /// Either way its role ends for real: its first sub-agent is closed while
    /// the scout is still open, and the scout's message, sent at that moment,
    /// reaches the root.
    @Test(arguments: [false, true])
    func aSubAgentMessagingTheCoordinatorWhileTheDelegateEndsReachesTheRoot(byFailure: Bool) async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let hook = OneShotAsyncHook()
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                backend: CapturingSubAgentRuntimeBackend(onShutdown: { await hook.fire() }),
                coordinatorBackend: CapturingSubAgentRuntimeBackend(failsPrompts: byFailure)
            )
            let scene = try await Self.endingDelegateScene(in: fixture)
            let delivery = AsyncValueBox<String>()
            await hook.arm {
                do {
                    await delivery.store(try await executeBorrowedTool(
                        "agent.message",
                        ["to": "coordinator", "message": "Anyone there?"],
                        as: scene.scout.id,
                        in: fixture
                    ))
                } catch {
                    await delivery.store("Not delivered: \(error)")
                }
            }

            try await Self.endDelegate(scene.delegate, of: fixture, byFailure: byFailure)

            let rootCoordinatorID = AgentSharedChat.coordinatorID(for: Self.chatRoomID)
            #expect(await delivery.value == "Delivered live message to Coordinator (id: \(rootCoordinatorID)).")
            let received = await fixture.runtime.drainCoordinatorSharedChatMessages(rootSessionID: Self.chatRoomID)
            #expect(received.count == 1)
            #expect(received.first?.sender.id == scene.scout.id)
            #expect(received.first?.text == "Anyone there?")
            #expect(await fixture.runtime.agents[scene.scout.id]?.status == .closed)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: Self.chatRoomID) == nil)

            await fixture.runtime.shutdown()
        }
    }

    @Test
    func aMessageForAFailedDelegateStaysInItsMailboxAndLeavesItsErrorAlone() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let hook = OneShotAsyncHook()
            let coordinatorBackend = CapturingSubAgentRuntimeBackend(failsPrompts: true)
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                backend: CapturingSubAgentRuntimeBackend(onShutdown: { await hook.fire() }),
                coordinatorBackend: coordinatorBackend
            )
            let scene = try await Self.endingDelegateScene(in: fixture)
            let delegateID = scene.delegate.id
            let failure = DirectSubAgentRuntimeError.agentNotFound("intentional failure").localizedDescription
            // While its failure closes its sub-agents, the delegate is still in
            // the room: the scout's direct message reaches its mailbox, and
            // the drain that the delivery wakes runs.
            let observed = AsyncValueBox<(delivery: String, pending: Bool, latestError: String?)>()
            await hook.arm {
                let delivery = (try? await executeBorrowedTool(
                    "agent.message",
                    ["id": delegateID, "message": "Still there?"],
                    as: scene.scout.id,
                    in: fixture
                )) ?? "Not delivered"
                await fixture.runtime.drainSharedChatMailbox(for: delegateID)
                await observed.store((
                    delivery: delivery,
                    pending: await fixture.runtime.sharedChat.hasPendingMessages(
                        roomID: Self.chatRoomID,
                        participantID: delegateID
                    ),
                    latestError: await fixture.runtime.agents[delegateID]?.latestError
                ))
            }

            try await Self.endDelegate(scene.delegate, of: fixture, byFailure: true)

            let state = try #require(await observed.value)
            #expect(state.delivery == "Delivered live message to Agent (id: \(delegateID), name: \(Self.delegateName)).")
            // Not drained into a prompt the failed delegate refuses: the
            // message stayed in its mailbox, and its error is its failure.
            #expect(state.pending)
            #expect(state.latestError == failure)
            let delegate = try #require(await fixture.runtime.agents[delegateID])
            #expect(delegate.status == .failed)
            #expect(delegate.latestError == failure)
            #expect(delegate.pendingPrompts.isEmpty)
            #expect(await coordinatorBackend.sentPromptCount() == 1)

            await fixture.runtime.shutdown()
        }
    }

    // MARK: - Waits across the end of the delegate

    /// `byInterruption`: the root session is interrupted; otherwise the root
    /// closes the delegate.
    @Test(arguments: [false, true])
    func aSubAgentAwaitingTheDelegateStopsWaitingCleanlyWhenTheDelegateEnds(byInterruption: Bool) async throws {
        try await Self.withDelegatedChatScene { scene in
            let fixture = scene.fixture
            let delegateID = scene.delegate.id
            let scoutID = scene.scout.id
            let (deliveries, deliveryContinuation) = AsyncStream<Void>.makeStream()
            let observation = scene.sharedChat.deliverySignal.observe(participantID: delegateID) {
                deliveryContinuation.yield()
            }
            defer { scene.sharedChat.deliverySignal.cancel(observation) }
            let waiting = Task {
                defer { deliveryContinuation.finish() }
                return try await executeBorrowedTool(
                    "agent.message",
                    [
                        "to": "coordinator",
                        "message": "Which API do I use?",
                        "awaitReply": true,
                        "replyTimeoutSeconds": 60,
                    ],
                    as: scoutID,
                    in: fixture
                )
            }
            var iterator = deliveries.makeAsyncIterator()
            try #require(
                await iterator.next() != nil,
                "The message did not reach the delegate's mailbox"
            )

            if byInterruption {
                await fixture.runtime.interruptAgents(rootSessionID: Self.chatRoomID)
            } else {
                _ = try await fixture.runtime.execute(
                    rootSessionID: Self.chatRoomID,
                    toolCall: directToolCall(name: "agent.close", arguments: ["id": delegateID]),
                    workingDirectory: fixture.workingDirectory,
                    allowedToolNames: nil
                )
            }

            // The scout was closed with the delegate's role: its wait ends at
            // once, with no error and no reply.
            let output = try await waiting.value
            #expect(output == "Delivered live message to Agent (id: \(delegateID), name: \(Self.delegateName)).\n\n"
                + DirectSubAgentRuntime.sharedChatReplySenderStoppedText)
            #expect(await fixture.runtime.agents[scoutID]?.status == .closed)
        }
    }

    @Test
    func theRootsWaitDoesNotReturnEarlyForAMessageInTheDelegatesMailbox() async throws {
        try await Self.withDelegatedChatScene { scene in
            let fixture = scene.fixture
            let delegateID = scene.delegate.id
            _ = try await scene.scoutMessages([
                "to": "coordinator",
                "message": "Which API do I use?",
            ])
            #expect(await scene.hasPendingMessages(delegateID))

            let waiting = Task {
                try await fixture.runtime.execute(
                    rootSessionID: Self.chatRoomID,
                    toolCall: directToolCall(
                        name: "agent.wait",
                        arguments: ["id": delegateID, "timeoutSeconds": 60]
                    ),
                    workingDirectory: fixture.workingDirectory,
                    allowedToolNames: nil
                )
            }
            // The wait probed the root's mailbox and suspended: the message
            // in the delegate's mailbox is not the root's.
            await fixture.runtime.waitUntilSuspendedWakeWaiters()
            _ = try await fixture.runtime.execute(
                rootSessionID: Self.chatRoomID,
                toolCall: directToolCall(name: "agent.close", arguments: ["id": delegateID]),
                workingDirectory: fixture.workingDirectory,
                allowedToolNames: nil
            )

            let output = try await waiting.value
            #expect(!output.contains(DirectSubAgentRuntime.liveChatMessagesWaitingNotice))
            #expect(!output.hasPrefix("Timed out"))
            #expect(output.contains("- \(delegateID) name=\(Self.delegateName) status=closed"))
        }
    }

    @Test
    func aSubAgentMessagingTheCoordinatorWakesAnIdleDelegate() async throws {
        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            let coordinatorBackend = CapturingSubAgentRuntimeBackend()
            let fixture = await makeDelegatedCoordinatorFixture(
                workingDirectory: workingDirectory,
                coordinatorBackend: coordinatorBackend
            )
            let delegate = try await createDelegatedCoordinator(
                in: fixture,
                name: Self.delegateName,
                ["prompt": .string("Coordinate")]
            )
            await fixture.runtime.waitForDirectSubAgentTestWorkLoops(agentID: delegate.id)
            #expect(await fixture.runtime.agents[delegate.id]?.status == .idle)
            #expect(await coordinatorBackend.sentPromptCount() == 1)
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": Self.scoutName, "profileRole": "planner", "complexity": 3]]],
                as: delegate.id,
                in: fixture
            )
            let scout = try #require(await fixture.runtime.snapshots().first { $0.name == Self.scoutName })

            let output = try await executeBorrowedTool(
                "agent.message",
                ["to": "coordinator", "message": "I need a decision"],
                as: scout.id,
                in: fixture
            )

            #expect(output == "Delivered live message to Agent (id: \(delegate.id), name: \(Self.delegateName)).")
            // The delegate's mailbox drain gives it the message as its next prompt.
            await coordinatorBackend.waitUntilSentPromptCount(2)
            let prompt = try #require(await coordinatorBackend.sentPromptTexts().last)
            #expect(prompt.hasPrefix("[Live chat messages]\n"))
            #expect(prompt.contains("I need a decision"))
            #expect(prompt.contains(scout.id))
            await fixture.runtime.waitForDirectSubAgentTestWorkLoops(agentID: delegate.id)
            #expect(await fixture.runtime.activeDelegatedCoordinator(rootSessionID: Self.chatRoomID)?.id == delegate.id)

            await fixture.runtime.shutdown()
        }
    }

    /// An idle delegate with two idle sub-agents without a task, `probe` then
    /// the scout, whose turns ended, in a root whose coordinator has joined
    /// the room. When the delegate's role ends the probe is closed first,
    /// while the scout is still open.
    private static func endingDelegateScene(
        in fixture: DelegatedCoordinatorFixture
    ) async throws -> (delegate: DirectSubAgentRuntime.AgentSnapshot, scout: DirectSubAgentRuntime.AgentSnapshot) {
        try await fixture.runtime.sharedChat.registerCoordinator(roomID: chatRoomID)
        let delegate = try await createDelegatedCoordinator(in: fixture, name: delegateName)
        // Created one at a time, in the order the end of the role closes them:
        // an open sub-agent without a task holds the delegate's taskless
        // reservation until its turn ends.
        for name in ["probe", scoutName] {
            _ = try await executeBorrowedTool(
                "agent.create",
                ["agents": [["name": name, "profileRole": "planner", "complexity": 3, "prompt": "Look around"]]],
                as: delegate.id,
                in: fixture
            )
            await fixture.runtime.waitForDirectSubAgentTestWorkLoops()
        }
        let scout = try #require(await fixture.runtime.snapshots().first { $0.name == scoutName })
        return (delegate, scout)
    }

    /// Ends the role of `delegate`: its turn fails (`byFailure`), or the root
    /// closes it.
    private static func endDelegate(
        _ delegate: DirectSubAgentRuntime.AgentSnapshot,
        of fixture: DelegatedCoordinatorFixture,
        byFailure: Bool
    ) async throws {
        if byFailure {
            let loop = try #require(
                try await fixture.runtime.queuePromptCapturingWorkLoop("Coordinate", for: delegate.id)
            )
            await loop.value
        } else {
            _ = try await fixture.runtime.execute(
                rootSessionID: chatRoomID,
                toolCall: directToolCall(name: "agent.close", arguments: ["id": delegate.id]),
                workingDirectory: fixture.workingDirectory,
                allowedToolNames: nil
            )
        }
    }

    // MARK: - Early validation of the delegate's direct messages

    @Test
    func aDirectMessageOfTheDelegateToAClosedAgentIsRefusedBeforeDelivery() async throws {
        try await Self.withDelegatedChatScene { scene in
            _ = try await scene.executor.run("agent.close", ["id": scene.scout.id])
            #expect(await scene.fixture.runtime.snapshots().first { $0.id == scene.scout.id }?.status == .closed)

            do {
                _ = try await scene.executor.run("agent.message", [
                    "id": scene.scout.id,
                    "message": "Are you still there?",
                ])
                Issue.record("The delegate messaged a closed agent")
            } catch DirectSubAgentRuntimeError.agentClosed(let name) {
                // The runtime's own check, which names the agent: the bus
                // would only have reported an unknown participant.
                #expect(name == Self.scoutName)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
            #expect(await scene.sharedChat.messages(roomID: Self.chatRoomID).isEmpty)
        }
    }
}
