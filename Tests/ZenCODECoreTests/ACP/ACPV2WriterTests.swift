//
//  ACPV2WriterTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  What the ACP writer does on a v2 connection only: it cancels in the client
//  the requests nobody waits for anymore, and holds back the live messages of
//  a session while its history is being replayed.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

private extension ACPWriter {
    /// Starts a request inside the actor, so it is registered, written or held
    /// back, when this returns.
    func startRequest(
        _ method: String = "session/request_permission",
        sessionID: String = "s"
    ) -> Task<JSONValue?, Error> {
        Task.immediate {
            try await self.request(method: method, params: .object(["sessionId": .string(sessionID)]))
        }
    }

    /// Starts waiting for the end of a replay inside the actor.
    func startWaitingForReplayEnd(sessionID: String) -> Task<Void, Never> {
        Task.immediate { await self.waitForReplayEnd(sessionID: sessionID) }
    }

    func answer(_ id: JSONValue, _ result: String) {
        handleResponse(.object(["jsonrpc": .string("2.0"), "id": id, "result": .string(result)]))
    }
}

private extension ACPWireRecordingTransport {
    /// Every message written, as the text of its update, or its method and the
    /// id it names.
    var trace: [String] {
        decodedMessages.map { message in
            let params = message["params"] as? [String: Any]
            switch message["method"] as? String {
            case "session/update":
                let update = params?["update"] as? [String: Any]
                return update?["title"] as? String ?? "?"
            case "$/cancel_request":
                return "cancel \((params?["requestId"] as? NSNumber)?.intValue ?? -1)"
            case let method?:
                return "\(method) \((message["id"] as? NSNumber)?.intValue ?? -1)"
            case nil:
                return "?"
            }
        }
    }
}

/// An update both versions write as it is.
private func update(_ title: String) -> JSONValue {
    .object(["sessionUpdate": .string("session_info_update"), "title": .string(title)])
}

@Suite
struct ACPV2WriterTests {
    private let transport = ACPWireRecordingTransport()

    private func makeWriter(_ version: ACPProtocolVersion = .v2) async -> ACPWriter {
        let writer = ACPWriter(sink: transport.sink)
        await writer.use(version)
        return writer
    }

    // MARK: - Request cancellation

    @Test
    func cancelledRequestIsCancelledInTheClientOnce() async throws {
        let writer = await makeWriter()
        let request = await writer.startRequest()
        request.cancel()
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        // The client may still answer: it changes nothing.
        await writer.answer(.number(1), "late")

        #expect(transport.trace == ["session/request_permission 1", "cancel 1"])
        // The id keeps its type.
        let cancellation = try #require(transport.decodedMessages.last)
        #expect(cancellation["id"] == nil)
        let requestID = (cancellation["params"] as? [String: Any])?["requestId"]
        #expect(requestID is NSNumber)
    }

    @Test
    func v1NeverWritesTheCancellation() async throws {
        let writer = await makeWriter(.v1)
        let request = await writer.startRequest()
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(transport.trace == ["session/request_permission 1"])
    }

    /// The answer, the cancellation, and the end of the transport race: one of
    /// them ends each request, and the client is told of a cancellation only
    /// when that is what ended it.
    @Test
    func answerCancellationAndCloseRaceForARequest() async throws {
        for round in 0..<150 {
            let transport = ACPWireRecordingTransport()
            let writer = ACPWriter(sink: transport.sink)
            await writer.use(.v2)
            let request = await writer.startRequest()
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await writer.answer(.number(1), "answer") }
                group.addTask { request.cancel() }
                if round.isMultiple(of: 2) {
                    group.addTask { await writer.close() }
                }
            }
            let outcome = await request.result
            await writer.close()

            let expected: [String]
            do {
                #expect(try outcome.get() == .string("answer"))
                expected = ["session/request_permission 1"]
            } catch is CancellationError {
                expected = ["session/request_permission 1", "cancel 1"]
            } catch {
                #expect(error is ACPError)
                expected = ["session/request_permission 1"]
            }
            #expect(transport.trace == expected)
        }
    }

    @Test
    func nothingIsWrittenAfterClose() async throws {
        let writer = await makeWriter()
        let request = await writer.startRequest()
        await writer.close()
        request.cancel()
        await #expect(throws: ACPError.self) { try await request.value }
        await #expect(throws: ACPError.self) { try await writer.startRequest().value }
        await writer.sendReplayUpdate(sessionID: "s", update: update("replayed"))
        await writer.sendSessionUpdate(sessionID: "s", update: update("live"))
        #expect(transport.trace == ["session/request_permission 1"])
    }

    @Test
    func v2AnswerMatchesTheIDByValueAndType() async throws {
        let writer = await makeWriter()
        let request = await writer.startRequest()
        await writer.answer(.string("1"), "another request")
        await writer.answer(.number(1), "answer")
        #expect(try await request.value == .string("answer"))
    }

    // MARK: - Replay

    @Test
    func replayHoldsLiveMessagesInArrivalOrder() async throws {
        let writer = await makeWriter()
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.sendSessionUpdate(sessionID: "s", update: update("live 1"))
        await writer.sendReplayUpdate(sessionID: "s", update: update("replayed 1"))
        let request = await writer.startRequest()
        await writer.sendCustomNotification(
            method: "_zencode/usage/subscription",
            params: .object(["sessionId": .string("s")])
        )
        await writer.sendSessionUpdate(sessionID: "s", update: update("live 2"))
        // Another session is not held back.
        await writer.sendSessionUpdate(sessionID: "other", update: update("other"))
        let otherRequest = await writer.startRequest("elicitation/create", sessionID: "other")
        await writer.sendReplayUpdate(sessionID: "s", update: update("replayed 2"))
        // Nobody asked the client yet, so this answers nothing.
        await writer.answer(.number(1), "early")

        let replayed = ["replayed 1", "other", "elicitation/create 2", "replayed 2"]
        #expect(transport.trace == replayed)

        await writer.endReplay(sessionID: "s")
        let released = replayed + [
            "live 1", "session/request_permission 1", "_zencode/usage/subscription -1", "live 2"
        ]
        #expect(transport.trace == released)

        await writer.sendSessionUpdate(sessionID: "s", update: update("live 3"))
        #expect(transport.trace == released + ["live 3"])
        await writer.answer(.number(1), "answer")
        await writer.answer(.number(2), "other answer")
        #expect(try await request.value == .string("answer"))
        #expect(try await otherRequest.value == .string("other answer"))
    }

    @Test
    func overlappingReplayOfASessionIsRefused() async {
        let writer = await makeWriter()
        #expect(await writer.beginReplay(sessionID: "s"))
        #expect(await writer.beginReplay(sessionID: "s") == false)
        #expect(await writer.beginReplay(sessionID: "other"))
        // The refused one did not interrupt the first.
        await writer.sendSessionUpdate(sessionID: "s", update: update("live"))
        #expect(transport.trace.isEmpty)
        await writer.endReplay(sessionID: "s")
        #expect(transport.trace == ["live"])
        #expect(await writer.beginReplay(sessionID: "s"))
    }

    @Test
    func requestCancelledWhileHeldBackIsNeverWritten() async throws {
        let writer = await makeWriter()
        #expect(await writer.beginReplay(sessionID: "s"))
        let request = await writer.startRequest()
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        await writer.endReplay(sessionID: "s")
        #expect(transport.trace.isEmpty)
    }

    @Test
    func discardedReplayDropsWhatItHeldBack() async throws {
        let writer = await makeWriter()
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.sendSessionUpdate(sessionID: "s", update: update("dropped"))
        let request = await writer.startRequest()
        await writer.discardReplay(sessionID: "s")
        let error = await #expect(throws: ACPError.self) { try await request.value }
        #expect(error?.code == -32002)
        #expect(transport.trace.isEmpty)

        await writer.sendSessionUpdate(sessionID: "s", update: update("live"))
        #expect(transport.trace == ["live"])
    }

    @Test
    func closeReleasesEverythingAReplayHoldsBack() async throws {
        let writer = await makeWriter()
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.sendSessionUpdate(sessionID: "s", update: update("dropped"))
        let request = await writer.startRequest()
        let waiter = await writer.startWaitingForReplayEnd(sessionID: "s")
        await writer.close()
        await #expect(throws: ACPError.self) { try await request.value }
        await waiter.value
        await writer.endReplay(sessionID: "s")
        #expect(transport.trace.isEmpty)
    }

    @Test
    func replayEndIsAwaited() async {
        let writer = await makeWriter()
        // Nothing to wait for.
        await writer.waitForReplayEnd(sessionID: "s")
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.sendSessionUpdate(sessionID: "s", update: update("held back"))
        let closing = await writer.startWaitingForReplayEnd(sessionID: "s")
        let answer = Task {
            await closing.value
            await writer.sendResultIfRequest(id: .number(9), result: .object([:]))
        }
        await writer.sendReplayUpdate(sessionID: "s", update: update("replayed"))
        await writer.endReplay(sessionID: "s")
        await answer.value
        #expect(transport.trace == ["replayed", "held back", "?"])
    }

    @Test
    func v1ReplayHoldsNothingBack() async throws {
        let writer = await makeWriter(.v1)
        #expect(await writer.beginReplay(sessionID: "s"))
        #expect(await writer.beginReplay(sessionID: "s"))
        await writer.sendSessionUpdate(sessionID: "s", update: update("live"))
        await writer.sendReplayUpdate(sessionID: "s", update: update("replayed"))
        let request = await writer.startRequest()
        #expect(transport.trace == ["live", "replayed", "session/request_permission 1"])
        // A v1 client may answer with the id as text.
        await writer.answer(.string("1"), "answer")
        #expect(try await request.value == .string("answer"))
        await writer.endReplay(sessionID: "s")
        #expect(transport.messageCount == 3)
    }

    // MARK: - Ended sessions

    /// The client was told that the session ended: what is still on its way
    /// never reaches it, and nobody waits for an answer that cannot come.
    @Test(.timeLimit(.minutes(1)))
    func anEndedSessionWritesNothingUntilItIsOpenedAgain() async throws {
        let writer = await makeWriter()
        let asked = await writer.startRequest()
        #expect(await writer.beginReplay(sessionID: "s"))
        let held = await writer.startRequest()
        let replayEnd = await writer.startWaitingForReplayEnd(sessionID: "s")
        await writer.sendSessionUpdate(sessionID: "s", update: update("held"))
        await writer.endSession("s")
        #expect(transport.trace == ["session/request_permission 1", "cancel 1"])
        // Both already ended: these only keep a failure from waiting for ever.
        asked.cancel()
        held.cancel()
        await #expect(throws: CancellationError.self) { try await asked.value }
        await #expect(throws: CancellationError.self) { try await held.value }

        await writer.sendSessionUpdate(sessionID: "s", update: update("late"))
        await writer.sendReplayUpdate(sessionID: "s", update: update("late"))
        await writer.sendCustomNotification(method: "_late", params: .object(["sessionId": .string("s")]))
        await writer.endReplay(sessionID: "s")
        await replayEnd.value
        let late = await writer.startRequest()
        late.cancel()
        await #expect(throws: ACPError.self) { try await late.value }
        #expect(transport.trace.count == 2)

        await writer.sendSessionUpdate(sessionID: "other", update: update("other"))
        await writer.openSession("s")
        await writer.sendSessionUpdate(sessionID: "s", update: update("again"))
        #expect(transport.trace.dropFirst(2) == ["other", "again"])
    }

    @Test
    func aV1SessionIsNeverEnded() async {
        let writer = await makeWriter(.v1)
        await writer.endSession("s")
        await writer.sendSessionUpdate(sessionID: "s", update: update("still"))
        #expect(transport.trace == ["still"])
    }
}
