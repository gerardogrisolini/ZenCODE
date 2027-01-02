//
//  LiveCallSideband.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  The control channel of a GPT-Live call: a WebSocket that carries the
//  transcripts and the delegations of the call, and what the app answers. The
//  audio and the video never pass here.
//

import Foundation

// MARK: - Contract

/// The control channel of one call. Tests of its users inject a fake.
package protocol LiveCallControlChannel: Sendable {
    /// The events of the call, in order and never dropped, ending with exactly
    /// one ``LiveCallSidebandEvent/ended(_:)``.
    var events: AsyncStream<LiveCallSidebandEvent> { get }
    /// Connects to the call. It is called once.
    func open() async throws
    /// Adds `text` to the context of the model; with a `delegationID`, as an
    /// answer to that delegation. An empty text adds nothing.
    func append(_ text: String, channel: LiveCallTextChannel, delegationID: String?) async throws
    /// Hangs up and closes the channel. Idempotent.
    func close() async
}

/// What the model does with a text it receives.
package enum LiveCallTextChannel: String, Sendable {
    /// It says it.
    case speakable
    /// It only knows it.
    case commentary
}

package enum LiveCallSpeaker: String, Sendable {
    case user
    case assistant
}

package enum LiveCallSidebandEvent: Sendable, Equatable {
    /// The session runs, with `model` when the server names it.
    case sessionStarted(model: String?)
    case sessionUpdated(model: String?)
    /// A further piece of what `speaker` is saying.
    case transcriptAdded(LiveCallSpeaker, text: String)
    /// `speaker` finished, with everything that was said in the turn.
    case turnDone(LiveCallSpeaker, transcript: String)
    /// The model asks the app to do `text`.
    case delegationCreated(id: String, text: String)
    /// The server reports a problem. The channel stays open.
    case error(message: String?, code: String?)
    /// The connection dropped, and the channel is connecting again. What the
    /// server says until then is lost.
    case reconnecting
    case reconnected
    /// The channel is closed. It is always the last event.
    case ended(LiveCallEnd)
}

package enum LiveCallEnd: Sendable, Equatable {
    /// ``LiveCallControlChannel/close()`` was called, or the task that opened
    /// the channel was cancelled.
    case closed
    /// The call is over: the server does not know it any more.
    case callEnded
    /// The channel cannot be connected. ``LiveCallError/signInExpired`` means
    /// that a new call, with renewed credentials, may work.
    case failed(LiveCallError)
}

// MARK: - Sideband

/// The control channel over a WebSocket.
///
/// **Connections.** ``open()`` tries again after an HTTP 404, because the server
/// knows a new call only after a moment. Later, any end of the connection is a
/// drop, also a clean one: the channel connects again, soon at first and then at
/// longer and longer intervals, for as long as it takes. An HTTP 404 or
/// 410 then means that the call is over, and another refusal, except 429 and 5xx,
/// ends the channel with a failure. All the connections use the headers of the
/// call.
///
/// **Commands.** They are written in order by one task and wait in a queue, also
/// while the channel connects again. A command that the connection lost while it
/// was being written is sent again, so the server may get it twice. At most
/// `outgoingCapacity` messages of ``LiveCallWire/maximumTextBytes`` bytes of text
/// wait. A text that does not fit is refused whole with
/// ``LiveCallError/queueFull``: unlike `RealtimeConnection`, the channel stays
/// open, because the conversation goes on without it. When the channel closes, the
/// queue is emptied, and only the hang-up is still sent.
///
/// A channel that is dropped without ``close()`` stays alive until the call ends.
package actor LiveCallSideband: LiveCallControlChannel {
    /// The waits of the channel, which tests shorten.
    struct Timing: Sendable {
        /// The waits before each new attempt of ``LiveCallSideband/open()``.
        var activation: [Duration] = [.milliseconds(100), .milliseconds(300), .milliseconds(800)]
        /// The first wait after a drop. It doubles with each further attempt.
        var firstReconnection: Duration = .milliseconds(200)
        var longestReconnection: Duration = .seconds(5)
        /// How long a connection lasts before the waits start over.
        var stability: Duration = .seconds(30)
        /// How long the hang-up may take to be written.
        var hangUp: Duration = .seconds(2)
    }

    private enum Phase {
        case idle
        case opening
        case open
        case reconnecting
        case closed
    }

    static let liveURL = URL(string: "wss://api.openai.com/v1/live")!

    nonisolated package let events: AsyncStream<LiveCallSidebandEvent>

    private let eventContinuation: AsyncStream<LiveCallSidebandEvent>.Continuation
    private let socketFactory: RealtimeSocketFactory
    private let serverText: LiveCallServerText
    private let timing: Timing
    private let outgoingCapacity: Int

    private var phase = Phase.idle
    private var opening: RealtimeHandshakeGate?
    private var socket: (any RealtimeSocket)?
    /// The messages to write, the one being written included.
    private var outgoing: [String] = []
    private var connectionTask: Task<Void, Never>?
    private var writerTask: Task<Void, Never>?
    private var disposalTask: Task<Void, Never>?

    package init(call: LiveCall) {
        self.init(call: call, liveURL: Self.liveURL)
    }

    init(call: LiveCall, liveURL: URL) {
        self.init(
            call: call,
            socketFactory: RealtimeSockets.production(
                transport: RemoteTransportCore(),
                url: liveURL.appendingPathComponent(call.id, isDirectory: false),
                headers: call.headers
            )
        )
    }

    init(
        call: LiveCall,
        socketFactory: @escaping RealtimeSocketFactory,
        timing: Timing = Timing(),
        outgoingCapacity: Int = 256
    ) {
        // Transcripts and delegations are small and no audio comes here, so the
        // events wait without a limit instead of losing a delegation.
        (events, eventContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        self.socketFactory = socketFactory
        serverText = call.serverText
        self.timing = timing
        self.outgoingCapacity = outgoingCapacity
    }

    // MARK: - Contract

    /// Connects to the call and returns when the connection is open.
    ///
    /// Throws a ``LiveCallError``, or `CancellationError` when the calling task
    /// is cancelled. The channel is then closed.
    package func open() async throws {
        guard phase == .idle else {
            throw LiveCallError.channelClosed
        }
        phase = .opening
        let gate = RealtimeHandshakeGate()
        opening = gate
        connectionTask = Task(name: "Live call sideband") {
            await self.run()
        }
        do {
            try await gate.wait()
        } catch {
            finish(.closed)
            await disposalTask?.value
            throw error
        }
    }

    /// Throws ``LiveCallError/channelClosed`` before ``open()`` returned and
    /// after the channel closed, and ``LiveCallError/queueFull`` when the text
    /// does not fit in the queue.
    package func append(_ text: String, channel: LiveCallTextChannel, delegationID: String?) throws {
        guard phase == .open || phase == .reconnecting else {
            throw LiveCallError.channelClosed
        }
        let messages = try LiveCallWire.contextMessages(text, channel: channel, delegationID: delegationID)
        guard outgoing.count + messages.count <= outgoingCapacity else {
            throw LiveCallError.queueFull
        }
        outgoing += messages
        startWriter()
    }

    package func close() async {
        finish(.closed)
        await disposalTask?.value
    }

    // MARK: - Connections

    private func run() async {
        var socket: any RealtimeSocket
        do {
            socket = try await connectToNewCall()
        } catch {
            finish(.failed(LiveCallError(RealtimeFailure.transportFailure(error))))
            return
        }
        var delay = timing.firstReconnection
        while adopt(socket) {
            let connectedAt = ContinuousClock.now
            await read(from: socket)
            await release(socket)
            guard phase == .reconnecting else {
                return
            }
            if ContinuousClock.now - connectedAt >= timing.stability {
                delay = timing.firstReconnection
            }
            eventContinuation.yield(.reconnecting)
            guard let next = await reconnect(delay: &delay) else {
                return
            }
            socket = next
        }
        // The channel was closed while this connection was being opened.
        await socket.close()
    }

    private func connectToNewCall() async throws -> any RealtimeSocket {
        for delay in timing.activation {
            do {
                return try await socketFactory()
            } catch where RealtimeFailure.transportFailure(error).httpStatus == 404 {
                try await Task.sleep(for: delay)
            }
        }
        return try await socketFactory()
    }

    /// Connects again after waiting `delay`, until it succeeds; `nil` when the
    /// channel closed instead.
    private func reconnect(delay: inout Duration) async -> (any RealtimeSocket)? {
        while phase == .reconnecting {
            let wait = delay
            delay = min(delay * 2, timing.longestReconnection)
            try? await Task.sleep(for: wait)
            guard phase == .reconnecting else {
                return nil
            }
            do {
                return try await socketFactory()
            } catch {
                if let end = Self.end(after: error) {
                    finish(end)
                }
            }
        }
        return nil
    }

    /// How the channel ends when connecting again fails with `error`; `nil` when
    /// another attempt may succeed.
    private static func end(after error: any Error) -> LiveCallEnd? {
        let failure = RealtimeFailure.transportFailure(error)
        switch failure.httpStatus {
        case 404, 410:
            return .callEnded
        case 429:
            return nil
        case let status? where (500...599).contains(status):
            return nil
        case nil where failure.isRecoverableDrop:
            return nil
        default:
            return .failed(LiveCallError(failure))
        }
    }

    /// Makes `socket` the connection of the channel, unless the channel closed.
    private func adopt(_ socket: any RealtimeSocket) -> Bool {
        guard phase != .closed else {
            return false
        }
        if phase == .reconnecting {
            eventContinuation.yield(.reconnected)
        }
        phase = .open
        self.socket = socket
        opening?.resolve(.success(()))
        opening = nil
        startWriter()
        return true
    }

    /// Lets go of a connection that ended. It returns once nothing writes to it
    /// any more, so that the next one starts from the right message. Does
    /// nothing when the channel closed: ``dispose(of:)`` still has to hang up.
    private func release(_ socket: any RealtimeSocket) async {
        guard phase == .open else {
            return
        }
        phase = .reconnecting
        self.socket = nil
        await socket.close()
        writerTask?.cancel()
        await writerTask?.value
    }

    /// Delivers the events of `socket` until it ends. An error and a clean end
    /// are the same here: whether the call is over is what the next connection
    /// tells.
    private func read(from socket: any RealtimeSocket) async {
        while let text = try? await socket.receive(), phase == .open {
            if let event = LiveCallWire.event(in: text, serverText: serverText) {
                eventContinuation.yield(event)
            }
        }
    }

    // MARK: - Writing

    private func startWriter() {
        guard writerTask == nil, !outgoing.isEmpty, let socket else {
            return
        }
        writerTask = Task(name: "Live call sideband writer") {
            await self.write(to: socket)
        }
    }

    private func write(to socket: any RealtimeSocket) async {
        while phase == .open, let message = outgoing.first {
            do {
                try await socket.send(message)
            } catch {
                // The message stays the first one. Closing ends the reader too,
                // which then connects again.
                await socket.close()
                break
            }
            // Closing the channel emptied the queue.
            if !outgoing.isEmpty {
                outgoing.removeFirst()
            }
        }
        writerTask = nil
    }

    // MARK: - Closing

    /// Ends the channel; does nothing when it already ended.
    private func finish(_ end: LiveCallEnd) {
        guard phase != .closed else {
            return
        }
        phase = .closed
        outgoing.removeAll()
        if case let .failed(error) = end {
            opening?.resolve(.failure(error))
        } else {
            opening?.resolve(.failure(LiveCallError.channelClosed))
        }
        opening = nil
        eventContinuation.yield(.ended(end))
        eventContinuation.finish()

        // There is still a connection only when the channel is closed from here.
        let connected = socket
        socket = nil
        disposalTask = Task(name: "Live call sideband disposal") {
            await self.dispose(of: connected)
        }
    }

    /// Hangs up and closes the connection, then stops the tasks: before, the
    /// cancellation would close the connection first.
    private func dispose(of socket: (any RealtimeSocket)?) async {
        if let socket {
            let hangUp = Task(name: "Live call hang-up") {
                _ = try? await socket.send(LiveCallWire.closeMessage)
            }
            let deadline = Task(name: "Live call hang-up deadline") { [timing] in
                guard (try? await Task.sleep(for: timing.hangUp)) != nil else {
                    return
                }
                hangUp.cancel()
            }
            await hangUp.value
            deadline.cancel()
            await socket.close()
        }
        connectionTask?.cancel()
        writerTask?.cancel()
    }
}
