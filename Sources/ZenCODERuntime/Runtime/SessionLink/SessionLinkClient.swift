//
//  SessionLinkClient.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The side of the `zen` that was invited: it connects to the controller,
//  runs its calls, and sends it news.
//

import Foundation
import NIOCore
import NIOPosix
import Synchronization
import ToolCore

/// The `zen` that joined a link.
package final class SessionLinkClient: Sendable {
    /// Runs one call and returns what the model of the controller reads. The
    /// text of an error it throws is what that model reads.
    package typealias Handler = @Sendable (SessionLinkCall) async throws -> String

    private let channel: any Channel
    private let calls: SessionLinkRunningCalls

    private init(channel: any Channel, calls: SessionLinkRunningCalls) {
        self.channel = channel
        self.calls = calls
    }

    deinit {
        close()
    }

    /// Connects to the invitation at `path` and greets. `handler` then runs each
    /// call in a task of its own, which is cancelled when the controller gives
    /// the call up or the link closes. `onExit` is called when the controller
    /// asks this `zen` to end, and `onDecision` with the id of a request and what
    /// the user decided about it in the chat of the controller; they must not
    /// block.
    ///
    /// - Throws: ``SessionLinkError`` when the folder of the socket is not one
    ///   that only the user can open, or the invitation cannot be reached.
    package static func connect(
        path: String,
        handler: @escaping Handler,
        onExit: @escaping @Sendable () -> Void = {},
        onDecision: @escaping @Sendable (UUID, SessionToolUserAnswer) -> Void = { _, _ in }
    ) async throws -> SessionLinkClient {
        try SessionLinkFolder.requirePrivate(socketPath: path)
        let calls = SessionLinkRunningCalls(handler: handler, onExit: onExit, onDecision: onDecision)
        let channel: any Channel
        do {
            channel = try await ClientBootstrap(group: SessionLinkChannel.group)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try SessionLinkChannel.closeOnExec(channel)
                        try SessionLinkChannel.configure(channel) { message in
                            calls.receive(message, from: channel)
                        }
                    }
                }
                .connect(unixDomainSocketPath: path)
                .get()
        } catch {
            throw SessionLinkError.unreachable(path)
        }
        channel.closeFuture.whenComplete { _ in calls.close() }
        try SessionLinkChannel.send(.hello(version: SessionLinkMessage.version), on: channel)
        return SessionLinkClient(channel: channel, calls: calls)
    }

    /// Sends `event` to the controller, which answers nothing. Once the link
    /// is closed, it goes nowhere.
    ///
    /// - Throws: ``SessionLinkError`` when the event is too long for a message.
    package func send(_ event: SessionToolEvent) throws {
        try SessionLinkChannel.send(.event(event), on: channel)
    }

    /// Closes the link and cancels the calls in progress. May be called again.
    package func close() {
        calls.close()
        channel.close(promise: nil)
    }

    /// Returns once the link is closed, by either side, or the task is
    /// cancelled. Any number of tasks may wait.
    package func waitUntilClosed() async {
        await SessionLinkChannel.waitUntilClosed(channel)
    }
}

/// The calls a client is running, each in its task.
private final class SessionLinkRunningCalls: Sendable {
    private struct State {
        var tasks: [Int: Task<Void, Never>] = [:]
        var isClosed = false
    }

    private let handler: SessionLinkClient.Handler
    private let onExit: @Sendable () -> Void
    private let onDecision: @Sendable (UUID, SessionToolUserAnswer) -> Void
    private let state = Mutex(State())

    init(
        handler: @escaping SessionLinkClient.Handler,
        onExit: @escaping @Sendable () -> Void,
        onDecision: @escaping @Sendable (UUID, SessionToolUserAnswer) -> Void
    ) {
        self.handler = handler
        self.onExit = onExit
        self.onDecision = onDecision
    }

    func receive(_ message: SessionLinkMessage, from channel: any Channel) {
        switch message {
        case let .call(id, name, session, arguments):
            guard let tool = SessionTool(rawValue: name) else {
                answer(id, "Unknown session tool: “\(name)”.", isError: true, on: channel)
                return
            }
            run(id, SessionLinkCall(tool: tool, session: session, arguments: arguments), on: channel)
        case let .cancel(id):
            state.withLock { $0.tasks.removeValue(forKey: id) }?.cancel()
        case let .decision(request, answer):
            onDecision(request, answer)
        case .exit:
            onExit()
        case .hello, .result, .event:
            break
        }
    }

    func close() {
        let tasks = state.withLock { state in
            state.isClosed = true
            defer { state.tasks = [:] }
            return Array(state.tasks.values)
        }
        for task in tasks {
            task.cancel()
        }
    }

    private func run(_ id: Int, _ call: SessionLinkCall, on channel: any Channel) {
        state.withLock { state in
            guard !state.isClosed else { return }
            state.tasks[id] = Task(name: "Session link call") {
                let text: String
                var isError = false
                do {
                    text = try await self.handler(call)
                } catch {
                    text = error.localizedDescription
                    isError = true
                }
                // Nobody waits for the result of a call that was given up.
                guard self.state.withLock({ $0.tasks.removeValue(forKey: id) }) != nil else { return }
                self.answer(id, text, isError: isError, on: channel)
            }
        }
    }

    /// Sends the result of a call, or why it cannot be sent.
    private func answer(_ id: Int, _ text: String, isError: Bool, on channel: any Channel) {
        do {
            try SessionLinkChannel.send(.result(id: id, text: text, isError: isError), on: channel)
        } catch {
            let reason = "The answer of the session cannot be sent back. \(error.localizedDescription)"
            try? SessionLinkChannel.send(.result(id: id, text: reason, isError: true), on: channel)
        }
    }
}
