//
//  LiveCallSidebandTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 02/01/27.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

/// The control channel of a GPT-Live call, on sockets that the test scripts.
struct LiveCallSidebandTests {
    private static let call = LiveCall(
        id: "rtc_test",
        sdpAnswer: "v=0\r\n",
        headers: [
            RemoteHTTPHeader(name: "Authorization", value: "Bearer access-token-0123456789"),
            RemoteHTTPHeader(name: "x-session-id", value: "session-0123456789")
        ],
        sdpOffer: "v=0\r\n"
    )

    @Test("The channel connects to the address of the call with its headers, and tells a refused sign-in")
    func requestsTheCall() async throws {
        let server = try await LocalHTTPServer { _, channel in
            LocalHTTPServer.write("HTTP/1.1 401 Test\r\nContent-Length: 0\r\n\r\n", to: channel)
        }
        let sideband = LiveCallSideband(
            call: Self.call,
            liveURL: try #require(URL(string: "ws://127.0.0.1:\(server.port)/v1/live"))
        )
        await #expect(throws: LiveCallError.signInExpired) {
            try await withDeadline { try await sideband.open() }
        }
        #expect(await Self.rest(of: sideband) == [.ended(.failed(.signInExpired))])
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.path == "/v1/live/rtc_test")
        #expect(request.headers["authorization"] == "Bearer access-token-0123456789")
        #expect(request.headers["x-session-id"] == "session-0123456789")
        await server.stop()
    }

    @Test("A new call that the server does not know yet is tried again three times")
    func waitsForANewCall() async throws {
        let socket = ScriptedLiveSocket()
        let known = Connections([.refused(404), .refused(404), .refused(404), .socket(socket)])
        let sideband = Self.sideband(known)
        try await withDeadline { try await sideband.open() }
        #expect(known.count == 4)
        await sideband.close()

        let unknown = Connections(Array(repeating: .refused(404), count: 5))
        await #expect(throws: LiveCallError.http(status: 404, message: nil)) {
            try await withDeadline { try await Self.sideband(unknown).open() }
        }
        #expect(unknown.count == 4)
    }

    @Test("The events of the call are delivered in order, and the others are left out")
    func deliversTheEvents() async throws {
        let socket = ScriptedLiveSocket()
        let sideband = Self.sideband(Connections([.socket(socket)]))
        try await withDeadline { try await sideband.open() }
        for message in [
            #"{"type":"session.started","session":{"id":"s","model":"gpt-live-test"}}"#,
            #"{"type":"session.updated","session":{"id":"s"}}"#,
            #"{"type":"output_audio.delta","audio":"AAE="}"#,
            "not JSON",
            #"{"type":"input_transcript.added","item":{"text":"What "}}"#,
            #"{"type":"output_transcript.added","item":{"text":"Let me "}}"#,
            #"{"type":"turn.done","turn":{"role":"user","transcript":"What time is it?"}}"#,
            #"{"type":"delegation.created","item":{"id":"d0","target":"server","content":[]}}"#,
            #"{"type":"delegation.created","item":{"id":"d1","type":"delegation","target":"client","#
                + #""content":[{"type":"input_text","text":"Read "},{"type":"input_text","text":"the clock"}]}}"#,
            #"{"type":"error","error":{"message":"No access-token-0123456789","code":"invalid"}}"#
        ] {
            await socket.deliver(message)
        }
        await socket.waitUntilRead()
        await sideband.close()
        #expect(await Self.rest(of: sideband) == [
            .sessionStarted(model: "gpt-live-test"),
            .sessionUpdated(model: nil),
            .transcriptAdded(.user, text: "What "),
            .transcriptAdded(.assistant, text: "Let me "),
            .turnDone(.user, transcript: "What time is it?"),
            .delegationCreated(id: "d1", text: "Read the clock"),
            .error(message: "No [redacted by ZenCODE]", code: "invalid"),
            .ended(.closed)
        ])
    }

    @Test("A text is sent in parts of at most 500 bytes with whole characters, and closing hangs up last")
    func sendsTheTextsInParts() async throws {
        let socket = ScriptedLiveSocket()
        let sideband = Self.sideband(Connections([.socket(socket)]))
        try await withDeadline { try await sideband.open() }
        // 25 bytes each, so that 500 bytes end between two of them only without the prefix.
        let family = "👨‍👩‍👧‍👦"
        let long = "a" + String(repeating: family, count: 45)
        try await sideband.append(long, channel: .speakable, delegationID: "d1")
        try await sideband.append("Noted", channel: .commentary, delegationID: nil)
        await socket.waitUntilSent(4)
        await sideband.close()
        await #expect(throws: LiveCallError.channelClosed) {
            try await sideband.append("Late", channel: .commentary, delegationID: nil)
        }

        let sent = try await socket.sent.map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
        let parts = ["a" + String(repeating: family, count: 19), String(repeating: family, count: 20),
                     String(repeating: family, count: 6)]
        #expect(parts.joined() == long)
        #expect(sent == parts.map { part in
            .object([
                "type": .string("delegation.context.append"),
                "delegation_item_id": .string("d1"),
                "channel": .string("speakable"),
                "content": .array([.object(["type": .string("input_text"), "text": .string(part)])])
            ])
        } + [
            .object([
                "type": .string("session.context.append"),
                "channel": .string("commentary"),
                "content": .array([.object(["type": .string("input_text"), "text": .string("Noted")])])
            ]),
            .object(["type": .string("session.close")])
        ])
        #expect(await socket.isClosed)
    }

    @Test("A dropped channel connects again at longer intervals, sends what waited, and ends with the call")
    func connectsAgain() async throws {
        let sockets = [ScriptedLiveSocket(), ScriptedLiveSocket()]
        let connections = Connections([
            .socket(sockets[0]), .refused(503), .refused(429), .failed(.closed), .gate, .socket(sockets[1]), .refused(410)
        ])
        let sideband = Self.sideband(connections, outgoingCapacity: 2)
        try await withDeadline { try await sideband.open() }

        let start = ContinuousClock.now
        await sockets[0].drop()
        await connections.waitUntilGated()
        // 20, 40, 40, and 40 ms: doubled, up to the longest.
        #expect(ContinuousClock.now - start >= .milliseconds(140))
        try await sideband.append("First", channel: .speakable, delegationID: nil)
        try await sideband.append("Second", channel: .speakable, delegationID: nil)
        await #expect(throws: LiveCallError.queueFull) {
            try await sideband.append("Third", channel: .speakable, delegationID: nil)
        }
        connections.openGate()
        await sockets[1].waitUntilSent(2)
        #expect(await sockets[0].sent.isEmpty)
        #expect(await sockets[1].sent.map { $0.contains("First") } == [true, false])

        await sockets[1].drop()
        #expect(await Self.rest(of: sideband) == [.reconnecting, .reconnected, .reconnecting, .ended(.callEnded)])
        #expect(connections.count == 6)
    }

    @Test("A sign-in refused while connecting again ends the channel with that failure")
    func endsWhenTheSignInIsRefused() async throws {
        let socket = ScriptedLiveSocket()
        let sideband = Self.sideband(Connections([.socket(socket), .refused(401)]))
        try await withDeadline { try await sideband.open() }
        await socket.drop()
        #expect(await Self.rest(of: sideband) == [.reconnecting, .ended(.failed(.signInExpired))])
    }

    // MARK: - Support

    private static func sideband(_ connections: Connections, outgoingCapacity: Int = 256) -> LiveCallSideband {
        LiveCallSideband(
            call: call,
            socketFactory: { try await connections.next() },
            timing: LiveCallSideband.Timing(
                activation: Array(repeating: .milliseconds(1), count: 3),
                firstReconnection: .milliseconds(20),
                longestReconnection: .milliseconds(40)
            ),
            outgoingCapacity: outgoingCapacity
        )
    }

    /// The events until the end of the channel.
    private static func rest(of sideband: LiveCallSideband) async -> [LiveCallSidebandEvent] {
        await sideband.events.reduce(into: []) { $0.append($1) }
    }
}

/// The outcomes of the connections of a channel, in order.
private final class Connections: Sendable {
    enum Outcome: Sendable {
        case socket(ScriptedLiveSocket)
        /// The upgrade is refused with an HTTP status.
        case refused(Int)
        case failed(RemoteTransportError)
        /// The attempt waits for ``openGate()`` and then gets the next outcome.
        case gate
    }

    private let state: Mutex<(outcomes: [Outcome], count: Int, isGated: Bool, isOpen: Bool)>

    init(_ outcomes: [Outcome]) {
        state = Mutex((outcomes, 0, false, false))
    }

    /// The attempts so far.
    var count: Int { state.withLock { $0.count } }

    func next() async throws -> any RealtimeSocket {
        state.withLock { $0.count += 1 }
        while true {
            switch state.withLock({ $0.outcomes.isEmpty ? nil : $0.outcomes.removeFirst() }) {
            case let .socket(socket):
                return socket
            case let .refused(status):
                throw RemoteTransportError.upgradeRejected(status: status, body: "")
            case let .failed(error):
                throw error
            case .gate:
                state.withLock { $0.isGated = true }
                while !state.withLock({ $0.isOpen }) {
                    try await Task.sleep(for: .milliseconds(1))
                }
            case nil:
                throw RemoteTransportError.upgradeRejected(status: 400, body: "")
            }
        }
    }

    func waitUntilGated() async {
        #expect(await eventuallyHolds { state.withLock { $0.isGated } })
    }

    func openGate() {
        state.withLock { $0.isOpen = true }
    }
}

/// A socket that reads what the test delivers and keeps what it is sent.
private actor ScriptedLiveSocket: RealtimeSocket {
    private(set) var sent: [String] = []
    private(set) var isClosed = false
    private var incoming: [String] = []
    private var isDropped = false
    private var isIdle = false

    func deliver(_ message: String) {
        incoming.append(message)
        isIdle = false
    }

    func drop() {
        isDropped = true
    }

    func send(_ text: String) throws {
        guard !isDropped, !isClosed else { throw RealtimeFailure(.webSocketClosed) }
        sent.append(text)
    }

    func receive() async throws -> String? {
        while incoming.isEmpty {
            guard !isDropped, !isClosed else { return nil }
            isIdle = true
            try await Task.sleep(for: .milliseconds(1))
        }
        return incoming.removeFirst()
    }

    func close() {
        isClosed = true
    }

    /// Waits until every delivered message was handled: the reader asks for the
    /// next one only then.
    func waitUntilRead() async {
        await wait { incoming.isEmpty && isIdle }
    }

    func waitUntilSent(_ count: Int) async {
        await wait { sent.count >= count }
    }

    private func wait(until condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(condition())
    }
}
