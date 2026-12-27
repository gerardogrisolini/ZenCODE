//
//  ZenLiveBridgeClient.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The feature's end of the Live bridge.
//

import Darwin
import Foundation
import ToolCore

enum ZenLiveBridgeClient {
    /// Has the app run a call and returns its text; an error of the call is
    /// thrown. Each call has its own connection, so the feature holds none that
    /// can be lost between two of them, and gives up a call by closing it.
    static func call(
        _ tool: ZenLiveTool,
        arguments: [String: JSONValue],
        socketPath: String
    ) async throws -> String {
        let request = try JSONEncoder().encode(ZenLiveBridgeWire.Request(tool: tool, arguments: arguments))
        let connection = try connect(to: socketPath)
        let answer = try await withThrowingTaskGroup(of: Data.self) { group in
            // Closing ends the exchange, which no cancellation reaches.
            defer {
                group.cancelAll()
                connection.close()
            }
            group.addTask {
                try await connection.send(request)
                return try await connection.receive()
            }
            group.addTask {
                try await Task.sleep(for: ZenLiveBridgeWire.answerTimeout)
                throw ZenLiveBridgeError.noAnswer
            }
            guard let answer = try await group.next() else {
                throw ZenLiveBridgeError.connectionClosed
            }
            return answer
        }
        let result = try JSONDecoder().decode(ZenLiveToolResult.self, from: answer)
        guard !result.isError else {
            throw ZenLiveCallError(errorDescription: result.text)
        }
        return result.text
    }

    private static func connect(to socketPath: String) throws -> ZenLiveBridgeConnection {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw ZenLiveBridgeError.systemCall("socket", errno)
        }
        do {
            let status = try ZenLiveBridgeFolder.withSocketAddress(socketPath) { Darwin.connect(descriptor, $0, $1) }
            guard status == 0 else {
                throw ZenLiveBridgeError.appUnreachable
            }
        } catch {
            close(descriptor)
            throw error
        }
        guard let connection = ZenLiveBridgeConnection(descriptor: descriptor) else {
            throw ZenLiveBridgeError.appUnreachable
        }
        return connection
    }
}

/// An error the app returned as the result of a call.
private struct ZenLiveCallError: LocalizedError {
    let errorDescription: String?
}
