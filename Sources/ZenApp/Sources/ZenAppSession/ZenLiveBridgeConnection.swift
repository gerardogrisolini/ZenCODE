//
//  ZenLiveBridgeConnection.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  What the two ends of the Live bridge share: the messages, their limits, the
//  errors, and a connection that carries whole messages.
//

import Darwin
import Dispatch
import Foundation
import ToolCore

/// The messages of the bridge. A connection carries one call: its request,
/// then its ``ZenLiveToolResult``.
enum ZenLiveBridgeWire {
    /// The limit of a message, in either direction.
    static let maximumMessageBytes = 1024 * 1024
    /// How long the feature waits for the app.
    static let answerTimeout: Duration = .seconds(25)
    /// How long the Core waits for the feature, which must answer first: the
    /// Core stops a feature that does not.
    static let invocationTimeoutSeconds: TimeInterval = 30

    struct Request: Codable, Sendable {
        let tool: ZenLiveTool
        let arguments: [String: JSONValue]
    }
}

/// Why the bridge, or a call through it, failed. The model reads the errors of
/// a call.
enum ZenLiveBridgeError: LocalizedError {
    /// The file of this process is gone or cannot run, as after an update of
    /// the open app.
    case executableReplaced
    case socketPathTooLong(String)
    case systemCall(String, Int32)
    case messageTooLong(Int)
    case appUnreachable
    case connectionClosed
    case noAnswer

    var errorDescription: String? {
        switch self {
        case .executableReplaced:
            "ZenCODE was updated or removed while it was open: quit it and open it again to use Live."
        case let .socketPathTooLong(path):
            "The path of the Live socket is too long for macOS: \(path)"
        case let .systemCall(name, code):
            "The Live bridge failed (\(name)): \(String(cString: strerror(code)))"
        case let .messageTooLong(bytes):
            "The text is too long: \(bytes) bytes, and the limit is \(ZenLiveBridgeWire.maximumMessageBytes)."
        case .appUnreachable:
            "The ZenCODE app cannot be reached: the Live session may have ended."
        case .connectionClosed:
            "The ZenCODE app closed the connection before it answered. The action may have been done: "
                + "check before you try again."
        case .noAnswer:
            "The ZenCODE app did not answer in time. The action may have been done: check before you try again."
        }
    }
}

/// One end of a connected socket, which carries messages: their length in four
/// bytes, big-endian, then their JSON. No thread waits for the peer.
final class ZenLiveBridgeConnection: Sendable {
    private static let queue = DispatchQueue(label: "ZenCODE.live-bridge-connection")

    private let channel: DispatchIO

    /// Takes `descriptor`, and closes it with the connection. `nil`, with the
    /// descriptor closed, when the peer is already gone: macOS then refuses
    /// the option without which a write would end the process.
    init?(descriptor: Int32) {
        var enabled: Int32 = 1
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &enabled,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0, fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: Self.queue) { _ in
            Darwin.close(descriptor)
        }
        // Each operation then reports once, when it ends.
        channel.setLimit(lowWater: .max)
    }

    /// Ends what is in progress. Idempotent.
    func close() {
        channel.close(flags: .stop)
    }

    func send(_ message: Data) async throws {
        guard message.count <= ZenLiveBridgeWire.maximumMessageBytes else {
            throw ZenLiveBridgeError.messageTooLong(message.count)
        }
        let length = withUnsafeBytes(of: UInt32(message.count).bigEndian) { Data($0) }
        let frame = (length + message).withUnsafeBytes { DispatchData(bytes: $0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            channel.write(offset: 0, data: frame, queue: Self.queue) { isDone, _, error in
                guard isDone else {
                    return
                }
                if error == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: ZenLiveBridgeError.connectionClosed)
                }
            }
        }
    }

    /// The next message. It throws when the peer closes the connection before
    /// the end of one.
    func receive() async throws -> Data {
        let length = try await read(MemoryLayout<UInt32>.size).reduce(0) { $0 << 8 | Int($1) }
        guard length <= ZenLiveBridgeWire.maximumMessageBytes else {
            throw ZenLiveBridgeError.messageTooLong(length)
        }
        return try await read(length)
    }

    private func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            channel.read(offset: 0, length: count, queue: Self.queue) { isDone, data, error in
                guard isDone else {
                    return
                }
                if error == 0, let data, data.count == count {
                    continuation.resume(returning: Data(data))
                } else {
                    continuation.resume(throwing: ZenLiveBridgeError.connectionClosed)
                }
            }
        }
    }
}
