//
//  SessionLinkInvitation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The controller's side of a link before it has a peer: it listens in a
//  private folder for the one `zen` it invites.
//

import Foundation
import NIOCore
import NIOPosix
import Synchronization

/// The invitation to one other `zen`: a socket in a folder that only the user
/// can open, both removed when the first peer greets, or the invitation is
/// cancelled, times out, fails or is released.
package final class SessionLinkInvitation: Sendable {
    /// The path of the socket, which the other `zen` connects to.
    package let path: String
    private let listener: SessionLinkListener

    /// Creates the folder and starts to listen. It also removes, in the
    /// background, the folders that ended processes of the user left behind.
    package init() async throws {
        Task.detached(name: "Session link leftovers", priority: .utility) {
            SessionLinkFolder.removeLeftovers()
        }
        let folder = try SessionLinkFolder()
        let listener = SessionLinkListener(folder: folder)
        do {
            try await listener.listen()
        } catch {
            folder.remove()
            throw error
        }
        path = folder.socketPath
        self.listener = listener
    }

    deinit {
        listener.cancel()
    }

    /// The first peer that greets; an invitation has one, taken once.
    ///
    /// - Parameter timeout: How long to wait for it.
    /// - Throws: ``SessionLinkError`` when no peer connects in time, its
    ///   version of the protocol differs or the invitation is no longer open,
    ///   and `CancellationError` when the task is cancelled. The invitation is
    ///   closed then.
    package func accept(timeout: Duration) async throws -> SessionLinkPeer {
        try await listener.accept(timeout: timeout)
    }

    /// Closes the invitation and removes its folder. A peer that ``accept(timeout:)``
    /// returned stays connected.
    package func cancel() {
        listener.cancel()
    }
}

/// What the channels of an invitation work on, which does not keep the
/// invitation itself.
private final class SessionLinkListener: Sendable {
    private enum Phase {
        /// `waiter` is the call of `accept`, once it started.
        case listening(waiter: CheckedContinuation<SessionLinkPeer, any Error>?)
        /// Over, with an outcome that `accept` has not taken yet.
        case ended(Result<SessionLinkPeer, any Error>)
        case taken
    }

    private struct State {
        var phase = Phase.listening(waiter: nil)
        var server: (any Channel)?
        /// The connections that have not greeted yet.
        var candidates: [ObjectIdentifier: any Channel] = [:]
        var timeout: Scheduled<Void>?
    }

    private let folder: SessionLinkFolder
    private let state = Mutex(State())

    init(folder: SessionLinkFolder) {
        self.folder = folder
    }

    func listen() async throws {
        let server = try await ServerBootstrap(group: SessionLinkChannel.group)
            .serverChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try SessionLinkChannel.closeOnExec(channel)
                }
            }
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try self.add(channel)
                }
            }
            .bind(unixDomainSocketPath: folder.socketPath)
            .get()
        state.withLock { $0.server = server }
    }

    func accept(timeout: Duration) async throws -> SessionLinkPeer {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome: Result<SessionLinkPeer, any Error>? = state.withLock { state in
                    switch state.phase {
                    case .listening(waiter: nil):
                        state.phase = .listening(waiter: continuation)
                        state.timeout = state.server?.eventLoop.scheduleTask(in: TimeAmount(timeout)) { [weak self] in
                            _ = self?.end(.failure(SessionLinkError.noPeer))
                        }
                        return nil
                    case let .ended(outcome):
                        state.phase = .taken
                        return outcome
                    case .listening, .taken:
                        return .failure(SessionLinkError.invitationClosed)
                    }
                }
                if let outcome {
                    continuation.resume(with: outcome)
                }
            }
        } onCancel: {
            end(.failure(CancellationError()))
        }
    }

    func cancel() {
        guard !end(.failure(SessionLinkError.invitationClosed)) else { return }
        // A peer that greeted and that nobody took goes with the invitation.
        let unclaimed: SessionLinkPeer? = state.withLock { state in
            guard case let .ended(.success(peer)) = state.phase else { return nil }
            state.phase = .ended(.failure(SessionLinkError.invitationClosed))
            return peer
        }
        unclaimed?.close()
    }

    /// Sets up a connection, on its event loop.
    private func add(_ channel: any Channel) throws {
        try SessionLinkChannel.closeOnExec(channel)
        let calls = SessionLinkPendingCalls()
        // Of the connection, so no event is lost before the peer is taken.
        let (events, news) = AsyncStream.makeStream(
            of: SessionToolEvent.self,
            bufferingPolicy: .bufferingNewest(SessionLinkPeer.eventCapacity)
        )
        try SessionLinkChannel.configure(channel) { [weak self] message in
            switch message {
            case let .hello(version):
                self?.greet(channel, version: version, calls: calls, events: events)
            case let .result(id, text, isError):
                calls.receive(id: id, text: text, isError: isError)
            case let .event(event):
                news.yield(event)
            case .call, .cancel, .decision, .exit:
                break
            }
        }
        channel.closeFuture.whenComplete { [weak self] _ in
            calls.close()
            news.finish()
            self?.state.withLock { $0.candidates[ObjectIdentifier(channel)] = nil }
        }
        try state.withLock { state in
            guard case .listening = state.phase else {
                throw SessionLinkError.invitationClosed
            }
            state.candidates[ObjectIdentifier(channel)] = channel
        }
    }

    private func greet(
        _ channel: any Channel,
        version: Int,
        calls: SessionLinkPendingCalls,
        events: AsyncStream<SessionToolEvent>
    ) {
        // Only the first greeting of a connection that is still open counts.
        guard state.withLock({ $0.candidates.removeValue(forKey: ObjectIdentifier(channel)) }) != nil else {
            return
        }
        guard version == SessionLinkMessage.version else {
            channel.close(promise: nil)
            end(.failure(SessionLinkError.versionMismatch(version)))
            return
        }
        // A peer that comes too late is released, which closes it.
        end(.success(SessionLinkPeer(channel: channel, calls: calls, events: events)))
    }

    /// Ends the invitation with `outcome`, unless it already ended: it stops
    /// listening, removes the folder and closes the connections that have not
    /// greeted.
    @discardableResult
    private func end(_ outcome: Result<SessionLinkPeer, any Error>) -> Bool {
        let ended = state.withLock { state -> (
            waiter: CheckedContinuation<SessionLinkPeer, any Error>?,
            server: (any Channel)?,
            candidates: [any Channel],
            timeout: Scheduled<Void>?
        )? in
            guard case let .listening(waiter) = state.phase else { return nil }
            // Removed before anyone learns the outcome.
            folder.remove()
            state.phase = waiter == nil ? .ended(outcome) : .taken
            defer {
                state.server = nil
                state.candidates = [:]
                state.timeout = nil
            }
            return (waiter, state.server, Array(state.candidates.values), state.timeout)
        }
        guard let ended else { return false }
        ended.timeout?.cancel()
        ended.server?.close(promise: nil)
        for candidate in ended.candidates {
            candidate.close(promise: nil)
        }
        ended.waiter?.resume(with: outcome)
        return true
    }
}
