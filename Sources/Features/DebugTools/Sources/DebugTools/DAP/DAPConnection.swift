import Foundation
import Synchronization
import ToolCore

/// A byte pipe to a debug adapter. `incoming` finishes at end of stream.
protocol DAPTransport: Sendable {
    var incoming: AsyncStream<Data> { get }
    func send(_ data: Data) throws
    func close()
}

/// Request/response correlation and event dispatch for one adapter.
actor DAPConnection {
    typealias EventSink = @Sendable (_ name: String, _ body: JSONValue?) async -> Void
    typealias CloseSink = @Sendable () async -> Void

    private struct Pending {
        let command: String
        let resume: @Sendable (Result<JSONValue, Error>) -> Void
    }

    private let transport: any DAPTransport
    private var nextSeq = 1
    private var pending: [Int: Pending] = [:]
    private var readTask: Task<Void, Never>?
    private(set) var isClosed = false
    private(set) var rejectedReverseRequests: [String] = []

    init(transport: any DAPTransport) {
        self.transport = transport
    }

    /// Starts the read loop. Events are delivered one at a time, in order.
    func start(onEvent: @escaping EventSink, onClose: @escaping CloseSink) {
        guard readTask == nil else { return }
        let stream = transport.incoming
        readTask = Task { [weak self] in
            var parser = DAPFraming.Parser()
            for await chunk in stream {
                guard let self else { return }
                let values: [JSONValue]
                do {
                    values = try parser.append(chunk)
                } catch {
                    break
                }
                for value in values {
                    guard let message = DAPMessage(value) else { continue }
                    switch message {
                    case let .event(name, body):
                        await onEvent(name, body)
                    case let .response(requestSeq, success, command, text, body):
                        await self.complete(requestSeq, success: success, command: command, message: text, body: body)
                    case let .request(seq, command, _):
                        await self.rejectReverseRequest(seq: seq, command: command)
                    }
                }
            }
            await self?.markClosed()
            await onClose()
        }
    }

    func request(
        _ command: String,
        _ arguments: JSONValue? = nil,
        timeout: Double = DebugLimits.requestTimeoutSeconds
    ) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            post(command, arguments, timeout: timeout) { continuation.resume(with: $0) }
        }
    }

    /// Sends a request and returns as soon as the frame is written; the
    /// response is delivered to `onResult` later. Used for `launch` and
    /// `attach`, which many adapters answer only after `configurationDone`
    /// and which must reach the adapter before the configuration requests.
    func post(
        _ command: String,
        _ arguments: JSONValue? = nil,
        timeout: Double,
        onResult: @escaping @Sendable (Result<JSONValue, Error>) -> Void
    ) {
        guard !isClosed else {
            onResult(.failure(DebugToolsError.transport("the adapter connection is closed (\(command) not sent).")))
            return
        }
        let seq = nextSeq
        nextSeq += 1
        do {
            let frame = try DAPFraming.encode(DAPMessage.request(seq: seq, command: command, arguments: arguments))
            pending[seq] = Pending(command: command, resume: onResult)
            try transport.send(frame)
        } catch {
            pending[seq] = nil
            onResult(.failure(DebugToolsError.transport("unable to send \(command): \(error.localizedDescription)")))
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(timeout, 0.05)))
            await self?.expire(seq, timeout: timeout)
        }
    }

    func close() {
        transport.close()
        markClosed()
    }

    private func complete(_ seq: Int, success: Bool, command: String, message: String?, body: JSONValue?) {
        guard let entry = pending.removeValue(forKey: seq) else { return }
        if success {
            entry.resume(.success(body ?? .object([:])))
        } else {
            entry.resume(.failure(DebugToolsError.adapter(
                command: entry.command,
                message: DAPMessage.errorText(message: message, body: body)
            )))
        }
    }

    private func expire(_ seq: Int, timeout: Double) {
        guard let entry = pending.removeValue(forKey: seq) else { return }
        entry.resume(.failure(DebugToolsError.transport(
            "the adapter did not answer \(entry.command) within \(Int(timeout.rounded(.up))) s."
        )))
    }

    /// `runInTerminal`, `startDebugging`, and any other reverse request are
    /// answered with a well-formed DAP error so the adapter can fall back.
    private func rejectReverseRequest(seq: Int, command: String) {
        rejectedReverseRequests.append(command)
        let responseSeq = nextSeq
        nextSeq += 1
        let response = DAPMessage.errorResponse(
            seq: responseSeq,
            requestSeq: seq,
            command: command,
            message: "The ZenCODE debug client does not support the '\(command)' reverse request."
        )
        if let frame = try? DAPFraming.encode(response) {
            try? transport.send(frame)
        }
    }

    private func markClosed() {
        guard !isClosed else { return }
        isClosed = true
        let entries = pending
        pending.removeAll()
        for entry in entries.values {
            entry.resume(.failure(DebugToolsError.transport(
                "the adapter closed the connection before answering \(entry.command)."
            )))
        }
    }
}
