//
//  ACPV2SessionTerminalTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The background processes of an ACP v2 session as its client sees them:
//  terminals, listed while they run. The processes are real ones, started by
//  the executor a backend would use, and they end when the test says so.
//

#if os(macOS) || os(Linux)
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SessionTerminalTests {
    private typealias Session = ACPV2PromptTestSession

    // MARK: - From the start to the end

    @Test
    func aProcessIsATerminalOfTheBackgroundUntilItEnds() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Serve", id: 2)
            let turn = try await session.played.nextRootTurn()
            let result = try await shell.start("printf 'a\\377'; \(shell.waiting(for: "go")); printf end; exit 3", in: turn)
            let id = try #require(shell.terminalID(of: result))
            turn.finish("Started")
            await handler.value

            // The call is over, and the list says the process is not.
            #expect(shell.states().last == "idle end_turn [\(id)]")
            let call = try #require(session.updates("tool_call_update").last)
            #expect(call["status"] as? String == "completed")
            let content = try #require(call["content"] as? [[String: Any]])
            #expect(content.last?["type"] as? String == "terminal")
            #expect(content.last?["terminalId"] as? String == id)

            await shell.wait { $0[id]?.output == Data([0x61, 0xFF]) }
            let running = try #require(shell.terminals()[id])
            #expect(running.command?.contains("exit 3") == true)
            #expect(running.workingDirectory == session.played.workspace.path)
            #expect(running.exitStatus == nil)

            try shell.create("go")
            await shell.waitForState("idle end_turn")
            let ended = try #require(shell.terminals()[id])
            #expect(ended.output == Data([0x61, 0xFF]) + Data("end".utf8))
            #expect(ended.exitStatus as? [String: Int] == ["exitCode": 3])
        }
    }

    /// The process is gone before its call completes.
    @Test
    func aProcessThatEndsAtOnceLeavesNothingInTheList() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let call = shell.call("printf quick")
            await turn.emit(.toolCallStarted(call))
            let result = try await shell.run(call)
            let id = try #require(shell.terminalID(of: result))
            await shell.wait { $0[id]?.exitStatus != nil }
            await turn.emit(.toolCallCompleted(call, result))
            turn.finish("Done")
            await handler.value

            #expect(shell.states().last == "idle end_turn")
            let terminal = try #require(shell.terminals()[id])
            #expect(terminal.output == Data("quick".utf8))
            #expect(terminal.exitStatus as? [String: Int] == ["exitCode": 0])
        }
    }

    @Test
    func eachProcessIsListedOnceInTheOrderTheyStarted() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            var ids: [String] = []
            for name in ["one", "two", "three"] {
                let result = try await shell.start(shell.waiting(for: name), id: name, in: turn)
                ids.append(try #require(shell.terminalID(of: result)))
            }
            turn.finish("Started")
            await handler.value
            #expect(shell.states().last == "idle end_turn [\(ids.joined(separator: ", "))]")

            try shell.create("two")
            await shell.waitForState("idle end_turn [\(ids[0]), \(ids[2])]")
            try shell.create("one")
            try shell.create("three")
            await shell.waitForState("idle end_turn")
        }
    }

    // MARK: - Who stops it

    @Test
    func aCancelLeavesTheProcessAlone() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let result = try await shell.start(shell.waiting(for: "go"), in: turn)
            let id = try #require(shell.terminalID(of: result))
            try await session.cancel()
            await handler.value
            #expect(shell.states().last == "idle cancelled [\(id)]")
            #expect(shell.registry.runningJobs(ofRootSession: session.sessionID).count == 1)
            try shell.create("go")
            await shell.waitForState("idle cancelled")
            #expect(shell.terminals()[id]?.exitStatus as? [String: Int] == ["exitCode": 0])
        }
    }

    /// The process the client names stops, and nothing else. The answer only says
    /// that it was asked to: its end comes as any other.
    @Test
    func aTerminalIsCancelledAlone() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let first = try #require(shell.terminalID(of: try await shell.start("sleep 60", id: "one", in: turn)))
            let second = try #require(shell.terminalID(of: try await shell.start("sleep 60", id: "two", in: turn)))
            turn.finish("Started")
            await handler.value
            #expect(shell.states().last == "idle end_turn [\(first), \(second)]")

            #expect(try await shell.cancel(first, id: 3) == nil)
            await shell.waitForState("idle end_turn [\(second)]")
            #expect(shell.terminals()[first]?.exitStatus as? [String: String] == ["signal": "SIGTERM"])
            #expect(shell.terminals()[second]?.exitStatus == nil)

            // It has ended, or never was, or nobody named it.
            #expect(try await shell.cancel(first, id: 4) == -32602)
            #expect(try await shell.cancel("acp:terminal:none", id: 5) == -32602)
            #expect(try await shell.cancel("", id: 6) == -32602)
            #expect(try await shell.cancel(second, id: 7, in: "none") == -32002)
            #expect(shell.registry.runningJobs(ofRootSession: session.sessionID).count == 1)

            #expect(try await shell.cancel(second, id: 8) == nil)
            await shell.waitForState("idle end_turn")
        }
    }

    /// The end of every process of the session is on the wire before the
    /// answer, and nothing after it. Another session's process goes on.
    @Test
    func aCloseStopsTheProcessesOfTheSessionAndOnlyThose() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            // Some shells report on standard error the child the signal killed.
            let command = "exec 2>/dev/null; trap 'printf bye; exit 7' TERM; printf up; \(shell.waiting(for: "never"))"
            let result = try await shell.start(command, in: turn)
            let id = try #require(shell.terminalID(of: result))
            await shell.wait { $0[id]?.output == Data("up".utf8) }
            let other = try await shell.run(shell.call("sleep 60"), sessionID: "other")
            #expect(other.execJobRecordID != nil)
            turn.finish("Started")
            await handler.value

            try await session.deliver("session/close", id: .number(9), params: [:]).value
            #expect(shell.registry.runningJobs(ofRootSession: session.sessionID).isEmpty)
            #expect(shell.registry.runningJobs(ofRootSession: "other").count == 1)
            let terminal = try #require(shell.terminals()[id])
            #expect(terminal.output == Data("upbye".utf8))
            #expect(terminal.exitStatus as? [String: Int] == ["exitCode": 7])
            #expect(shell.states().last == "idle end_turn")
            await session.settle()
            #expect(session.transport.decodedMessages.last?["id"] as? Int == 9)
        }
    }

    /// The bridge shuts down while a close waits for a process that resists.
    @Test
    func aShutdownDuringTheStopWritesNothing() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let result = try await shell.start("trap '' TERM; printf up; while :; do sleep 0.02; done", in: turn)
            let id = try #require(shell.terminalID(of: result))
            await shell.wait { $0[id]?.output == Data("up".utf8) }
            turn.finish("Started")
            await handler.value

            let stop = Task {
                await session.bridge.stopBackgroundProcessesForTesting(sessionID: session.sessionID)
            }
            await session.settle()
            let count = session.transport.messageCount
            await session.bridge.shutdown()
            await stop.value
            #expect(session.transport.messageCount == count)
            #expect(shell.registry.runningJobs(ofRootSession: session.sessionID).isEmpty)
        }
    }

    /// Its backend goes: another model, another agent, or another session of
    /// the client in another directory.
    @Test
    func aProcessThatEndsWithItsBackendIsReported() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let result = try await shell.start("sleep 60", in: turn)
            let id = try #require(shell.terminalID(of: result))
            turn.finish("Started")
            await handler.value
            #expect(shell.states().last == "idle end_turn [\(id)]")

            await shell.root.shutdown()
            await shell.waitForState("idle end_turn")
            #expect(shell.terminals()[id]?.exitStatus as? [String: String] == ["signal": "SIGTERM"])
        }
    }

    // MARK: - Sub-agents

    /// Its terminal is in the session of the agent that started it, and in the
    /// background of that one alone. It goes on when the turn of the agent is
    /// over, also when the client cancelled it.
    @Test(arguments: [false, true])
    func aProcessOfASubAgentBelongsToItsSession(isCancelled: Bool) async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            await turn.emit(.toolCallStarted(Session.toolCall("create", "agent.create")))
            let agent = try await session.played.startAgent("Worker")
            await turn.emit(.toolCallCompleted(Session.toolCall("create", "agent.create"), Session.toolResult))
            let child = session.childID(of: agent)
            let agentID = try #require(agent.agentID)
            let executor = shell.executor(agentID: agentID)
            let call = shell.call("sleep 60")
            await agent.emit(.toolCallStarted(call))
            let result = try await shell.run(call, sessionID: "\(agentID)_session", on: executor)
            await agent.emit(.toolCallCompleted(call, result))
            let id = try #require(shell.terminalID(of: result))
            #expect(shell.states(of: child).last == "running [\(id)]")
            #expect(shell.states().last == "running [\(session.work(of: agent))]")
            let update = try #require(session.updates("tool_call_update", of: child).last)
            #expect(update["toolCallId"] as? String == call.id)
            #expect(update["status"] as? String == "completed")
            #expect((update["content"] as? [[String: Any]])?.last?["terminalId"] as? String == id)
            #expect(session.updates("terminal_update").isEmpty)

            // The agent ends its work, and its process goes on until it closes:
            // the session of the agent is not quiet before.
            turn.finish("Done")
            await handler.value
            if isCancelled {
                try await session.cancel(child).value
            } else {
                agent.finish("Built")
            }
            await shell.waitForState("idle end_turn [\(child)]")
            let end = isCancelled ? "idle cancelled" : "idle end_turn"
            #expect(shell.states(of: child).last == "\(end) [\(id)]")
            await executor.shutdown()
            await shell.waitForState("idle end_turn")
            #expect(shell.states(of: child).last == end)
        }
    }

    /// The terminal of a sub-agent is cancelled in the session that shows it, also
    /// when the agent rests or is gone, and not in the one of its parent.
    @Test(arguments: [false, true])
    func aTerminalOfASubAgentIsCancelledInItsSession(isClosed: Bool) async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            turn.finish("Done")
            await handler.value
            let child = session.childID(of: agent)
            let agentID = try #require(agent.agentID)
            let executor = shell.executor(agentID: agentID)
            let call = shell.call("sleep 60")
            await agent.emit(.toolCallStarted(call))
            let result = try await shell.run(call, sessionID: "\(agentID)_session", on: executor)
            await agent.emit(.toolCallCompleted(call, result))
            let id = try #require(shell.terminalID(of: result))
            if isClosed {
                _ = try await session.played.runtime.closeAgent(id: agentID)
            } else {
                agent.finish("Built")
            }
            await shell.waitForState("idle end_turn [\(child)]")

            #expect(try await shell.cancel(id, id: 3) == -32602)
            #expect(try await shell.cancel(id, id: 4, in: "none#\(agentID)") == -32002)
            #expect(try await shell.cancel(id, id: 5, in: child) == nil)
            await shell.waitForState("idle end_turn")
            #expect(shell.states(of: child).last == (isClosed ? "idle cancelled" : "idle end_turn"))
            #expect(try await shell.cancel(id, id: 6, in: child) == -32602)
            await executor.shutdown()
        }
    }

    /// The agent is closed while its process runs. The process ends with it, in
    /// the session of the agent, which is in the background until then.
    @Test
    func aProcessThatOutlivesItsAgentIsReportedInItsSession() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let agent = try await session.played.startAgent("Worker")
            turn.finish("Done")
            await handler.value
            let child = session.childID(of: agent)
            let agentID = try #require(agent.agentID)
            let executor = shell.executor(agentID: agentID)
            let call = shell.call("sleep 60")
            await agent.emit(.toolCallStarted(call))
            let result = try await shell.run(call, sessionID: "\(agentID)_session", on: executor)
            await agent.emit(.toolCallCompleted(call, result))
            let id = try #require(shell.terminalID(of: result))

            _ = try await session.played.runtime.closeAgent(id: agentID)
            await shell.waitForState("idle end_turn [\(child)]")
            #expect(shell.states(of: child).last == "idle cancelled [\(id)]")
            // The resume tells of a child that is over but not quiet.
            let start = session.transport.messageCount
            try await session.deliver("session/resume", id: .number(9), params: [
                "cwd": .string(session.played.workspace.path),
            ]).value
            #expect(session.tree(from: start).contains("root: update Worker"))
            #expect(shell.states().last == "idle end_turn [\(child)]")
            await executor.shutdown()
            await shell.waitForState("idle end_turn")
            #expect(shell.states(of: child).last == "idle cancelled")
        }
    }

    // MARK: - The output

    /// Whatever the client resumes in the middle of, the bytes it holds are the
    /// ones the process wrote.
    @Test
    func aResumeNeitherRepeatsNorDropsOutput() async throws {
        try await ACPV2ShellSession.runWithReplays { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let lineCount = 400
            let result = try await shell.start(
                "i=0; while [ $i -lt \(lineCount) ]; do printf 'line %d \\377\\n' $i; i=$((i+1)); sleep 0.001; done; \(shell.waiting(for: "go"))",
                in: turn
            )
            let id = try #require(shell.terminalID(of: result))
            turn.finish("Started")
            await handler.value

            for request in 10..<30 {
                let start = session.transport.messageCount
                let replays = request.isMultiple(of: 2)
                try await session.deliver("session/resume", id: .number(Double(request)), params: [
                    "cwd": .string(session.played.workspace.path),
                    "replayFrom": replays ? .object(["type": .string("start")]) : .null,
                ]).value
                // The whole terminal comes before the state that lists it.
                let updates = session.transport.sessionUpdates(from: start)
                let snapshot = try #require(updates.firstIndex { $0["output"] != nil })
                let state = try #require(updates.lastIndex { $0["sessionUpdate"] as? String == "state_update" })
                #expect(snapshot < state)
                #expect(updates[snapshot]["command"] != nil && updates[snapshot]["cwd"] != nil)
                #expect((updates[state]["background"] as? [[String: Any]])?.count == 1)
                if replays {
                    let call = updates.first { $0["toolCallId"] as? String == "call" }
                    let content = call?["content"] as? [[String: Any]]
                    #expect(content?.last?["terminalId"] as? String == id, "the call still shows it")
                }
            }
            try shell.create("go")
            await shell.waitForState("idle end_turn")
            let expected = (0..<lineCount).reduce(into: Data()) { data, line in
                data += Data("line \(line) ".utf8) + [0xFF, 0x0A]
            }
            #expect(shell.terminals()[id]?.output == expected)
        }
    }

    /// The process never waits for the client: what it writes too fast is
    /// skipped, and the client is left with its end, whole.
    @Test
    func aProcessThatFloodsItsOutputLeavesTheClientWithItsEnd() async throws {
        try await ACPV2ShellSession.run { shell in
            let session = shell.session
            let handler = try await session.prompt("Go", id: 2)
            let turn = try await session.played.nextRootTurn()
            let byteCount = 12_000_000
            let result = try await shell.start(
                "yes 0123456789abcde 2>/dev/null | head -c \(byteCount); printf END", in: turn
            )
            let id = try #require(shell.terminalID(of: result))
            turn.finish("Started")
            await handler.value
            await shell.waitForState("idle end_turn")

            let output = try #require(shell.terminals()[id]).output
            let line = Data("0123456789abcde\n".utf8)
            #expect(output.suffix(3) == Data("END".utf8))
            #expect(output.count >= ACPSessionTerminals.maximumSnapshotBytes)
            // A suffix of what the process wrote, without a hole.
            let body = output.dropLast(3)
            let phase = (byteCount - body.count) % line.count
            #expect(body.enumerated().allSatisfy { $0.element == line[(phase + $0.offset) % line.count] })
            let sizes = session.transport.sessionUpdates().compactMap(ACPV2ShellSession.outputSize)
            #expect(sizes.allSatisfy { $0 <= ACPSessionTerminals.maximumSnapshotBytes })
            #expect(sizes.reduce(0, +) < byteCount, "not everything is sent")
        }
    }

    // MARK: - Version 1

    @Test
    func aV1ClientHearsOfNoTerminal() async throws {
        try await ACPSubAgentTestSession.run { played in
            let shell = await ACPV2ShellSession(session: Session(played: played))
            let (turn, request) = try await played.startPrompt()
            let call = shell.call("sleep 60")
            await turn.emit(.toolCallStarted(call))
            let result = try await shell.run(call)
            await turn.emit(.toolCallCompleted(call, result))
            turn.finish("Done")
            await request.value
            await played.bridge.stopBackgroundProcessesForTesting(sessionID: played.sessionID)

            #expect(shell.registry.runningJobs(ofRootSession: played.sessionID).count == 1)
            let updates = played.transport.sessionUpdates()
            #expect(!updates.contains { ["state_update", "terminal_update"].contains($0["sessionUpdate"] as? String) })
            let content = updates.last { $0["toolCallId"] as? String == call.id }?["content"] as? [[String: Any]]
            #expect(content?.contains { $0["type"] as? String == "terminal" } == false)
            await shell.root.shutdown()
        }
    }
}
#endif
