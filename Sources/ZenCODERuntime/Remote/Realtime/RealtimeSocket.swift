//
//  RealtimeSocket.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

// MARK: - Socket

/// A text WebSocket as the live connection sees it. The production adapter
/// wraps the remote transport; tests inject a fake.
package protocol RealtimeSocket: Sendable {
    /// Sends `text` as one text message.
    func send(_ text: String) async throws
    /// The text of the next complete message, or `nil` when the peer closed
    /// the socket cleanly. Throws a `RealtimeFailure` (or the transport's
    /// error) when the socket failed or the peer closed it abnormally.
    func receive() async throws -> String?
    /// Closes the socket, ignoring errors. Idempotent.
    func close() async
}
