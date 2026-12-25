//
//  ACPV2ReplayScopeTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  What lasts as long as the replay a `session/resume` asked for, up to its
//  answer, and what follows when it fails.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ACPV2ReplayScopeTests {
    private static let child = "s#agent_00000000-0000-0000-0000-00000000000a"
    private static let announcement = JSONValue.object([
        "sessionUpdate": .string("subagent_update"), "sessionId": .string(child), "title": .string("Worker"),
    ])

    private let transport = ACPWireRecordingTransport()

    private func makeWriter() async -> ACPWriter {
        let writer = ACPWriter(sink: transport.sink)
        await writer.use(.v2)
        return writer
    }

    /// Every message, as the kind of its update, or `result` or `error`.
    private var kinds: [String] {
        transport.decodedMessages.map { message in
            let update = (message["params"] as? [String: Any])?["update"] as? [String: Any]
            return update?["sessionUpdate"] as? String ?? (message["error"] == nil ? "result" : "error")
        }
    }

    /// Nothing is held back any more, but the request is not answered: another
    /// replay would take the markers of this one.
    @Test(arguments: [false, true])
    func aSessionTakesNoOtherReplayBeforeTheAnswer(fails: Bool) async {
        let writer = await makeWriter()
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.endReplay(sessionID: "s")
        #expect(await writer.beginReplay(sessionID: "s") == false)
        #expect(await writer.beginReplay(sessionID: "other"))
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement)
        if fails {
            await writer.failReplay(sessionID: "s", id: .number(1), error: .internalError("No"))
        } else {
            await writer.answerReplay(sessionID: "s", id: .number(1), result: .object([:]))
        }
        #expect(kinds == ["subagent_update", "replay_complete", fails ? "error" : "result"])
        #expect(await writer.beginReplay(sessionID: "s"))
    }

    /// The end of the session is the end of its replays too.
    @Test
    func aSessionThatEndedTakesAnotherReplay() async {
        let writer = await makeWriter()
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.endReplay(sessionID: "s")
        await writer.endSession("s")
        await writer.openSession("s")
        #expect(await writer.beginReplay(sessionID: "s"))
    }

    /// A child that is forgotten while its last messages are held back goes after
    /// them, and the next replay does not have it.
    @Test
    func aChildForgottenDuringAReplayGoesWithItsLastMessage() async {
        let writer = await makeWriter()
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement)
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.sendSessionUpdate(sessionID: Self.child, update: .object([
            "sessionUpdate": .string("notice"), "title": .string("Last"),
        ]))
        await writer.removeChildSession(Self.child)
        #expect(await writer.childAnnouncements["s"]?.contains(Self.child) == true)
        await writer.endReplay(sessionID: "s")
        // Announced again before the message that names it.
        #expect(kinds.dropFirst() == ["subagent_update", "replay_complete", "notice"])
        #expect(await writer.childAnnouncements["s"]?.contains(Self.child) == false)
        await writer.answerReplay(sessionID: "s", id: nil, result: .object([:]))

        let count = transport.messageCount
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.replayChildSessions(of: "s")
        #expect(transport.messageCount == count)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV2FailedResumeTests {
    private typealias Session = ACPV2PromptTestSession

    /// How a resume fails.
    enum Failure: CaseIterable, Sendable {
        /// Before it starts, without a replay and with one.
        case refused, refusedReplay
        /// Once its replay began.
        case interrupted
    }

    /// A second replay is refused until the first one is answered, not only while
    /// it holds the session back.
    @Test
    func aSecondReplayWaitsForTheAnswerOfTheFirst() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let writer = await client.bridge.writer
            #expect(await writer.beginReplay(sessionID: sessionID))
            await writer.endReplay(sessionID: sessionID)
            let refused = await client.request(
                "session/resume", client.setup(sessionID, ["replayFrom": ["type": "start"]])
            )
            #expect(client.transport.errorCode(id: refused) == -32600)
            await writer.answerReplay(sessionID: sessionID, id: nil, result: .object([:]))
            _ = try client.result(await client.request(
                "session/resume", client.setup(sessionID, ["replayFrom": ["type": "start"]])
            ))
        }
    }

    /// The client dropped what the children do, and what it can send for them,
    /// when it asked. After the error it is told again, and can cancel them.
    @Test(arguments: Failure.allCases)
    func aResumeThatFailsTellsWhatTheChildrenDo(failure: Failure) async throws {
        try await ACPV2ChildReplayTests.run(withAgent: "Worker") { session, agent in
            let child = session.childID(of: agent)
            let start = session.transport.messageCount
            let isRefused = failure != .interrupted
            let replays = failure != .refused
            let params: [String: JSONValue] = [
                "cwd": .string(isRefused ? "/elsewhere" : session.played.workspace.path),
                "replayFrom": replays ? .object(["type": .string("start")]) : .null,
            ]
            if isRefused {
                try await session.deliver("session/resume", id: .number(3), params: params).value
            } else {
                session.played.willSend("session/resume", id: 3, replays: true)
                let message = session.message("session/resume", id: .number(3), params: params)
                try await session.bridge.deliverAndFence(message, sessionID: session.sessionID).value
            }
            #expect(session.transport.errorCode(id: 3) == -32602)
            #expect(session.tree(from: start) == [
                "root: update Worker", "Worker: running", "root: mirror Worker running",
            ])
            let error = try #require(session.transport.decodedMessages.firstIndex { $0["error"] != nil })
            #expect(error == start, "nothing comes before the error")
            let current = try #require(session.updates("subagent_update").last { $0["title"] != nil })
            #expect((current["capabilities"] as? [String: Any])?["cancel"] != nil)

            try await session.cancel(child).value
            await session.waitForChild(child, from: start, line: "idle cancelled")
            try await ACPV2ChildReplayTests.resume(session, id: 4)
        }
    }

    /// A message reached the coordinator just before it failed, and the client
    /// reads it after the end of the turn: no turn will answer it, so a replay has
    /// none to repeat.
    @Test
    func aMessageNobodyAnswersIsNotReplayed() async throws {
        try await ACPV2ChildReplayTests.run(isAssistant: true) { session in
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lead = try await session.played.startCoordinator("Lead")
            turn.finish("Done")
            await handler.value
            let child = session.childID(of: lead)

            // The end of the turn reads the room first, and waits there, while the
            // snapshots tell the failure.
            let (reached, release) = (Gate(), Gate())
            session.played.room.holdNext(.read, reached: reached, until: release)
            try await session.played.send("One more thing", to: .direct([lead.agentID ?? ""]))
            lead.fail(AgentSharedChat.Error.unavailable)
            await reached.pass()
            await session.waitForChild(child, line: "idle error")
            await release.open()
            await session.transport.wait { session.trace(of: child).last?.hasSuffix("One more thing") == true }

            for id in 3...4 {
                let start = session.transport.messageCount
                try await ACPV2ChildReplayTests.resume(session, id: id)
                #expect(session.trace(of: child, from: start)
                    == ["replay_complete", ACPV2ChildReplayTests.notice, "idle error"])
            }
        }
    }
}

private extension ZenCODEACPBridge {
    /// Delivers `message`, a resume that replays the history, which runs up to its
    /// first suspension, and fences it.
    func deliverAndFence(_ message: [String: JSONValue], sessionID: String) throws -> Task<Void, Never> {
        let resume = try deliver(message)
        if let epoch = sessions[sessionID]?.epoch {
            invalidateLifecycleOperations(sessionID: sessionID, epoch: epoch)
        }
        return resume
    }
}
