//
//  ACPWriter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

public actor ACPWriter {
    /// Sink for encoded JSON-RPC messages. Injectable so tests can observe the
    /// exact bytes the bridge puts on the wire; production still writes to the
    /// duplicated stdout handle.
    public typealias Sink = @Sendable (Data) -> Void

    /// A request the client has not answered.
    struct PendingRequest {
        let continuation: CheckedContinuation<JSONValue?, Error>
        /// The session the request is about, if any.
        let sessionID: String?
        /// `false` while the replay of its session holds the request back: the
        /// client does not know it, so it can neither answer it nor be told
        /// that it was cancelled.
        var isWritten: Bool
    }

    /// A message a replay holds back.
    enum HeldMessage {
        /// A `session/update` of the session `sessionID`, already in the shape
        /// of the connection.
        case update(JSONValue, sessionID: String)
        case notification(JSONValue)
        case request(key: String, payload: Data)
        /// Nothing more is told of this child session: what comes before is.
        case removal(childID: String)
    }

    // For a client that reads child sessions, a session and its children are one
    // tree (`ACPChildSessionID`): what follows is kept by the id of the root, the
    // session the client opened, so what is held back, or ended, is so for all
    // of it, and the messages of the tree keep one order.

    private var nextRequestID = 1
    var pendingRequests: [String: PendingRequest] = [:]
    /// The version of the connection. Nothing below changes what a v1
    /// connection writes, but for the child sessions.
    private(set) var version = ACPProtocolVersion.v1
    /// Whether the client reads the child sessions of a root: on ACP v2 always,
    /// on v1 when it declared it. No child is ever named to any other client.
    private(set) var writesChildSessions = false
    /// The messages held back, in arrival order, by root session. A session has
    /// an entry exactly while its history is being replayed on a v2
    /// connection.
    var heldMessages: [String: [HeldMessage]] = [:]
    var replayEndWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// What the client was told of the turn each root session is running: only
    /// on a v2 connection, and only while there is something of it.
    var liveTurns: [String: ACPV2LiveTurn] = [:]
    /// The child sessions the client was told of, by root session.
    var childAnnouncements: [String: ACPChildAnnouncements] = [:]
    /// The root sessions of a v2 connection that ended: nothing of them, or of
    /// their children, is written until ``openSession(_:)``.
    var endedSessionIDs: Set<String> = []
    /// The child sessions that can ask the client nothing more: their agents
    /// are gone.
    var silentSessionIDs: Set<String> = []
    private let sink: Sink
    /// Latches on `close()`. Once set nothing is ever written again: late
    /// prompt results, buffered session updates, tool-call events and error
    /// responses are dropped instead of reaching a transport the host already
    /// considers closed.
    private(set) var isClosed = false

    public init(sink: Sink? = nil) {
        self.sink = sink ?? { data in
            Self.writeToStandardOutput(data)
        }
    }

    /// Writes one encoded message, with its newline, to the preserved standard
    /// output without trapping the process when the client closed the pipe.
    ///
    /// `FileHandle.write(_:)` raises an Objective-C exception on `EPIPE`, which
    /// aborts the process before any shutdown can run. The throwing
    /// `write(contentsOf:)` fails with an error instead: the message is dropped
    /// and the input side reports EOF, which ends the session through the normal
    /// shutdown path. `SIGPIPE` itself is suppressed by ``AgentRuntimeLauncher``
    /// before the bridge is built, so the write cannot kill the process either.
    static func writeToStandardOutput(_ data: Data) {
        var payload = data
        payload.append(0x0a)
        do {
            try AgentOutput.standardOutput.write(contentsOf: payload)
        } catch {
            // The client is gone: nothing can be delivered anymore.
        }
    }

    /// Selects the version the connection speaks, and, on ACP v1, whether its
    /// client reads child sessions; `initialize` does.
    func use(_ version: ACPProtocolVersion, exposesChildSessions: Bool = false) {
        self.version = version
        writesChildSessions = version == .v2 || exposesChildSessions
    }

    /// The version of the connection. A request whose params differ between the
    /// versions reads it when it is made: who makes it can be older than
    /// `initialize`.
    var protocolVersion: ACPProtocolVersion {
        version
    }

    /// Sends a request to the client and waits for its answer.
    ///
    /// On a v2 connection the request of a session whose history is being
    /// replayed is written after the replay, and a request whose task is
    /// cancelled is cancelled in the client too, with `$/cancel_request`.
    public func request(method: String, params: JSONValue) async throws -> JSONValue? {
        try Task.checkCancellation()
        // A request issued after the fence would suspend forever: the host is
        // gone, so no response can ever resolve the continuation.
        guard !isClosed else {
            throw ACPError.internalError("ACP transport closed.")
        }
        let id = nextRequestID
        nextRequestID += 1
        let key = String(id)
        let requestObject: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "method": .string(method),
            "params": params
        ])
        // Encode before registering the continuation so an encoding failure
        // (e.g. NaN/Infinity in a JSON number) throws instead of leaving the
        // continuation suspended in `pendingRequests` with no message ever
        // written to the host.
        let payload = try JSONEncoder().encode(requestObject)
        let sessionID = params.objectValue?["sessionId"]?.acpStringValue
        let rootSessionID = sessionID.map(ACPChildSessionID.rootSessionID(of:))
        if let sessionID, let rootSessionID,
           endedSessionIDs.contains(rootSessionID) || silentSessionIDs.contains(sessionID) {
            throw ACPError.sessionNotFound(sessionID)
        }
        // On ACP v1 the end of a root takes its children away
        // (``endChildSessions(_:of:)``), and nothing else.
        if version == .v1, writesChildSessions, let sessionID, let rootSessionID, sessionID != rootSessionID,
           childAnnouncements[rootSessionID]?.contains(sessionID) != true {
            throw ACPError.sessionNotFound(sessionID)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let rootSessionID, heldMessages[rootSessionID] != nil {
                    pendingRequests[key] = PendingRequest(continuation: continuation, sessionID: sessionID, isWritten: false)
                    heldMessages[rootSessionID]?.append(.request(key: key, payload: payload))
                } else {
                    pendingRequests[key] = PendingRequest(continuation: continuation, sessionID: sessionID, isWritten: true)
                    writeRequest(payload, sessionID: sessionID)
                }
            }
        } onCancel: {
            Task(name: "ACPWriter.cancelRequest") {
                await self.cancelRequest(id)
            }
        }
    }

    public func handleResponse(_ message: JSONValue) {
        guard let object = message.objectValue,
              let rawID = object["id"] else {
            return
        }
        // In v2 the string "1" and the number 1 are different ids, and the
        // ids written here are numbers.
        guard version == .v1 || rawID.numberValue != nil else {
            return
        }
        let key = requestKey(for: rawID)
        guard let request = pendingRequests[key], request.isWritten else {
            return
        }
        pendingRequests.removeValue(forKey: key)
        let continuation = request.continuation

        if let errorObject = object["error"]?.objectValue {
            let message = errorObject["message"]?.acpStringValue ?? "ACP host request failed."
            // The code tells a caller what the host refused: a missing file is
            // not an empty one, and a denied path is not a missing file.
            let code = errorObject["code"]?.numberValue.flatMap { Int(exactly: $0) } ?? -32603
            continuation.resume(throwing: ACPClientError(code: code, message: message))
            return
        }

        continuation.resume(returning: object["result"])
    }

    /// Ends the request `id` for its cancelled task, unless its answer or
    /// `close()` ended it first: removing it from the pending table is what
    /// decides the race, so a v2 client is told once, and only while the
    /// request still waits for it.
    private func cancelRequest(_ id: Int) {
        guard let request = pendingRequests.removeValue(forKey: String(id)) else {
            return
        }
        if version == .v2, request.isWritten {
            send(.object([
                "jsonrpc": .string("2.0"),
                "method": .string("$/cancel_request"),
                "params": .object(["requestId": .number(Double(id))])
            ]))
        }
        request.continuation.resume(throwing: CancellationError())
    }

    /// Cancels every request of `sessionID` the client has not answered, for a
    /// child session whose work ended: `$/cancel_request` is on the wire when
    /// this returns, also for a request whose task is not known to be cancelled
    /// yet. One a replay still holds back never reached the client, so nothing
    /// is written for it, and nothing is on ACP v1: its client answers by itself,
    /// and finds nobody. `forGood` refuses the ones that come later too.
    func cancelRequests(sessionID: String, forGood: Bool = false) {
        guard writesChildSessions else {
            return
        }
        if forGood {
            silentSessionIDs.insert(sessionID)
        }
        cancelRequests { $0 == sessionID }
    }

    /// ``cancelRequests(sessionID:forGood:)`` for `rootSessionID`, which closes,
    /// and all of its child sessions.
    func cancelRequests(tree rootSessionID: String) {
        guard version == .v2 else {
            return
        }
        cancelRequests { ACPChildSessionID.rootSessionID(of: $0) == rootSessionID }
    }

    private func cancelRequests(where isIncluded: (_ sessionID: String) -> Bool) {
        let requests = pendingRequests.filter { $0.value.sessionID.map(isIncluded) ?? false }
        for id in requests.keys.compactMap(Int.init).sorted() {
            cancelRequest(id)
        }
    }

    /// Fails every in-flight `request(...)` continuation and clears the pending
    /// table. Call this when the ACP transport is shutting down so callers do
    /// not remain suspended forever waiting for a host response that will never
    /// arrive (which would also leak the actor and everything the continuation
    /// captured).
    public func failAllPending(_ error: Error = ACPError.internalError("ACP transport closed.")) {
        guard !pendingRequests.isEmpty else {
            return
        }
        let pending = pendingRequests
        pendingRequests.removeAll()
        for request in pending.values {
            request.continuation.resume(throwing: error)
        }
    }

    /// Closes the transport: fences every later write and fails every pending
    /// host request.
    ///
    /// This is the single choke point that makes the shutdown contract
    /// enforceable. A prompt still unwinding reaches the host only through this
    /// actor — its `onEvent` callbacks, its buffered-update flush and its final
    /// `stopReason` result all funnel here — so latching once is what
    /// guarantees no result, update or error is emitted after `shutdown()`,
    /// however far the in-flight work had progressed when the fence landed.
    public func close(_ error: Error = ACPError.internalError("ACP transport closed.")) {
        isClosed = true
        heldMessages.removeAll()
        liveTurns.removeAll()
        childAnnouncements.removeAll()
        failAllPending(error)
        for sessionID in Array(replayEndWaiters.keys) {
            resumeReplayEndWaiters(sessionID: sessionID)
        }
    }

    public func sendResultIfRequest(id: JSONValue?, result: JSONValue) async {
        guard let id else {
            return
        }
        send(.object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ]))
    }

    public func sendErrorIfRequest(id: JSONValue?, code: Int, message: String, data: JSONValue? = nil) async {
        guard let id else {
            return
        }
        sendError(id: id, code: code, message: message, data: data)
    }

    /// Writes a JSON-RPC error response; `data`, when given, is the error's
    /// `data` member.
    public func sendError(id: JSONValue, code: Int, message: String, data: JSONValue? = nil) {
        var error: [String: JSONValue] = [
            "code": .number(Double(code)),
            "message": .string(message)
        ]
        if let data {
            error["data"] = data
        }
        send(.object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object(error)
        ]))
    }

    /// Sends a `session/update`, given in the v1 shape and written in the shape
    /// of the connection's version. While the history of the session, or of the
    /// root of a child session, is being replayed the update waits for the end
    /// of the replay.
    public func sendSessionUpdate(sessionID: String, update: JSONValue) {
        guard !isClosed, let update = encoded(update) else {
            return
        }
        guard version == .v2 else {
            if writesChildSessions {
                writeAnnounced(update, sessionID: sessionID)
            } else {
                sendSessionUpdateNotification(update, sessionID: sessionID)
            }
            return
        }
        let rootSessionID = ACPChildSessionID.rootSessionID(of: sessionID)
        guard !endedSessionIDs.contains(rootSessionID) else {
            return
        }
        if heldMessages[rootSessionID] != nil {
            heldMessages[rootSessionID]?.append(.update(update, sessionID: sessionID))
        } else {
            writeLive(update, sessionID: sessionID)
        }
    }

    /// Writes an update that is not part of a replay, and remembers what it
    /// tells of the turn its session runs.
    func writeLive(_ update: JSONValue, sessionID: String) {
        if let child = ACPChildSessionID.parse(sessionID) {
            childAnnouncements[child.rootSessionID]?.recordTurn(update, of: sessionID)
        } else {
            liveTurns[sessionID, default: ACPV2LiveTurn()].record(update)
            if liveTurns[sessionID]?.isEmpty == true {
                liveTurns[sessionID] = nil
            }
        }
        writeAnnounced(update, sessionID: sessionID)
    }

    /// Writes an update after the announcement of every child session it names
    /// that the client does not know: a first announcement comes from
    /// ``ACPChildSessions``, and is repeated here for a client that resumed the
    /// root since.
    func writeAnnounced(_ update: JSONValue, sessionID: String) {
        let rootSessionID = ACPChildSessionID.rootSessionID(of: sessionID)
        for message in childAnnouncements[rootSessionID, default: ACPChildAnnouncements()].messages(
            for: update, of: sessionID
        ) {
            sendSessionUpdateNotification(message.update, sessionID: message.sessionID)
        }
    }

    /// Writes a request, after the announcement of the child session it is
    /// about.
    func writeRequest(_ payload: Data, sessionID: String?) {
        if writesChildSessions, let sessionID {
            let rootSessionID = ACPChildSessionID.rootSessionID(of: sessionID)
            for message in childAnnouncements[rootSessionID]?.announcement(of: sessionID) ?? [] {
                sendSessionUpdateNotification(message.update, sessionID: message.sessionID)
            }
        }
        write(payload)
    }

    /// Ends `sessionID` and its child sessions on a v2 connection: it closed, or
    /// its resume failed. Their requests are cancelled, and whatever is late, a
    /// write of a task that is still winding down included, is dropped instead
    /// of reaching a client that was told the session ended.
    func endSession(_ sessionID: String) {
        guard version == .v2 else {
            return
        }
        endedSessionIDs.insert(sessionID)
        cancelRequests(tree: sessionID)
        discardReplay(sessionID: sessionID)
        childAnnouncements[sessionID] = nil
        silentSessionIDs = silentSessionIDs.filter { ACPChildSessionID.rootSessionID(of: $0) != sessionID }
    }

    /// Ends `childIDs`, the child sessions of a root that closes on a v1
    /// connection: nobody waits for what they asked, and they ask nothing more.
    /// The root itself ends as it always did, and its id can be in use again.
    func endChildSessions(_ childIDs: Set<String>, of sessionID: String) {
        guard version == .v1, writesChildSessions else {
            return
        }
        cancelRequests { childIDs.contains($0) }
        silentSessionIDs.subtract(childIDs)
        for childID in childIDs {
            childAnnouncements[sessionID]?.remove(childID)
        }
        if childAnnouncements[sessionID]?.isEmpty == true {
            childAnnouncements[sessionID] = nil
        }
    }

    /// Writes for `sessionID` again: a `session/resume` starts to open it.
    func openSession(_ sessionID: String) {
        endedSessionIDs.remove(sessionID)
    }

    /// `update` in the shape of the connection's version; `nil` when that
    /// version does not write it.
    func encoded(_ update: JSONValue) -> JSONValue? {
        version == .v1 ? update : ACPV2SessionUpdateEncoder.encode(update)
    }

    /// Writes the `session/update` that carries `update`, already in the shape of
    /// the connection's version.
    func sendSessionUpdateNotification(_ update: JSONValue, sessionID: String) {
        send(.object([
            "jsonrpc": .string("2.0"),
            "method": .string("session/update"),
            "params": .object([
                "sessionId": .string(sessionID),
                "update": update
            ])
        ]))
    }

    /// Writes a live notification, or holds it back when the history of its
    /// session is being replayed.
    private func sendOrHold(_ notification: JSONValue, sessionID: String?) {
        guard let sessionID else {
            send(notification)
            return
        }
        let rootSessionID = version == .v1 ? sessionID : ACPChildSessionID.rootSessionID(of: sessionID)
        guard !endedSessionIDs.contains(rootSessionID) else {
            return
        }
        if heldMessages[rootSessionID] != nil {
            heldMessages[rootSessionID]?.append(.notification(notification))
        } else {
            send(notification)
        }
    }

    /// Sends a namespaced custom notification (method prefixed with `_`). Per
    /// ACP v1 extensibility, custom methods use an underscore prefix and carry
    /// arbitrary params. Unlike `sendSessionUpdate`, custom notifications bypass
    /// the prompt update buffer and reach the host immediately. One that names a
    /// session whose history is being replayed keeps its place among the
    /// updates held back.
    public func sendCustomNotification(method: String, params: JSONValue) {
        guard !isClosed else {
            return
        }
        sendOrHold(
            .object([
                "jsonrpc": .string("2.0"),
                "method": .string(method),
                "params": params
            ]),
            sessionID: params.objectValue?["sessionId"]?.acpStringValue
        )
    }

    private func requestKey(for rawID: JSONValue) -> String {
        switch rawID {
        case let .number(value):
            guard value.isFinite,
                  let intValue = Int(exactly: value) else {
                return String(value)
            }
            return String(intValue)
        case let .string(value):
            return value
        default:
            return rawID.prettyPrinted()
        }
    }

    func send(_ object: JSONValue) {
        guard !isClosed else {
            return
        }
        guard let data = try? JSONEncoder().encode(object) else {
            AgentOutput.standardError.writeString("ZenCODE: failed to encode ACP message\n")
            return
        }

        write(data)
    }

    private func write(_ data: Data) {
        guard !isClosed else {
            return
        }
        sink(data)
    }
}
