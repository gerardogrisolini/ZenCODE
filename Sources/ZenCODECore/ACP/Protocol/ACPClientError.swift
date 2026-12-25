//
//  ACPClientError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation

/// A JSON-RPC error the ACP client answered one of the agent's requests with.
///
/// It keeps the code the client sent, so a caller can tell a missing file
/// (`-32002`) from a denied one: the message alone cannot.
public struct ACPClientError: LocalizedError, Sendable {
    /// ACP `Resource not found`: the path does not exist for the client.
    public static let resourceNotFoundCode = -32002

    public let code: Int
    public let message: String

    public var errorDescription: String? {
        message
    }

    /// `true` when the client said the path does not exist, which is not an
    /// error of the operation that asked for it.
    public var isResourceNotFound: Bool {
        code == Self.resourceNotFoundCode
    }
}
