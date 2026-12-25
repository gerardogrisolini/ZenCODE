//
//  ACPError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

public struct ACPError: LocalizedError {
    public let code: Int
    public let message: String
    /// The JSON-RPC `data` of the error, when it carries one.
    public let data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var errorDescription: String? {
        message
    }

    /// JSON-RPC `invalid_request`: the message is not a valid request, or it
    /// comes when the connection does not admit it.
    static func invalidRequest(_ message: String) -> ACPError {
        ACPError(code: -32600, message: message)
    }

    static func methodNotFound(_ method: String) -> ACPError {
        ACPError(code: -32601, message: "Method not found: \(method)")
    }

    public static func invalidParams(_ message: String) -> ACPError {
        ACPError(code: -32602, message: message)
    }

    public static func internalError(_ message: String) -> ACPError {
        ACPError(code: -32603, message: message)
    }

    /// ACP `auth_required`: the agent cannot serve the request until the user
    /// authenticates (here: until ZenCODE is configured).
    public static func authRequired(_ message: String) -> ACPError {
        ACPError(code: -32000, message: message)
    }

    /// ACP `unsupported_protocol_version` (`-32022`): the bridge speaks no
    /// version at or below `requested`. The error's `data` names the versions
    /// it speaks.
    static func unsupportedProtocolVersion(requested: Int) -> ACPError {
        ACPError(
            code: -32022,
            message: "Unsupported protocol version",
            data: .object([
                "requested": .number(Double(requested)),
                "supported": .array(ACPProtocolVersion.allCases.map { .number(Double($0.rawValue)) })
            ])
        )
    }

    /// ACP `resource_not_found` (`-32002`) for the session `sessionID`, which
    /// the process does not hold and cannot restore: the id is the error's
    /// `data.sessionId`.
    public static func sessionNotFound(_ sessionID: String) -> ACPError {
        ACPError(
            code: -32002,
            message: "Unknown session: \(sessionID)",
            data: .object(["sessionId": .string(sessionID)])
        )
    }
}
