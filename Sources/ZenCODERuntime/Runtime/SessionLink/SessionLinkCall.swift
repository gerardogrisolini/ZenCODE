//
//  SessionLinkCall.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  A `sessions.*` call that a controller asks of another `zen`, and why the
//  link that carries it failed.
//

import Foundation
import ToolCore

/// One call of a ``SessionTool`` on a session of the peer.
package struct SessionLinkCall: Sendable, Equatable {
    package let tool: SessionTool
    /// The short id of the session as the controller knows it, such as `s1`.
    package let session: String
    package let arguments: JSONValue

    package init(tool: SessionTool, session: String, arguments: JSONValue = .object([:])) {
        self.tool = tool
        self.session = session
        self.arguments = arguments
    }
}

/// Why the link failed. A call that the peer ran and failed throws
/// ``SessionToolError`` instead.
package enum SessionLinkError: LocalizedError, Equatable {
    case socketPathTooLong(String)
    case systemCall(String, Int32)
    case unsafeFolder(String)
    case unreachable(String)
    case invitationClosed
    case noPeer
    case versionMismatch(Int)
    case messageTooLong(Int)
    /// The call was not sent.
    case notConnected
    /// The call was sent: the peer may have run it.
    case connectionLost
    /// The call was sent: the peer may have run it.
    case noAnswer

    package var errorDescription: String? {
        switch self {
        case let .socketPathTooLong(path):
            "The path of the session socket is too long (\(path.utf8.count) bytes, at most 103): \(path). "
                + "Set a shorter TMPDIR."
        case let .systemCall(name, code):
            "\(name) failed: \(String(cString: strerror(code)))."
        case let .unsafeFolder(path):
            "Refusing to connect: “\(path)” is not a folder of the current user that only they can open."
        case let .unreachable(path):
            "The session invitation at “\(path)” cannot be reached: it was already used or cancelled, or its "
                + "process ended."
        case .invitationClosed:
            "The session invitation is no longer open."
        case .noPeer:
            "No session connected to the invitation in time."
        case let .versionMismatch(version):
            "The session that connected speaks version \(version) of the link protocol, and this one speaks "
                + "version \(SessionLinkMessage.version). Run the same ZenCODE version in both."
        case let .messageTooLong(bytes):
            "The message is too long: \(bytes) bytes, and the limit is \(SessionLinkMessage.maximumBytes)."
        case .notConnected:
            "The session is no longer connected."
        case .connectionLost:
            "The connection with the session closed before it answered. The action may have been performed: "
                + "check before you try again."
        case .noAnswer:
            "The session did not answer in time. The action may have been performed: check before you try again."
        }
    }
}
