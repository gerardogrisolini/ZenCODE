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

/// Creates a connected socket. It throws when the connection cannot be
/// established; any error is mapped with `RealtimeFailure.transportFailure`.
package typealias RealtimeSocketFactory = @Sendable () async throws -> any RealtimeSocket

// MARK: - Frame assembler

/// Reassembles the WebSocket frames of one connection into complete text
/// messages. It is a pure value: it never touches the network.
///
/// Text and binary frames are joined with their `continuation` frames until the
/// final one. A binary message must be valid UTF-8. A message above
/// ``maximumMessageBytes`` is an `.overflow` failure. Ping and pong frames are
/// ignored: the transport already answers a ping with a pong. The close reason
/// is never kept or shown; only the close code is evidence. The one use of the
/// reason is to tell a depleted quota from a server error on a 1011 close (see
/// ``closeFailure(code:reason:)``), by matching it against a closed list of
/// tokens.
package struct RealtimeFrameAssembler: Sendable, Equatable {
    /// The longest reassembled message accepted by default.
    package static let defaultMaximumMessageBytes = 16 * 1_024 * 1_024

    /// What a frame contributed.
    package enum Output: Sendable, Equatable {
        /// No complete message yet: a fragment was stored, or the frame was a
        /// control frame without effect.
        case pending
        /// A complete message.
        case message(String)
        /// The peer closed the connection cleanly.
        case closed
    }

    package let maximumMessageBytes: Int
    /// The bytes of the fragmented message in progress.
    private var fragments: Data?

    package init(maximumMessageBytes: Int = RealtimeFrameAssembler.defaultMaximumMessageBytes) {
        self.maximumMessageBytes = maximumMessageBytes
    }

    /// Takes the next frame. Throws a `RealtimeFailure` for a message that is
    /// invalid (`.invalidEvent`: not UTF-8, or fragments out of sequence), too
    /// long (`.overflow`), or a close that is not clean (see
    /// ``closeFailure(code:reason:)``).
    package mutating func append(_ frame: RemoteWebSocketFrame) throws -> Output {
        switch frame {
        case let .text(text, final):
            guard fragments == nil else {
                throw RealtimeFailure(.invalidEvent)
            }
            guard text.utf8.count <= maximumMessageBytes else {
                throw RealtimeFailure(.overflow)
            }
            if final {
                return .message(text)
            }
            fragments = Data(text.utf8)
            return .pending

        case let .binary(data, final):
            guard fragments == nil else {
                throw RealtimeFailure(.invalidEvent)
            }
            guard data.count <= maximumMessageBytes else {
                throw RealtimeFailure(.overflow)
            }
            if final {
                return .message(try Self.text(of: data))
            }
            fragments = data
            return .pending

        case let .continuation(data, final):
            guard var message = fragments else {
                throw RealtimeFailure(.invalidEvent)
            }
            // Release the stored copy first, so that appending does not copy.
            fragments = nil
            guard message.count + data.count <= maximumMessageBytes else {
                throw RealtimeFailure(.overflow)
            }
            message.append(data)
            if final {
                return .message(try Self.text(of: message))
            }
            fragments = message
            return .pending

        case .ping, .pong:
            return .pending

        case let .close(code, reason):
            fragments = nil
            if let failure = Self.closeFailure(code: code, reason: reason) {
                throw failure
            }
            return .closed
        }
    }

    /// The failure of a close frame with `code`, or `nil` when the close is
    /// clean (no code, or 1000).
    ///
    /// - 1003, 1007 and 1008: the provider refused the configuration or the
    ///   data, so it is a `.providerError`, which a retry would only repeat.
    /// - 1011 whose `reason` reports a depleted quota, balance, or billing
    ///   limit (see ``quotaCloseReasonTokens``): a `.quota`. Gemini Live ends a
    ///   session this way when the prepaid credits run out, right after the
    ///   setup, and a retry would only repeat it.
    /// - Any other 1011, and 1012 and 1013: a `.serverError`.
    /// - Any other code, including 1001 (going away): `.webSocketClosed`.
    ///
    /// The `reason` is only matched, never stored: the failure carries the code
    /// alone. The rule is not specific to Gemini: it applies to the close of
    /// every live provider.
    ///
    /// Trade-off: the reason is free text, and a close frame has no status code
    /// like the `error` message of Gemini Live, which tells a rate limit
    /// (`RESOURCE_EXHAUSTED` with code 429, `.rateLimited`) from a depleted
    /// quota. A rate limit whose text names the quota, such as the standard
    /// text of a Gemini 429 ("You exceeded your current quota, please check
    /// your plan and billing details."), that ends in a 1011 close is therefore
    /// a `.quota`: the user is told to check the plan and billing instead of to
    /// wait a moment. Neither is a recoverable drop, so a reconnection behaves
    /// the same; only the message differs, and it is closer to the cause than
    /// the `.serverError` that the close was before.
    package static func closeFailure(code: UInt16?, reason: String? = nil) -> RealtimeFailure? {
        guard let code else {
            return nil
        }
        let closeCode = Int(code)
        switch code {
        case 1000:
            return nil
        case 1003, 1007, 1008:
            return RealtimeFailure(.providerError, closeCode: closeCode)
        case 1011 where reportsQuotaDepletion(reason):
            return RealtimeFailure(.quota, closeCode: closeCode)
        case 1011, 1012, 1013:
            return RealtimeFailure(.serverError, closeCode: closeCode)
        default:
            return RealtimeFailure.webSocketClosed(code: closeCode)
        }
    }

    /// The lowercase fragments of a close reason that name a depleted quota,
    /// balance, or billing limit. Anything else in a reason is ignored.
    package static let quotaCloseReasonTokens = [
        "credits are depleted", "quota", "billing", "resource_exhausted"
    ]

    private static func reportsQuotaDepletion(_ reason: String?) -> Bool {
        guard let reason = reason?.lowercased(), !reason.isEmpty else {
            return false
        }
        return quotaCloseReasonTokens.contains { reason.contains($0) }
    }

    private static func text(of data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else {
            throw RealtimeFailure(.invalidEvent)
        }
        return text
    }
}

// MARK: - Production sockets

/// The production sockets of the live connection.
package enum RealtimeSockets {
    /// How long a WebSocket upgrade may take.
    private static let connectTimeout: Duration = .seconds(30)
    /// How long a close may wait for the close frame to be written before the
    /// channel is closed anyway.
    fileprivate static let closeGracePeriod: Duration = .seconds(2)

    /// A factory that opens a WebSocket to `match` over `transport`. Every call
    /// opens a new connection.
    package static func production(
        transport: RemoteTransportCore,
        match: RealtimeModelMatch
    ) -> RealtimeSocketFactory {
        let request = webSocketRequest(for: match)
        return {
            let connection = try await transport.connectWebSocket(request)
            return RemoteRealtimeSocket(connection: connection)
        }
    }

    /// The upgrade request of `match`: its endpoint (which never contains the
    /// API key) and its authentication headers.
    package static func webSocketRequest(for match: RealtimeModelMatch) -> RemoteWebSocketRequest {
        RemoteWebSocketRequest(url: match.endpoint, headers: match.headers, timeout: connectTimeout)
    }
}

/// Adapts a transport WebSocket to ``RealtimeSocket``. It reassembles the
/// frames and maps the close codes and the transport errors to
/// `RealtimeFailure`. Only the single reader of the live connection calls
/// `receive()`.
private actor RemoteRealtimeSocket: RealtimeSocket {
    private let connection: RemoteWebSocketConnection
    private var assembler = RealtimeFrameAssembler()

    init(connection: RemoteWebSocketConnection) {
        self.connection = connection
    }

    func send(_ text: String) async throws {
        do {
            try await connection.send(.text(text))
        } catch {
            throw Self.mapped(error)
        }
    }

    func receive() async throws -> String? {
        while true {
            let frame: RemoteWebSocketFrame?
            do {
                frame = try await connection.receive()
            } catch {
                throw Self.mapped(error)
            }
            // The transport reports a clean closure of the channel as `nil`.
            guard let frame else {
                return nil
            }
            switch try assembler.append(frame) {
            case .pending:
                continue
            case let .message(text):
                return text
            case .closed:
                return nil
            }
        }
    }

    /// Sends the close frame and closes the channel. If the frame is not
    /// written within the grace period, or the caller is cancelled, the close
    /// is cancelled, which makes the transport close the channel at once.
    func close() async {
        let connection = connection
        let closing = Task(name: "Realtime socket close") {
            _ = try? await connection.close(code: 1000)
        }
        let deadline = Task(name: "Realtime socket close deadline") {
            guard (try? await Task.sleep(for: RealtimeSockets.closeGracePeriod)) != nil else {
                return
            }
            closing.cancel()
        }
        await withTaskCancellationHandler {
            await closing.value
        } onCancel: {
            closing.cancel()
        }
        deadline.cancel()
    }

    private static func mapped(_ error: any Error) -> any Error {
        if error is CancellationError {
            return error
        }
        return RealtimeFailure.transportFailure(error)
    }
}

// MARK: - Handshake gate

/// A one-shot gate that the handshake waits on. It resolves exactly once, with
/// success or a failure, from any thread, and a cancelled wait resolves it with
/// `CancellationError` so that the waiting task is never left parked.
private final class RealtimeHandshakeGate: Sendable {
    private enum State: Sendable {
        case waiting
        case parked(CheckedContinuation<Void, any Error>)
        case resolved(Result<Void, any Error>)
    }

    private let state = Mutex<State>(.waiting)

    /// Suspends until the gate is resolved. Only one task may wait.
    func wait() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome: Result<Void, any Error>? = state.withLock { state in
                    switch state {
                    case let .resolved(result):
                        return result
                    case .waiting:
                        state = .parked(continuation)
                        return nil
                    case .parked:
                        return .failure(RealtimeFailure(.unknown))
                    }
                }
                if let outcome {
                    continuation.resume(with: outcome)
                }
            }
        } onCancel: {
            resolve(.failure(CancellationError()))
        }
    }

    /// Resolves the gate; later calls have no effect.
    func resolve(_ result: Result<Void, any Error>) {
        let parked: CheckedContinuation<Void, any Error>? = state.withLock { state in
            switch state {
            case .resolved:
                return nil
            case .waiting:
                state = .resolved(result)
                return nil
            case let .parked(continuation):
                state = .resolved(result)
                return continuation
            }
        }
        parked?.resume(with: result)
    }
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
    /// How many times the lifetime watchdog fired, whether it closed the
    /// connection or not: a test knows from it that the lifetime elapsed.
    package private(set) var lifetimeChecks = 0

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
        lifetimeChecks += 1
        // After `goAway` the owner decides how to end the connection.
        guard phase == .ready, !goAwayReceived else {
            return
        }
        terminate(RealtimeFailure(.sessionExpired))
    }
}
