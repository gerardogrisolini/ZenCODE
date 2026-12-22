//
//  RemoteHTTPConnectionPool.swift
//  ZenCODE
//
//  Keep-alive reuse of the HTTP/1.1 connections of the remote transport.
//

import Foundation
import NIOCore
import NIOHTTP1
import Synchronization

/// Limits of the idle HTTP/1.1 connections one transport keeps for reuse.
struct RemoteHTTPConnectionPoolConfiguration: Sendable {
    /// How long a connection may stay idle and still be reused. Deliberately
    /// well below the keep-alive timeouts servers usually apply (60 seconds and
    /// more), so that a reused connection is rarely one the server is closing.
    var idleTimeout: Duration = .seconds(20)
    /// Idle connections kept for one endpoint.
    var maximumIdleConnectionsPerEndpoint = 4
    /// Idle connections kept for all endpoints together.
    var maximumIdleConnections = 16
    /// Monotonic clock deciding whether an idle connection is still within
    /// its idle timeout when a request asks for it; injected by tests. The
    /// timer that closes an expired connection runs on real time.
    var now: @Sendable () -> ContinuousClock.Instant = { .now }

    static let `default` = Self()
}

/// Idle HTTP/1.1 connections of one `RemoteTransportCore`, kept for reuse.
///
/// A connection enters only through ``park(_:after:)``, after a response that
/// ended cleanly, and leaves through ``checkOut(_:)`` (reuse), its idle
/// timeout, the end of its channel, unsolicited input, a limit, or
/// ``shutdown()``, which also runs when the transport is released. Whatever
/// leaves without being reused is closed. WebSocket connections never enter.
///
/// There is no retry: when a reused connection turns out to be closed, the
/// request fails like any other connection failure. The idle timeout and the
/// liveness check of ``checkOut(_:)`` keep that window small.
final class RemoteHTTPConnectionPool: Sendable {
    /// The endpoint a connection can be reused for: scheme, host, port, and the
    /// whole TLS configuration (verification hostname and trust roots).
    struct Key: Hashable, Sendable {
        let isSecure: Bool
        let host: String
        let port: Int
        let serverName: String?
        let additionalTrustRootPEMs: [Data]

        init(endpoint: RemoteTransportEndpoint, tls: RemoteTransportTLSConfiguration) {
            isSecure = endpoint.isSecure
            host = endpoint.host.lowercased()
            port = endpoint.port
            // A cleartext connection has no TLS state to tell apart.
            serverName = endpoint.isSecure ? tls.serverName : nil
            additionalTrustRootPEMs = endpoint.isSecure ? tls.additionalTrustRootPEMs : []
        }
    }

    private struct Entry {
        let connection: RemoteHTTPConnection
        let idleSince: ContinuousClock.Instant
        /// Tells this stay in the pool from an earlier one of the same
        /// connection, for the expiry timer.
        let generation: UInt64
        /// The timer that closes the connection at the end of its idle
        /// timeout, cancelled when the connection leaves the pool before.
        var expiry: Scheduled<Void>?
    }

    private struct State {
        /// Per endpoint, ordered from least to most recently used.
        var entries: [Key: [Entry]] = [:]
        var count = 0
        var nextGeneration: UInt64 = 0
        var isShutDown = false
    }

    private let configuration: RemoteHTTPConnectionPoolConfiguration
    private let state = Mutex(State())

    init(configuration: RemoteHTTPConnectionPoolConfiguration = .default) {
        self.configuration = configuration
    }

    /// Number of idle connections.
    var idleConnectionCount: Int {
        state.withLock { $0.count }
    }

    /// Takes the most recently used idle connection for `key` that is still
    /// within its idle timeout and still reusable (see
    /// ``RemoteHTTPConnection/isReusable``). Expired and unusable connections
    /// found on the way are closed.
    func checkOut(_ key: Key) -> RemoteHTTPConnection? {
        let now = configuration.now()
        var removed: [Entry] = []
        let connection = state.withLock { state -> RemoteHTTPConnection? in
            guard !state.isShutDown, var entries = state.entries[key] else {
                return nil
            }
            defer {
                state.entries[key] = entries.isEmpty ? nil : entries
            }
            while let entry = entries.popLast() {
                state.count -= 1
                removed.append(entry)
                if entry.idleSince.duration(to: now) < configuration.idleTimeout,
                   entry.connection.reserve() {
                    return entry.connection
                }
            }
            return nil
        }
        for entry in removed {
            entry.expiry?.cancel()
            if entry.connection !== connection {
                entry.connection.closeIfUnused()
            }
        }
        return connection
    }

    /// Parks `connection` for reuse after `exchange`, whose response ended
    /// cleanly. Returns `false` when the connection must be closed instead: the
    /// caller cancelled or released the exchange (its lease is closed), the
    /// run-task was cancelled, or the connection is not reusable (its channel
    /// ended, or input arrived after the response). The pool is left unchanged,
    /// but the exchange's lease may already be detached when it is the
    /// connection's own checks that fail; that is harmless, because the caller
    /// closes the channel itself (the run-task leaves `executeThenClose`).
    ///
    /// On success the exchange's lease is detached, so no later close through
    /// it reaches a channel that now belongs to another request.
    ///
    /// The first time a connection is parked it also gets its unusable handler
    /// (see ``RemoteHTTPConnection/closeWhenUnusable(removingFrom:)``). That
    /// happens before the connection turns idle, hence before it can be taken
    /// from the pool, and before it has an entry. A handler that runs before
    /// `connection.park` leaves the connection, still serving, alone, and
    /// `connection.park` then refuses it, because the guard already reports it
    /// unusable. One that runs after it closes the connection; when that is
    /// before the entry exists it finds nothing to remove, and the recheck of
    /// ``RemoteHTTPConnection/isReusable`` that follows the insertion removes
    /// the entry. One that runs after the insertion removes the entry itself.
    func park(_ connection: RemoteHTTPConnection, after exchange: RemoteHTTPExchange) -> Bool {
        guard !Task.isCancelled,
              connection.isReusable,
              !state.withLock({ $0.isShutDown }),
              exchange.lease.detach() else {
            return false
        }
        connection.closeWhenUnusable(removingFrom: self)
        guard connection.park(after: exchange) else {
            return false
        }
        exchange.runDidFinish()

        let now = configuration.now()
        var evicted: [Entry] = []
        let stored = state.withLock { state -> UInt64? in
            guard !state.isShutDown,
                  configuration.maximumIdleConnectionsPerEndpoint > 0,
                  configuration.maximumIdleConnections > 0 else {
                return nil
            }
            var entries = state.entries[connection.key] ?? []
            if entries.count >= configuration.maximumIdleConnectionsPerEndpoint {
                let excess = entries.count - configuration.maximumIdleConnectionsPerEndpoint + 1
                evicted.append(contentsOf: entries.prefix(excess))
                entries.removeFirst(excess)
                state.count -= excess
            }
            state.nextGeneration += 1
            entries.append(Entry(connection: connection, idleSince: now, generation: state.nextGeneration))
            state.entries[connection.key] = entries
            state.count += 1
            while state.count > configuration.maximumIdleConnections,
                  let oldest = Self.removeOldest(from: &state, sparing: connection) {
                evicted.append(oldest)
            }
            return state.nextGeneration
        }
        Self.close(evicted)
        guard let generation = stored else {
            connection.closeIfUnused()
            return true
        }
        guard connection.isReusable else {
            // The connection stopped being reusable while it was being
            // parked: its unusable handler may have run before the entry
            // existed.
            remove(connection)
            connection.closeIfUnused()
            return true
        }
        // The run-task of the connection is still alive here, so its event loop
        // is too, even while an owned group is being shut down. The timer
        // holds neither the pool nor the connection, and it is cancelled when
        // the connection leaves the pool before it fires.
        let expiry = connection.channel.eventLoop.scheduleTask(
            in: Self.timeAmount(configuration.idleTimeout)
        ) { [weak self, weak connection] in
            guard let self, let connection else {
                return
            }
            expire(connection, generation: generation)
        }
        let isStillParked = state.withLock { state -> Bool in
            guard var entries = state.entries[connection.key],
                  let index = entries.firstIndex(where: { $0.generation == generation }) else {
                return false
            }
            entries[index].expiry = expiry
            state.entries[connection.key] = entries
            return true
        }
        if !isStillParked {
            expiry.cancel()
        }
        return true
    }

    /// Removes `connection` when it is idle, without closing it.
    func remove(_ connection: RemoteHTTPConnection) {
        let entry = state.withLock { state in
            Self.remove(connection, generation: nil, from: &state)
        }
        entry?.expiry?.cancel()
    }

    /// Stops pooling and returns the idle connections, which the caller closes.
    func shutdown() -> [RemoteHTTPConnection] {
        let entries = state.withLock { state -> [Entry] in
            state.isShutDown = true
            let entries = state.entries.values.flatMap { $0 }
            state.entries.removeAll()
            state.count = 0
            return entries
        }
        for entry in entries {
            entry.expiry?.cancel()
        }
        return entries.map(\.connection)
    }

    private func expire(_ connection: RemoteHTTPConnection, generation: UInt64) {
        let entry = state.withLock { state in
            Self.remove(connection, generation: generation, from: &state)
        }
        if entry != nil {
            connection.closeIfUnused()
        }
    }

    /// Closes connections that left the pool without being reused.
    private static func close(_ entries: [Entry]) {
        for entry in entries {
            entry.expiry?.cancel()
            entry.connection.closeIfUnused()
        }
    }

    private static func remove(
        _ connection: RemoteHTTPConnection,
        generation: UInt64?,
        from state: inout State
    ) -> Entry? {
        guard var entries = state.entries[connection.key],
              let index = entries.firstIndex(where: { $0.connection === connection }) else {
            return nil
        }
        if let generation, entries[index].generation != generation {
            return nil
        }
        let entry = entries.remove(at: index)
        state.entries[connection.key] = entries.isEmpty ? nil : entries
        state.count -= 1
        return entry
    }

    private static func removeOldest(
        from state: inout State,
        sparing spared: RemoteHTTPConnection
    ) -> Entry? {
        var oldest: Entry?
        for entries in state.entries.values {
            guard let first = entries.first(where: { $0.connection !== spared }) else {
                continue
            }
            if oldest == nil || first.generation < oldest!.generation {
                oldest = first
            }
        }
        guard let oldest else {
            return nil
        }
        return remove(oldest.connection, generation: nil, from: &state)
    }

    private static func timeAmount(_ duration: Duration) -> TimeAmount {
        let components = duration.components
        let nanoseconds = components.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !nanoseconds.overflow else {
            return .nanoseconds(.max)
        }
        let total = nanoseconds.partialValue.addingReportingOverflow(components.attoseconds / 1_000_000_000)
        return .nanoseconds(total.overflow ? .max : max(0, total.partialValue))
    }
}
