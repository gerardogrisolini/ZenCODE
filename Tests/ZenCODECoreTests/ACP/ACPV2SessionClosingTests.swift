//
//  ACPV2SessionClosingTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The end of an ACP v2 session: what `session/close` and `session/delete` keep
//  of the work they cancel, what the client receives and in which order, and
//  what every other request of the same id finds meanwhile.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SessionClosingTests {
    private typealias Client = ACPV2SetupConnection

    private static var replay: [String: Any] { ["replayFrom": ["type": "start"]] }

    private static func messageIDs(_ updates: [[String: Any]]) -> [String?] {
        updates.map { $0["messageId"] as? String }
    }

    private static func text(_ text: String) -> [[String: Any]] {
        [["type": "text", "text": text]]
    }

    // MARK: - What is kept

    /// The turn a close cancels is saved as the one a `session/cancel` ends:
    /// its message has the id of its answer, and its key is still known.
    @Test(arguments: [false, true])
    func aCloseKeepsTheTurnItCancels(isFirstTurn: Bool) async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            var messageIDs: [String] = []
            if !isFirstTurn {
                messageIDs.append(try await client.prompt("Before", answer: "Done", in: sessionID))
            }
            let (turn, messageID, handler) = try await client.startPrompt("Hello", in: sessionID, key: "key")
            await turn.emit(.content("Par"))
            let index = client.transport.messageCount
            _ = try client.result(await client.request("session/close", ["sessionId": sessionID]))
            #expect(client.trace(from: index).suffix(2) == ["state idle", "result"])
            #expect(client.updates("state_update").last?["stopReason"] as? String == "cancelled")
            await handler.value

            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            let replayed = client.updates("user_message", from: index)
            #expect(Self.messageIDs(replayed) == messageIDs + [messageID])
            #expect(await client.bridge.messageIDForTesting(idempotencyKey: "key", sessionID: sessionID) == messageID)
        }
    }

    /// The linked chat runs the turn: it is foreground work like the editor's.
    @Test
    func aCloseKeepsTheTurnFromTelegramItCancels() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            let telegram = try #require(await client.startTelegramTurn("From the chat", in: sessionID))
            _ = try await client.backend.nextTurn()
            let index = client.transport.messageCount
            _ = try client.result(await client.request("session/close", ["sessionId": sessionID]))
            await telegram.value
            #expect(client.trace(from: index) == ["state idle", "result"])
            #expect(client.updates("state_update").last?["stopReason"] as? String == "cancelled")

            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            #expect(client.trace(from: index).contains("user_message From the chat"))
        }
    }

    /// The save of the turn a delete cancels comes before the end of the files:
    /// nothing writes them again.
    @Test
    func aDeleteLeavesNothingOfTheTurnItCancels() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            try await client.prompt("Before", answer: "Done", in: sessionID)
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            turn.windDownByHand()
            let index = client.transport.messageCount
            let delete = await client.deliver("session/delete", ["sessionId": sessionID])
            // It waits for the files to go, so it finds none.
            let resume = await client.deliver("session/resume", client.setup(sessionID, Self.replay))
            await client.settle()
            #expect(client.trace(from: index).isEmpty)
            turn.finish("Too late")
            for handler in [handler, delete.handler, resume.handler] { await handler.value }
            await client.settle()

            _ = try client.result(delete.id)
            #expect(client.transport.errorCode(id: resume.id) == -32002)
            #expect(client.trace(from: index) == ["state idle", "result", "error -32002"])
            #expect(await client.bridge.savedACPSession(id: sessionID, workingDirectory: client.workspace) == nil)
            #expect(await client.bridge.sessionIDsForTesting.isEmpty)
        }
    }

    // MARK: - Meanwhile

    /// From the moment the close begins the session is gone for every request,
    /// but a resume: it waits for the end, and opens the session again from what
    /// the cancelled turn left. The old turn has no place in the new session.
    @Test
    func aResumeWaitsForTheCloseAndStartsFromWhatItSaved() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            let (turn, messageID, handler) = try await client.startPrompt("Hello", in: sessionID)
            turn.windDownByHand()
            let index = client.transport.messageCount
            let close = await client.deliver("session/close", ["sessionId": sessionID])
            let resume = await client.deliver("session/resume", client.setup(sessionID, Self.replay))
            for (method, params) in [
                ("session/prompt", ["prompt": Self.text("No")]),
                ("session/set_config_option", ["configId": "model", "type": "id", "value": "thinker"]),
                ("session/resume", client.setup()),
            ] as [(String, [String: Any])] {
                let request = await client.request(method, params.merging(["sessionId": sessionID]) { $1 })
                #expect(client.transport.errorCode(id: request) == (method == "session/resume" ? -32600 : -32002))
            }
            await client.request("session/cancel", ["sessionId": sessionID])
            await turn.emit(.content("Late"))
            await client.settle()
            #expect(client.trace(from: index) == ["error -32002", "error -32002", "error -32600", "result"])

            let ending = client.transport.messageCount
            turn.finish("Too late")
            for handler in [handler, close.handler, resume.handler] { await handler.value }
            _ = try client.result(close.id)
            _ = try client.result(resume.id)
            let trace = client.trace(from: ending)
            #expect(trace.starts(with: ["state idle", "result", "user_message Hello"]))
            #expect(Self.messageIDs(client.updates("user_message", from: ending)) == [messageID])
            #expect(client.updates("state_update", from: ending).map { $0["stopReason"] as? String } == ["cancelled", nil])

            await turn.emit(.content("Later"))
            let next = client.transport.messageCount
            try await client.prompt("Again", answer: "Yes", in: sessionID)
            #expect(client.trace(from: next).filter { $0.hasPrefix("state") || $0.hasPrefix("user") } == [
                "user_message Again", "state running", "state idle",
            ])
            #expect(!client.trace(from: index).contains { $0.contains("Late") })
        }
    }

    /// A close that arrives after a resume that still waits ends that resume
    /// too: the client asked for a session that is closed.
    @Test
    func aSecondCloseWaitsForTheFirstAndEndsTheResumeBetweenThem() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            turn.windDownByHand()
            let index = client.transport.messageCount
            let first = await client.deliver("session/close", ["sessionId": sessionID])
            let resume = await client.deliver("session/resume", client.setup(sessionID, Self.replay))
            let second = await client.deliver("session/close", ["sessionId": sessionID])
            await client.settle()
            #expect(client.trace(from: index).isEmpty)

            turn.finish("Too late")
            for handler in [handler, first.handler, resume.handler, second.handler] { await handler.value }
            await client.settle()
            _ = try client.result(first.id)
            _ = try client.result(second.id)
            #expect(client.transport.errorCode(id: resume.id) != nil)
            #expect(client.trace(from: index).count == 4)
            #expect(client.trace(from: index).first == "state idle")
            #expect(await client.bridge.sessionIDsForTesting.isEmpty)
            #expect(await client.bridge.hasNoWorkForTesting)
        }
    }

    /// The close interrupts a resume anywhere in its course, and the client
    /// resumes at once: the second resume waits for the end of both.
    @Test
    func aResumeAfterACloseThatInterruptedAnotherOpensTheSession() async throws {
        try await Client.withWorkspace { workspace in
            let first = try await Client(workspace: workspace)
            let sessionID = try await first.newSession()
            try await first.prompt("Hello", answer: "Hi", in: sessionID)
            await first.bridge.shutdown()

            for round in 0..<10 {
                let client = try await Client(workspace: workspace)
                let index = client.transport.messageCount
                let interrupted = await client.deliver("session/resume", client.setup(sessionID, Self.replay))
                if round < 6 {
                    await client.transport.wait { client.transport.messageCount >= index + round }
                } else {
                    for _ in 6..<round { await Task.yield() }
                }
                let close = await client.deliver("session/close", ["sessionId": sessionID])
                let resume = await client.deliver("session/resume", client.setup(sessionID, Self.replay))
                for handler in [interrupted.handler, close.handler, resume.handler] { await handler.value }

                _ = try client.result(close.id)
                _ = try client.result(resume.id)
                let answers = client.transport.decodedMessages.dropFirst(index).compactMap { $0["id"] as? Int }
                #expect(answers.last == resume.id, "round \(round)")
                try await client.prompt("Again", answer: "Yes", in: sessionID)
                #expect(await client.bridge.hasNoWorkForTesting)
                await client.bridge.shutdown()
            }
        }
    }

    /// Everything that waits for a turn that never ends is freed by the
    /// shutdown, and nothing of it is written.
    @Test
    func aShutdownFreesTheCloseAndWhoWaitsForIt() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            turn.windDownByHand()
            let index = client.transport.messageCount
            let requests = [
                await client.deliver("session/close", ["sessionId": sessionID]),
                await client.deliver("session/resume", client.setup(sessionID, Self.replay)),
                await client.deliver("session/delete", ["sessionId": sessionID]),
            ]
            await client.settle()
            let shutdown = ACPV2SetupHandler(task: Task { await client.bridge.shutdown() })
            for request in requests { await request.handler.value }
            #expect(client.transport.messageCount == index)
            turn.finish("Too late")
            await handler.value
            await shutdown.value
            #expect(client.transport.messageCount == index)
            #expect(await client.bridge.hasNoWorkForTesting)
        }
    }

    /// The request is served up to its first suspension when the close arrives:
    /// what it still owes the client is written before the answer of the close,
    /// or never.
    @Test(arguments: ["session/close", "session/delete"])
    func nothingFollowsTheAnswer(method: String) async throws {
        try await Client.run { client in
            for round in 0..<20 {
                let sessionID = try await client.newSession()
                let index = client.transport.messageCount
                let option = await client.deliver("session/set_config_option", [
                    "sessionId": sessionID, "configId": "model", "type": "id",
                    "value": round.isMultiple(of: 2) ? "thinker" : "plain",
                ])
                let prompt = await client.deliver("session/prompt", [
                    "sessionId": sessionID, "prompt": Self.text("/tasks"),
                ])
                for _ in 0..<round { await Task.yield() }
                let end = await client.deliver(method, ["sessionId": sessionID])
                for handler in [option.handler, prompt.handler, end.handler] { await handler.value }
                await client.settle()
                let messages = client.transport.decodedMessages.dropFirst(index)
                let answer = try #require(messages.firstIndex { $0["id"] as? Int == end.id })
                #expect(messages[(answer + 1)...].allSatisfy { $0["method"] == nil }, "round \(round)")
                let states = client.updates("state_update", from: index).map { $0["state"] as? String }
                #expect(states.count { $0 == "running" } == states.count { $0 == "idle" })
            }
        }
    }

    /// A session opens again for the linked chat before the resume is answered,
    /// so a turn can start there first: what it reports follows the replay.
    @Test
    func aTurnThatStartsWhileTheSessionOpensFollowsTheReplay() async throws {
        try await Client.run { client in
            let sessionID = try await client.newSession()
            try await client.prompt("Start", answer: "Done", in: sessionID)
            let player = client.playEveryTurn(seed: 1, ACPV2AskedPrompts())
            _ = try client.result(await client.request("session/close", ["sessionId": sessionID]))
            let index = client.transport.messageCount
            // The runner creates its session under this lease: while the test
            // has it, the session is live and the resume goes no further.
            let lease = await client.bridge.sessionRunner.sessionMutationLease
            let (leased, didLease) = AsyncStream.makeStream(of: Void.self)
            let (released, release) = AsyncStream.makeStream(of: Void.self)
            let holder = Task {
                try await lease.withLease(sessionID: sessionID) {
                    didLease.finish()
                    for await _ in released {}
                }
            }
            for await _ in leased {}
            let resume = await client.deliver("session/resume", client.setup(sessionID, Self.replay))
            var started: ACPV2SetupHandler?
            while started == nil, !Task.isCancelled {
                started = await client.startTelegramTurn("From the chat", in: sessionID)
                await Task.yield()
            }
            let turn = try #require(started)
            while await client.bridge.isForegroundFree(sessionID), !Task.isCancelled { await Task.yield() }
            await client.settle()
            release.finish()
            try await holder.value
            await resume.handler.value
            await turn.value
            _ = try client.result(resume.id)
            let kinds = client.transport.sessionUpdates(from: index).map { $0["sessionUpdate"] as? String }
            let marker = try #require(kinds.firstIndex(of: "replay_complete"))
            #expect(!kinds[..<marker].contains("state_update"))
            #expect(kinds[marker...].contains("state_update"))
            player.cancel()
        }
    }

    // MARK: - Every interleaving

    /// Every request a client can send for one id, in a random order and at
    /// random distances, with turns that end at once, slowly, or late.
    @Test(arguments: Array(1...10) as [UInt64])
    func racingRequestsKeepTheRules(seed: UInt64) async throws {
        try await Client.run { client in
            var random = ACPV2TestRandom(seed: seed)
            let sessionID = try await client.newSession()
            try await client.prompt("Start", answer: "Done", in: sessionID)
            let index = client.transport.messageCount
            let asked = ACPV2AskedPrompts()
            let player = client.playEveryTurn(seed: seed, asked)
            // The delete is for good, so what follows it is a short tail.
            let deletesSession = !seed.isMultiple(of: 3)
            var handlers: [ACPV2SetupHandler] = []
            var requests: [Int: String] = [:]
            for step in 0..<70 {
                let (method, params): (String, [String: Any])
                switch deletesSession && step == 60 ? 100 : Int.random(in: 0..<100, using: &random) {
                case 0..<45: (method, params) = ("session/prompt", ["prompt": Self.text("P\(step).")])
                case 45..<57: (method, params) = ("session/close", [:])
                case 57..<78: (method, params) = ("session/resume", client.setup(sessionID, Self.replay))
                case 78..<87: (method, params) = ("session/cancel", [:])
                case 87..<94:
                    let value = Bool.random(using: &random) ? "thinker" : "plain"
                    (method, params) = ("session/set_config_option", ["configId": "model", "type": "id", "value": value])
                case 94..<100:
                    if let turn = await client.startTelegramTurn("T\(step).", in: sessionID) { handlers.append(turn) }
                    continue
                default: (method, params) = ("session/delete", [:])
                }
                let request = await client.deliver(method, params.merging(["sessionId": sessionID]) { $1 })
                requests[request.id] = method
                handlers.append(request.handler)
                // Sometimes the client waits for the answer, sometimes not at all.
                if method == "session/resume", Int.random(in: 0..<3, using: &random) > 0 { await request.handler.value }
                let pause = Bool.random(using: &random) ? 20 : 300
                for _ in 0..<Int.random(in: 0..<pause, using: &random) { await Task.yield() }
            }
            for handler in handlers { await handler.value }
            await client.settle()

            let messageIDs = client.expectClosingRules(from: index, requests: requests)
            #expect(await client.bridge.hasNoWorkForTesting)
            let last = await client.request("session/resume", client.setup(sessionID, Self.replay))
            if deletesSession {
                #expect(client.transport.errorCode(id: last) == -32002)
                #expect(await client.bridge.savedACPSession(id: sessionID, workingDirectory: client.workspace) == nil)
            } else {
                _ = try client.result(last)
                let start = client.transport.messageCount
                await client.request("session/resume", client.setup(sessionID, Self.replay))
                let replayed = Self.messageIDs(client.updates("user_message", from: start))
                // What the model was asked is in the conversation, with the id
                // it had at first.
                for (text, messageID) in messageIDs where text.hasPrefix("P") && asked.contain(text) {
                    #expect(replayed.contains(messageID), "\(text) is kept")
                }
            }
            player.cancel()
        }
    }
}

private extension ZenCODEACPBridge {
    /// Whether nothing waits, or is waited for.
    var hasNoWorkForTesting: Bool {
        promptQueue.isEmpty && promptHandlersInFlight.isEmpty && sessionRestores.isEmpty
            && sessionClosings.isEmpty && lifecycleOperations.isEmpty
    }
}

/// The prompts the model was asked.
private final class ACPV2AskedPrompts: Sendable {
    private let prompts = Mutex<[String]>([])

    func add(_ prompt: String) {
        prompts.withLock { $0.append(prompt) }
    }

    func contain(_ prompt: String) -> Bool {
        prompts.withLock { $0.contains { $0.contains(prompt) } }
    }
}

private extension ACPV2SetupConnection {
    /// Plays every turn until the task is cancelled: some end when they are
    /// cancelled, some go on for a while and then say more.
    func playEveryTurn(seed: UInt64, _ asked: ACPV2AskedPrompts) -> Task<Void, Never> {
        Task { [backend] in
            var random = ACPV2TestRandom(seed: seed &* 31)
            await withTaskGroup { group in
                while let turn = try? await backend.nextTurn() {
                    asked.add(turn.prompt)
                    if Bool.random(using: &random) { turn.windDownByHand() }
                    let length = Int.random(in: 0..<40, using: &random)
                    group.addTask {
                        await turn.emit(.content("Working"))
                        for _ in 0..<length { await Task.yield() }
                        await turn.emit(.content("Still working"))
                        turn.finish("Done")
                    }
                }
            }
        }
    }

    /// Checks, from the message at `index` on, what holds whatever `requests`
    /// raced: each has one answer; a session is idle when it is told closed; and
    /// until a resume of it succeeds only that resume writes, never a turn. What
    /// the session does then follows the replay the resume asked for, which can
    /// be a turn from Telegram that already runs.
    /// Returns the ids of the messages the client was told of, by text.
    func expectClosingRules(from index: Int, requests: [Int: String]) -> [String: String] {
        var answered = Set<Int>()
        var messageIDs: [String: String] = [:]
        var isActive = false
        var isClosed = false
        var isReplayed = false
        for message in transport.decodedMessages.dropFirst(index) {
            if message["method"] == nil, let id = message["id"] as? Int {
                #expect(answered.insert(id).inserted, "\(id) is answered once")
                guard message["result"] != nil else {
                    // Nothing of a resume that failed counts for the next one.
                    // One refused because another runs leaves that one alone.
                    if requests[id] == "session/resume", transport.errorCode(id: id) != -32600 {
                        isReplayed = false
                    }
                    continue
                }
                switch requests[id] {
                case "session/close", "session/delete":
                    #expect(!isActive, "a session is closed once its work ended")
                    isClosed = true
                    isReplayed = false
                case "session/resume":
                    isClosed = false
                default:
                    break
                }
            }
            guard let update = (message["params"] as? [String: Any])?["update"] as? [String: Any],
                  let kind = update["sessionUpdate"] as? String else { continue }
            #expect(!isClosed || kind != "agent_message_chunk", "no turn writes in a closed session")
            switch kind {
            case "user_message":
                let text = (update["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
                let messageID = update["messageId"] as? String ?? ""
                #expect(messageIDs[text] ?? messageID == messageID, "\(text) keeps its id")
                messageIDs[text] = messageID
            case "replay_complete":
                isReplayed = true
            case "state_update":
                isActive = update["state"] as? String != "idle"
                #expect(!isClosed || isReplayed, "a closed session has no state until it is replayed")
            default:
                break
            }
        }
        #expect(answered == Set(requests.keys))
        #expect(!isActive)
        return messageIDs
    }
}
