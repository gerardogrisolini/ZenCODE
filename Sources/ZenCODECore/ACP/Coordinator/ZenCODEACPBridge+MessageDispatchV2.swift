//
//  ZenCODEACPBridge+MessageDispatchV2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  JSON-RPC dispatch of a connection that selected ACP v2: the validation of
//  each message and the routing of every v2 method to its handler.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Handles one message of a v2 connection.
    ///
    /// Nothing here suspends before the handler runs: `session/prompt` admits
    /// its message in its first synchronous step, so the prompts are inserted
    /// in the order their lines arrived.
    func handleV2Message(_ message: [String: JSONValue]) async {
        let isJSONRPC = message["jsonrpc"]?.stringValue == "2.0"
        guard let rawMethod = message["method"] else {
            // Without a method it is an answer to one of the agent's requests.
            // Anything else names no request, so its id is not one to answer.
            guard isJSONRPC, message["id"] != nil else {
                await writer.sendError(id: .null, code: -32600, message: "Invalid JSON-RPC request.")
                return
            }
            await writer.handleResponse(.object(message))
            return
        }
        let id = message["id"]
        if let id, !Self.isV2RequestID(id) {
            await writer.sendError(id: .null, code: -32600, message: Self.invalidRequestIDMessage)
            return
        }
        guard isJSONRPC, let method = rawMethod.stringValue else {
            await writer.sendError(id: id ?? .null, code: -32600, message: "Invalid JSON-RPC request.")
            return
        }
        if id != nil, method != "initialize" {
            didReceiveOtherRequest = true
        }

        do {
            try await routeV2(method, id: id, params: Self.v2Params(of: message))
        } catch {
            await answerFailure(error, id: id)
        }
    }

    private func routeV2(_ method: String, id: JSONValue?, params: [String: Any]) async throws {
        try refuseChildSession(in: params, of: method)
        switch method {
        case "initialize":
            try await initialize(id: id, params: params)
        case "auth/login":
            try loginV2(params: params)
        case "auth/logout":
            try await logoutV2(id: id)
        case "session/new":
            try await newSessionV2(id: id, params: params)
        case "session/resume":
            try await resumeSessionV2(id: id, params: params)
        case "session/list":
            try await listSessions(id: id, params: params)
        case "session/options":
            try await sessionOptions(id: id, params: params)
        case "session/set_title":
            try await setSessionTitle(id: id, params: params)
        case "session/close":
            try await closeV2(id: id, params: params)
        case "session/delete":
            try await deleteSessionV2(id: id, params: params)
        case "session/prompt":
            try await promptV2(id: id, params: params)
        case "session/set_config_option":
            try await setConfigOptionV2(id: id, params: params)
        case "session/cancel":
            // A notification: only a client that sends it as a request is
            // answered.
            try await cancelV2(params: params)
            await writer.sendResultIfRequest(id: id, result: .object([:]))
        case "terminal/cancel":
            try await cancelTerminalV2(id: id, params: params)
        case "$/cancel_request":
            if let requestID = params["requestId"].map({ JSONValue(jsonObject: $0) }),
               Self.isV2RequestID(requestID) {
                await cancelRequestV2(requestID: requestID)
            }
            await writer.sendResultIfRequest(id: id, result: .object([:]))
        case "_zencode/model/preload":
            try await preloadModel(id: id, params: params)
        case "_zencode/session/set_model":
            try await setModel(id: id, params: params)
        default:
            throw ACPError.methodNotFound(method)
        }
    }

    static let invalidRequestIDMessage =
        "The request id must be a string or an integer from -9007199254740991 to 9007199254740991."

    /// Whether `id` can identify a request in v2: a string, or an integer every
    /// JSON parser reads exactly.
    static func isV2RequestID(_ id: JSONValue) -> Bool {
        switch id {
        case .string:
            true
        case let .number(value):
            value.rounded(.towardZero) == value && abs(value) <= 9_007_199_254_740_991
        default:
            false
        }
    }

    /// The parameters of a message. Omitted and `null` are none; ACP passes
    /// parameters by name, so any other value but an object is refused.
    private static func v2Params(of message: [String: JSONValue]) throws -> [String: Any] {
        switch message["params"] {
        case nil, .null:
            [:]
        case let .object(params):
            params.mapValues(\.jsonObject)
        default:
            throw ACPError.invalidParams("params must be an object.")
        }
    }
}
