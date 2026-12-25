//
//  ACPV1ChildWriterTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  What `ACPWriter` decides for the child sessions of an ACP v1 connection, and
//  that it decides nothing for a client that did not declare them.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

private extension ACPWriter {
    /// Starts a request inside the actor: it is on the wire, or refused, when this
    /// returns.
    func startRequest(of sessionID: String) -> Task<JSONValue?, any Error> {
        Task.immediate { try await self.request(method: "ask", params: .object(["sessionId": .string(sessionID)])) }
    }

    func answer(_ id: Int) {
        handleResponse(.object(["jsonrpc": .string("2.0"), "id": .number(Double(id)), "result": .string("answer")]))
    }
}

@Suite
struct ACPV1ChildWriterTests {
    private static let first = "s#agent_00000000-0000-0000-0000-00000000000a"
    private static let second = "s#agent_00000000-0000-0000-0000-00000000000b"

    private let transport = ACPWireRecordingTransport()

    private func makeWriter(exposesChildSessions: Bool = true) async -> ACPWriter {
        let writer = ACPWriter(sink: transport.sink)
        await writer.use(.v1, exposesChildSessions: exposesChildSessions)
        return writer
    }

    private static func announcement(of id: String, state: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "sessionUpdate": .string("subagent_update"), "sessionId": .string(id), "title": .string("Worker"),
            "capabilities": .object(["cancel": .object([:])]),
        ]
        fields["state"] = state.map { .object(["state": .string($0)]) }
        return .object(fields)
    }

    /// Every message, as its session and the names of its fields.
    private func wire() -> [String] {
        transport.decodedMessages.map { message in
            let params = message["params"] as? [String: Any] ?? [:]
            let session = [Self.first: "first", Self.second: "second"][params["sessionId"] as? String ?? ""] ?? "s"
            guard let update = params["update"] as? [String: Any] else { return "\(session) \(message["method"] ?? "result")" }
            let fields = update.keys.filter { !["sessionUpdate", "sessionId"].contains($0) }.sorted()
            return "\(session) \(fields.joined(separator: ","))"
        }
    }

    // MARK: - A client that declared nothing

    /// An id that looks like the one of a child is any other id.
    @Test
    func theFormOfAnIDMeansNothingToAnyOtherClient() async throws {
        let writer = await makeWriter(exposesChildSessions: false)
        await writer.beginLoad(1, of: "s")
        await writer.sendSessionUpdate(sessionID: Self.first, update: .object(["title": .string("a")]))
        let request = await writer.startRequest(of: Self.first)
        await writer.cancelRequests(sessionID: Self.first, forGood: true)
        await writer.endChildSessions([Self.first], of: "s")
        let next = await writer.startRequest(of: Self.first)
        #expect(await writer.childAnnouncements.isEmpty)
        await writer.answer(1)
        await writer.answer(2)
        #expect(try await request.value == .string("answer"))
        #expect(try await next.value == .string("answer"))
        #expect(wire() == ["first title", "first ask", "first ask"])
    }

    // MARK: - Requests

    /// Nothing is written for a request that nobody waits for any more, and its
    /// answer finds nobody.
    @Test
    func aRequestEndsWithoutAWord() async throws {
        let writer = await makeWriter()
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement(of: Self.first))
        let root = await writer.startRequest(of: "s")
        let child = await writer.startRequest(of: Self.first)
        await writer.cancelRequests(sessionID: Self.first, forGood: true)
        await #expect(throws: CancellationError.self) { _ = try await child.value }
        await writer.answer(2)
        await #expect(throws: ACPError.self) { _ = try await writer.startRequest(of: Self.first).value }
        await writer.answer(1)
        #expect(try await root.value == .string("answer"))
        #expect(wire().count == 3)
    }

    /// The client cannot tell whose is the request of a child it never heard of.
    @Test
    func aChildThatWasNeverAnnouncedAsksNothing() async {
        let writer = await makeWriter()
        await #expect(throws: ACPError.self) { _ = try await writer.startRequest(of: Self.first).value }
        #expect(wire().isEmpty)
    }

    /// Nothing is kept of a child that is forgotten, and it asks nothing all the
    /// same.
    @Test
    func aForgottenChildAsksNothingAndLeavesNothing() async {
        let writer = await makeWriter()
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement(of: Self.first))
        await writer.cancelRequests(sessionID: Self.first, forGood: true)
        #expect(await writer.silentSessionIDs == [Self.first])
        await writer.removeChildSession(Self.first)
        #expect(await writer.silentSessionIDs.isEmpty)
        #expect(await writer.childAnnouncements["s"]?.isEmpty == true)
        await #expect(throws: ACPError.self) { _ = try await writer.startRequest(of: Self.first).value }
        #expect(wire() == ["s capabilities,title"])
    }

    /// The id of a root that closed can be in use again before its old agents are
    /// gone: only their sessions end.
    @Test
    func theEndOfARootLeavesTheChildrenOfTheNextOne() async throws {
        let writer = await makeWriter()
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement(of: Self.first))
        let old = await writer.startRequest(of: Self.first)
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement(of: Self.second))
        let new = await writer.startRequest(of: Self.second)
        await writer.endChildSessions([Self.first], of: "s")
        await #expect(throws: CancellationError.self) { _ = try await old.value }
        await #expect(throws: ACPError.self) { _ = try await writer.startRequest(of: Self.first).value }
        await writer.answer(2)
        #expect(try await new.value == .string("answer"))
        // Nothing is kept of a root without children.
        await writer.endChildSessions([Self.second], of: "s")
        #expect(await writer.childAnnouncements.isEmpty)
    }

    // MARK: - Load

    /// Until every load is answered no announcement says what a child does, or what
    /// can be sent for it, also of a child the client hears of for the first time.
    @Test
    func aLoadLeavesOutWhatIsNoHistory() async {
        let writer = await makeWriter()
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement(of: Self.first, state: "running"))
        await writer.beginLoad(7, of: "s")
        await writer.beginLoad(8, of: "s")
        await writer.replayChildSessions(of: "s")
        let state = JSONValue.object([
            "sessionUpdate": .string("subagent_update"), "sessionId": .string(Self.first),
            "state": .object(["state": .string("idle")]),
        ])
        await writer.sendSessionUpdate(sessionID: "s", update: state)
        await writer.sendSessionUpdate(sessionID: "s", update: Self.announcement(of: Self.second, state: "running"))
        await writer.answerLoad(7, of: "s", id: .number(7), result: .object([:]))
        await writer.sendSessionUpdate(sessionID: "s", update: state)
        await writer.failLoad(8, of: "s")
        await writer.sendSessionUpdate(sessionID: "s", update: state)
        #expect(wire() == ["s capabilities,state,title", "s title", "s title", "s result", "s state"])
    }
}
