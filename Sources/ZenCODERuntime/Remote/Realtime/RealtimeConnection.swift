//
//  RealtimeConnection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The WebSocket connection of a live (realtime) voice session: the socket
//  abstraction and its production adapter over the remote transport, the
//  reassembly of WebSocket frames into text messages, and the connection actor
//  that runs the dialect handshake, forwards the normalized server events,
//  and bounds the outgoing queue and the lifetime of the connection. Resuming
//  a dropped session is up to the client that owns the connection.
//

import Foundation
import Synchronization

// MARK: - Socket

/// A text WebSocket as the live connection sees it. The production adapter
/// wraps the remote transport; tests inject a fake.
package protocol RealtimeSocket: Sendable {
    /// Sends `text` as one text message.
    func send(_ text: String) async throws
    /// The text of the next complete message, or `nil` when the peer closed
    /// the socket cleanly. Throws a `RealtimeFailure` (or the transport's
    /// error) when the socket failed or the peer closed it abnormally.
    func receive() async throws -> String?
    /// Closes the socket, ignoring errors. Idempotent.
    func close() async
}

// MARK: - Connection

/// An event of a live connection.
package enum RealtimeConnectionEvent: Sendable, Equatable {
    /// A normalized server event.
    case event(RealtimeServerEvent)
    /// The connection ended. It is always the last event of the stream.
    /// `nil` means that the owner closed it with ``RealtimeConnection/close()``;
    /// otherwise it is the reason, which may be a clean close by the peer
    /// (`.webSocketClosed` without a code).
    case closed(RealtimeFailure?)
}

/// One WebSocket connection of a live session, from the dialect handshake to
/// its end. A connection is used once: ``open(configuration:)`` is called a
/// single time, and a new connection is a new instance.
///
/// Usage:
/// 1. Create the connection and start reading ``events``.
/// 2. `try await open(configuration:)` connects and runs the handshake. It
///    returns when the server reports the session ready.
/// 3. Send control messages with ``send(_:)``, microphone audio with
///    ``sendAudio(_:)``, and screen frames with ``sendScreenFrame(_:)``.
/// 4. ``events`` delivers the server events and ends with exactly one
///    `.closed`. Call ``close()`` when done: a connection that is dropped
///    without being closed stays alive until the peer closes it.
///
/// The connection never decides what to do after a failure. A provider
/// `.failure` event does not close it, a `goAway` event is only forwarded, and
/// a dropped session is resumed by the owner with a new connection.
package actor RealtimeConnection {
    private enum Phase {
        case idle
        case opening
        case ready
        case closed
    }

    /// The capacity of ``events``. When the consumer is slower, the oldest
    /// events are dropped; the final `.closed` is never dropped.
    private static let eventBufferLimit = 1_024

    /// The events of the connection, in order, ending with exactly one
    /// ``RealtimeConnectionEvent/closed(_:)``.
    ///
    /// The handshake events (`awaitingConfiguration` and `ready`) and events
    /// with no effect (`ignored`) are consumed by the connection and never
    /// forwarded: ``open(configuration:)`` returning is the signal that the
    /// session is ready. Every other event is forwarded in order, and a
    /// `failure` after the handshake does not close the connection by itself.
    ///
    /// If the connection fails or closes during ``open(configuration:)``, the
    /// stream ends with `.closed` carrying the same failure that `open` throws.
    nonisolated package let events: AsyncStream<RealtimeConnectionEvent>

    private let eventContinuation: AsyncStream<RealtimeConnectionEvent>.Continuation
    private let dialect: any RealtimeDialect
    private let socketFactory: RealtimeSocketFactory
    private let readyTimeout: Duration
    private let outgoingCapacity: Int
    /// How many messages that are queued or being written still let microphone
    /// audio in: half of the capacity, so that audio never takes the room that
    /// a control message needs.
    private let audioQueueLimit: Int
    private let lifetimeOverride: Duration?

    private var phase = Phase.idle
    private var socket: (any RealtimeSocket)?
    private var outgoing: AsyncStream<String>.Continuation?
    /// The messages accepted by the outgoing queue and not yet written: the
    /// queued ones plus the one being written.
    private var pendingOutgoing = 0
    private var handshake: RealtimeHandshakeGate?
    /// The serialized configuration, kept until the server asks for it.
    private var pendingConfiguration: String?
    private var closeFailure: RealtimeFailure?
    private var goAwayReceived = false
    private var readerTask: Task<Void, Never>?
    private var writerTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var disposalTask: Task<Void, Never>?

    /// - Parameters:
    ///   - dialect: The wire protocol of the provider.
    ///   - socketFactory: Creates the socket when the connection opens.
    ///   - readyTimeout: How long the handshake may take after the socket is
    ///     connected.
    ///   - outgoingCapacity: How many messages may wait to be written. A
    ///     control message beyond it closes the connection with `.overflow`.
    ///     Microphone audio only gets half of it (at least one message): a
    ///     chunk is dropped when that many messages are already waiting or
    ///     being written, so audio can never overflow the queue for a control
    ///     message.
    ///   - lifetimeOverride: Replaces the dialect's maximum connection
    ///     lifetime (for tests).
    package init(
        dialect: any RealtimeDialect,
        socketFactory: @escaping RealtimeSocketFactory,
        readyTimeout: Duration = .seconds(20),
        outgoingCapacity: Int = 64,
        lifetimeOverride: Duration? = nil
    ) {
        let (stream, continuation) = AsyncStream<RealtimeConnectionEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.eventBufferLimit)
        )
        events = stream
        eventContinuation = continuation
        self.dialect = dialect
        self.socketFactory = socketFactory
        self.readyTimeout = readyTimeout
        self.outgoingCapacity = max(1, outgoingCapacity)
        audioQueueLimit = max(1, outgoingCapacity / 2)
        self.lifetimeOverride = lifetimeOverride
    }

    /// Whether the handshake completed and the connection is still open.
    package var isReady: Bool {
        phase == .ready
    }

    /// Whether the connection ended, for any reason. ``events`` has delivered
    /// or is about to deliver its `.closed`.
    package var isClosed: Bool {
        phase == .closed
    }

    // MARK: - Opening

    /// Connects, runs the handshake, and returns when the session is ready.
    ///
    /// With a dialect that sends the configuration first the message goes out
    /// as soon as the socket opens; otherwise it goes out when the server
    /// asks for it. Throws:
    /// - `RealtimeFailure(.timeout)` when the session is not ready within the
    ///   ready timeout;
    /// - the failure of the socket, of a provider `failure` event, or of a
    ///   close that happened before the session was ready;
    /// - `RealtimeFailure(.disconnected)` when the connection was closed or
    ///   already opened;
    /// - `CancellationError` when the calling task is cancelled.
    ///
    /// In every failure case the connection is closed and `events` ends with
    /// `.closed`; a cancellation is a local close (`.closed(nil)`).
    package func open(configuration: RealtimeSessionConfiguration) async throws {
        guard phase == .idle else {
            throw RealtimeFailure(.disconnected)
        }
        phase = .opening

        let configurationText: String
        do {
            configurationText = try RealtimeWireJSON.encode(dialect.configurationMessage(configuration))
        } catch {
            throw await openingFailure(error)
        }

        let opened: any RealtimeSocket
        do {
            opened = try await socketFactory()
        } catch {
            throw await openingFailure(error)
        }
        // The connection may have been closed or cancelled while connecting.
        guard phase == .opening else {
            await opened.close()
            throw RealtimeFailure(.disconnected)
        }
        if Task.isCancelled {
            await opened.close()
            throw await openingFailure(CancellationError())
        }

        let gate = RealtimeHandshakeGate()
        handshake = gate
        socket = opened
        let (messages, continuation) = AsyncStream<String>.makeStream(
            bufferingPolicy: .bufferingOldest(outgoingCapacity)
        )
        outgoing = continuation
        writerTask = Task(name: "Realtime connection writer") {
            await self.runWriter(socket: opened, messages: messages)
        }
        readerTask = Task(name: "Realtime connection reader") {
            await self.runReader(socket: opened)
        }

        if dialect.sendsConfigurationFirst {
            queueConfiguration(configurationText)
        } else {
            pendingConfiguration = configurationText
        }

        let timeout = Task(name: "Realtime ready timeout") { [readyTimeout] in
            guard (try? await Task.sleep(for: readyTimeout)) != nil else {
                return
            }
            gate.resolve(.failure(RealtimeFailure(.timeout)))
        }
        defer { timeout.cancel() }
        do {
            try await gate.wait()
        } catch {
            throw await openingFailure(error)
        }
    }

    /// Closes the connection after a failed open and returns the error that
    /// `open` throws: the failure the connection ended with.
    private func openingFailure(_ error: any Error) async -> any Error {
        if error is CancellationError {
            terminate(nil)
            await disposalTask?.value
            return CancellationError()
        }
        let failure = RealtimeFailure.transportFailure(error)
        terminate(failure)
        await disposalTask?.value
        return closeFailure ?? failure
    }

    // MARK: - Sending

    /// Queues a control message (a tool result, a text input, a cancellation)
    /// for the server. The message is serialized with
    /// ``RealtimeWireJSON/encode(_:)``.
    ///
    /// The parameter is `sending` because `[String: Any]` is not `Sendable`:
    /// pass a dictionary that the caller does not use afterwards, such as the
    /// result of a dialect method. To send a dictionary that the caller keeps,
    /// serialize it first and use ``send(encoded:)``.
    ///
    /// Throws `RealtimeFailure(.disconnected)` when the connection is not
    /// ready or already closed, and `RealtimeFailure(.unknown)` when the
    /// message is not valid JSON. When the outgoing queue is full (its whole
    /// capacity, not the half that audio may use) it closes
    /// the connection with `.closed(RealtimeFailure(.overflow))` and throws
    /// the same failure.
    package func send(_ message: sending [String: Any]) throws {
        try send(encoded: RealtimeWireJSON.encode(message))
    }

    /// Queues a control message that is already serialized JSON text. See
    /// ``send(_:)`` for the failures.
    package func send(encoded text: String) throws {
        guard phase == .ready, let outgoing else {
            throw RealtimeFailure(.disconnected)
        }
        switch yield(text, to: outgoing) {
        case .enqueued:
            return
        case .dropped:
            let failure = RealtimeFailure(.overflow)
            terminate(failure)
            throw failure
        case .terminated:
            throw RealtimeFailure(.disconnected)
        @unknown default:
            throw RealtimeFailure(.disconnected)
        }
    }

    /// Queues a chunk of PCM16 microphone audio, best effort: the chunk is
    /// dropped without an error when the connection is not ready or when the
    /// messages waiting to be written (the queued ones and the one being
    /// written) already reach half of the outgoing capacity, or one message if
    /// the capacity is smaller. Audio therefore never takes the room of control
    /// messages, which are only limited by the full capacity.
    package func sendAudio(_ pcm16: Data) {
        guard phase == .ready, let outgoing, pendingOutgoing < audioQueueLimit,
              let text = try? RealtimeWireJSON.encode(dialect.audioInput(pcm16: pcm16)) else {
            return
        }
        _ = yield(text, to: outgoing)
    }

    /// Queues the messages of one screen frame (or of the removal of one),
    /// best effort like the microphone audio: they are queued only when the
    /// connection is ready and the messages waiting to be written, these
    /// included, stay within the half of the outgoing capacity that audio may
    /// use. Otherwise nothing is queued, no error is raised, and the
    /// connection stays open: the caller tries again later with the latest
    /// frame. Returns whether the messages were queued; an empty list, or a
    /// message that is not valid JSON, queues nothing.
    ///
    /// The parameter is `sending` for the reason given in ``send(_:)``.
    package func sendScreenFrame(_ messages: sending [[String: Any]]) -> Bool {
        guard phase == .ready, let outgoing, !messages.isEmpty,
              pendingOutgoing + messages.count <= audioQueueLimit else {
            return false
        }
        var texts: [String] = []
        for message in messages {
            guard let text = try? RealtimeWireJSON.encode(message) else {
                return false
            }
            texts.append(text)
        }
        // The queued messages are at most the ones waiting to be written, which
        // stay within the audio limit and so within the capacity: every
        // message is accepted.
        for text in texts {
            guard case .enqueued = yield(text, to: outgoing) else {
                return false
            }
        }
        return true
    }

    // MARK: - Closing

    /// Closes the connection: the close frame is sent, the tasks stop, and
    /// `events` ends with `.closed(nil)` unless it already ended. Idempotent;
    /// it returns after the socket is closed, also when another cause closed
    /// the connection first.
    package func close() async {
        terminate(nil)
        await disposalTask?.value
    }

    /// Ends the connection with `failure` (`nil` for a local close). Does
    /// nothing when it already ended. The socket and the tasks are disposed of
    /// by ``disposalTask``.
    private func terminate(_ failure: RealtimeFailure?) {
        guard phase != .closed else {
            return
        }
        phase = .closed
        closeFailure = failure
        outgoing?.finish()
        outgoing = nil
        pendingConfiguration = nil
        handshake?.resolve(.failure(failure ?? RealtimeFailure(.disconnected)))
        handshake = nil
        eventContinuation.yield(.closed(failure))
        eventContinuation.finish()

        let closing = socket
        socket = nil
        disposalTask = Task(name: "Realtime connection disposal") {
            await self.dispose(socket: closing)
        }
    }

    /// Closes the socket first, so that the close frame is written before the
    /// reader and the writer are cancelled, then stops every task.
    private func dispose(socket: (any RealtimeSocket)?) async {
        await socket?.close()
        readerTask?.cancel()
        writerTask?.cancel()
        watchdogTask?.cancel()
        readerTask = nil
        writerTask = nil
        watchdogTask = nil
    }

    // MARK: - Reading

    private func runReader(socket: any RealtimeSocket) async {
        var parser = dialect.makeParser()
        do {
            while let text = try await socket.receive() {
                let parsed = try parser.parse(text)
                handle(parsed)
                if phase == .closed {
                    return
                }
            }
            // The peer closed the socket cleanly.
            terminate(RealtimeFailure.webSocketClosed(code: nil))
        } catch {
            terminate(RealtimeFailure.transportFailure(error))
        }
    }

    private func handle(_ serverEvents: [RealtimeServerEvent]) {
        for event in serverEvents {
            guard phase != .closed else {
                return
            }
            switch event {
            case .awaitingConfiguration:
                if let text = pendingConfiguration {
                    pendingConfiguration = nil
                    queueConfiguration(text)
                }
            case .ready:
                becomeReady()
            case .ignored:
                continue
            case let .failure(failure) where phase == .opening:
                // A failure before the session is ready fails the open.
                terminate(failure)
            case .goAway:
                goAwayReceived = true
                eventContinuation.yield(.event(event))
            default:
                eventContinuation.yield(.event(event))
            }
        }
    }

    private func becomeReady() {
        guard phase == .opening else {
            return
        }
        phase = .ready
        handshake?.resolve(.success(()))
        handshake = nil
        startWatchdog()
    }

    // MARK: - Writing

    private func runWriter(socket: any RealtimeSocket, messages: AsyncStream<String>) async {
        for await text in messages {
            do {
                try await socket.send(text)
                pendingOutgoing -= 1
            } catch {
                terminate(RealtimeFailure.transportFailure(error))
                return
            }
        }
    }

    /// Adds `text` to the outgoing queue and counts it when it is accepted.
    private func yield(
        _ text: String,
        to outgoing: AsyncStream<String>.Continuation
    ) -> AsyncStream<String>.Continuation.YieldResult {
        let result = outgoing.yield(text)
        if case .enqueued = result {
            pendingOutgoing += 1
        }
        return result
    }

    /// Queues the configuration message. Unlike ``send(encoded:)`` it is
    /// accepted while the connection is opening.
    private func queueConfiguration(_ text: String) {
        guard let outgoing else {
            terminate(RealtimeFailure(.disconnected))
            return
        }
        switch yield(text, to: outgoing) {
        case .enqueued:
            return
        case .dropped:
            terminate(RealtimeFailure(.overflow))
        case .terminated:
            terminate(RealtimeFailure(.disconnected))
        @unknown default:
            terminate(RealtimeFailure(.disconnected))
        }
    }

    // MARK: - Lifetime

    /// Starts the watchdog that ends the connection when it outlives the
    /// maximum lifetime without the server having announced `goAway`.
    private func startWatchdog() {
        guard let lifetime = lifetimeOverride ?? dialect.connectionLifetime else {
            return
        }
        watchdogTask = Task(name: "Realtime connection lifetime") {
            guard (try? await Task.sleep(for: lifetime)) != nil else {
                return
            }
            self.lifetimeElapsed()
        }
    }

    private func lifetimeElapsed() {
        // After `goAway` the owner decides how to end the connection.
        guard phase == .ready, !goAwayReceived else {
            return
        }
        terminate(RealtimeFailure(.sessionExpired))
    }
}
