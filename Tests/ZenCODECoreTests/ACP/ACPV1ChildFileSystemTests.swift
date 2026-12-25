//
//  ACPV1ChildFileSystemTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The files of an ACP v1 client that reads child sessions: what a delegated agent
//  reads and writes is asked in its own session.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension PlayedTurn {
    /// Reads a file of the client, as a tool of the turn does.
    func readClientFile(_ file: URL) async throws -> String {
        try await inTurn {
            let read = try #require(ClientTextFileSystem.current?.read)
            return try await read(file)
        }
    }

    func writeClientFile(_ file: URL, _ text: String) async throws {
        try await inTurn {
            let write = try #require(ClientTextFileSystem.current?.write)
            try await write(file, text)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV1ChildFileSystemTests {
    private typealias Session = ACPV2PromptTestSession

    private static let capabilities: [String: JSONValue] = [
        "fs": .object(["readTextFile": .bool(true), "writeTextFile": .bool(true)]),
    ]

    /// The method and the session of each request for a file.
    private static func requests(_ session: Session) -> [(id: Int, line: String, sessionID: String)] {
        session.transport.decodedMessages.compactMap { message in
            guard let method = message["method"] as? String, method.hasPrefix("fs/"),
                  let id = (message["id"] as? NSNumber)?.intValue,
                  let sessionID = (message["params"] as? [String: Any])?["sessionId"] as? String else { return nil }
            return (id, method, sessionID)
        }
    }

    /// Answers the `number`th request for a file, from 0.
    private static func answer(_ number: Int, _ result: JSONValue, in session: Session) async throws {
        await session.transport.wait { requests(session).count > number }
        let request = try #require(requests(session).dropFirst(number).first)
        try await session.bridge.deliver([
            "jsonrpc": .string("2.0"), "id": .number(Double(request.id)), "result": result,
        ]).value
    }

    private static func contents(_ text: String) -> JSONValue { .object(["content": .string(text)]) }

    // MARK: - Who asks

    /// Every request of an operation is of the agent whose tool runs it: also of an
    /// agent another agent created, and after a load the child is announced again
    /// first.
    @Test
    func aDelegatedAgentAsksInItsOwnSession() async throws {
        try await Session.runV1(isAssistant: true, capabilities: Self.capabilities) { session in
            let handler = try await session.prompt("Go", id: 2)
            let root = try await session.played.nextRootTurn()
            let lead = try await root.inTurn { try await session.played.startCoordinator("Lead") }
            let helper = try await lead.inTurn { try await session.played.startAgent("Helper", by: lead) }
            let file = session.played.workspace.appendingPathComponent("App.swift")
            for turn in [helper, lead, root] {
                let first = Self.requests(session).count
                let write = Task { try await turn.writeClientFile(file, "new") }
                for (number, result) in [Self.contents("old"), Self.contents("old"), .null, Self.contents("new")].enumerated() {
                    try await Self.answer(first + number, result, in: session)
                }
                try await write.value
                let sessionID = turn.agentID == nil ? session.sessionID : session.childID(of: turn)
                let requests = Self.requests(session).dropFirst(first)
                #expect(requests.map(\.sessionID) == Array(repeating: sessionID, count: 4))
                #expect(requests.map(\.line) == [
                    "fs/read_text_file", "fs/read_text_file", "fs/write_text_file", "fs/read_text_file",
                ])
            }
            try await session.restore("session/load", id: 3).value
            await session.bridge.writer.forgetChildSessions(of: session.sessionID)
            session.played.willSend("session/resume", id: 4)
            let start = session.transport.messageCount
            let read = Task { try await helper.readClientFile(file) }
            try await Self.answer(12, Self.contents("new"), in: session)
            #expect(try await read.value == "new")
            #expect(session.tree(from: start) == ["root: update Lead", "Lead: update Helper"])
            try await session.restore("session/resume", id: 4).value
            root.finish("Done")
            await handler.value
        }
    }

    /// The client hears of an agent before it hears what that asks, also when
    /// nothing else told of it yet.
    @Test
    func anAgentNobodyToldOfIsAnnouncedFirst() async throws {
        try await Session.runV1(capabilities: Self.capabilities) { session in
            let handler = try await session.prompt("Go", id: 2)
            let root = try await session.played.nextRootTurn()
            await session.bridge.sessionRunner.updateSubAgentStreamEventHandler(nil)
            let agent = try await root.inTurn { try await session.played.startAgent("Worker") }
            #expect(session.tree().isEmpty)
            let read = Task { try await agent.readClientFile(session.played.workspace.appendingPathComponent("App.swift")) }
            try await Self.answer(0, Self.contents("text"), in: session)
            #expect(try await read.value == "text")
            #expect(Self.requests(session).map(\.sessionID) == [session.childID(of: agent)])
            #expect(session.tree().first == "root: announce Worker")
            // A call makes the session follow the agent to its end.
            await agent.run(Session.toolCall("a"), result: Session.toolResult)
            agent.finish("Done")
            await session.wait(for: "tool \(session.played.rowID(of: agent)) completed")
            root.finish("Done")
            await handler.value
        }
    }

    /// An agent the rows of the session show asks where they are.
    @Test
    func anAgentWithoutASessionAsksInTheRoot() async throws {
        try await Session.runV1(capabilities: Self.capabilities) { session in
            let handler = try await session.prompt("Go", id: 2)
            let root = try await session.played.nextRootTurn()
            let file = session.played.workspace.appendingPathComponent("App.swift")
            let read = Task {
                try await root.inTurn {
                    let read = try #require(ClientTextFileSystem.current?.read)
                    return try await DelegatedAgentContext.$agentID.withValue("agent_unknown") { try await read(file) }
                }
            }
            try await Self.answer(0, Self.contents("text"), in: session)
            #expect(try await read.value == "text")
            #expect(Self.requests(session).map(\.sessionID) == [session.sessionID])
            root.finish("Done")
            await handler.value
        }
    }

    /// An agent that is gone asks for nothing more, whatever its tool goes on
    /// doing.
    @Test
    func anAgentThatIsGoneAsksForNothing() async throws {
        try await Session.runV1(withAgent: "Worker", capabilities: Self.capabilities) { session, agent in
            let file = session.played.workspace.appendingPathComponent("App.swift")
            let read = Task { try await agent.readClientFile(file) }
            await session.transport.wait { Self.requests(session).count == 1 }
            let isClosed = try await session.played.runtime.closeAgent(id: agent.agentID ?? "")
            #expect(isClosed)
            await #expect(throws: (any Error).self) { _ = try await read.value }
            await #expect(throws: (any Error).self) { _ = try await agent.readClientFile(file) }
            #expect(Self.requests(session).count == 1)
        }
    }
}
