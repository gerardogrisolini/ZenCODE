//
//  ZenCODEACPBridge+MessageDispatch.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  JSON-RPC dispatch of the ACP bridge: the decoding of each input line and
//  the routing of every ACP v1 method to its handler. A connection that
//  selected ACP v2 is routed by `ZenCODEACPBridge+MessageDispatchV2.swift`.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Handles the lines of the client until they end, then shuts down.
    ///
    /// The requests run side by side, but each one runs on the bridge up to its
    /// first suspension before the next line is read: they enter the bridge in
    /// the order they arrived.
    func serve(_ lines: AsyncStream<String>) async {
        // A discarding group releases each handler as soon as it finishes, so a
        // long connection does not retain one result per line.
        await withDiscardingTaskGroup { group in
            for await line in lines {
                let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedLine.isEmpty else {
                    continue
                }
                group.addImmediateTask(name: "ZenCODE.ACP.handle-line") {
                    await self.handleLine(trimmedLine)
                }
            }
            // Shut down while still inside the group: the handlers that wait for
            // an answer of the client (e.g. session/request_permission) fail, and
            // the group, which waits for all of them, can end.
            await shutdown()
        }
    }

    public func handleLine(_ line: String) async {
        do {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
            guard let object = value.objectValue else {
                await writer.sendError(id: .null, code: -32600, message: "JSON-RPC message must be an object.")
                return
            }
            await handleJSONMessage(object)
        } catch {
            await writer.sendError(id: .null, code: -32700, message: "Invalid JSON.")
        }
    }

    private func handleJSONMessage(_ message: [String: JSONValue]) async {
        guard protocolVersion == .v1 else {
            await handleV2Message(message)
            return
        }
        let id = message["id"]
        let isJSONRPC = message["jsonrpc"]?.stringValue == "2.0"
        if isJSONRPC, message["method"] == nil, id != nil {
            await writer.handleResponse(.object(message))
            return
        }
        guard isJSONRPC, let method = message["method"]?.stringValue else {
            // Without a method the id is the one of a request of the agent, not
            // one the client waits an answer for.
            await writer.sendErrorIfRequest(
                id: message["method"] == nil ? id.map { _ in .null } : id,
                code: -32600,
                message: "Invalid JSON-RPC request."
            )
            return
        }
        if id != nil, method != "initialize" {
            didReceiveOtherRequest = true
        }

        do {
            let params = jsonObjectParams(from: message).mapValues(\.jsonObject)
            if exposesChildSessions {
                try refuseChildSession(in: params, of: method)
            }
            switch method {
            case "initialize":
                try await initialize(id: id, params: params)
            case "authenticate":
                try await authenticate(id: id, params: params)
            case "_zencode/model/preload":
                try await preloadModel(id: id, params: params)
            case "session/new":
                try await newSession(id: id, params: params)
            case "session/set_mode":
                try await setMode(id: id, params: params)
            case "_zencode/session/set_model":
                try await setModel(id: id, params: params)
            case "session/set_config_option":
                try await setConfigOption(id: id, params: params)
            case "session/prompt":
                try await prompt(id: id, params: params)
            case "session/cancel":
                try await cancel(id: id, params: params)
            case "session/close":
                try await close(id: id, params: params)
            case "session/delete":
                try await deleteSession(id: id, params: params)
            case "session/list":
                try await listSessions(id: id, params: params)
            case "session/options":
                try await sessionOptions(id: id, params: params)
            case "session/set_title":
                try await setSessionTitle(id: id, params: params)
            case "session/load":
                try await loadSession(id: id, params: params)
            case "session/resume":
                try await resumeSession(id: id, params: params)
            default:
                await writer.sendErrorIfRequest(
                    id: id,
                    code: -32601,
                    message: "Method not found: \(method)"
                )
            }
        } catch {
            await answerFailure(error, id: id)
        }
    }

    /// Answers the request `id` whose handler threw `error`.
    func answerFailure(_ error: Error, id: JSONValue?) async {
        guard let failure = Self.failureAnswer(to: error) else {
            return
        }
        await writer.sendErrorIfRequest(id: id, code: failure.code, message: failure.message, data: failure.data)
    }

    /// The error a request whose handler threw `error` is answered with; `nil`
    /// when it gets no answer.
    static func failureAnswer(to error: Error) -> ACPError? {
        switch error {
        case let error as ACPError:
            return error
        case is ACPShutdownFenceError:
            // Only a `shutdown()` ends here: the transport is closing, so
            // deliberately send nothing. `shutdown()` already failed every
            // pending host request, and writing a late response here is
            // exactly the leak this fence prevents. A lifecycle operation
            // whose incarnation a `session/close` (or a replacement of the
            // same id) ended is an `ACPError` instead
            // (`lifecycleOperationFenceError()`), answered above: the
            // transport is open and JSON-RPC requires a response.
            return nil
        case is CancellationError:
            // A prompt answers cancellation inside its own drain token.
            // Cancellation of any other request is a JSON-RPC error.
            return ACPError(code: -32800, message: "Request cancelled.")
        default:
            return .internalError(error.localizedDescription)
        }
    }

    private func jsonObjectParams(from message: [String: JSONValue]) -> [String: JSONValue] {
        message["params"]?.objectValue ?? [:]
    }
}
