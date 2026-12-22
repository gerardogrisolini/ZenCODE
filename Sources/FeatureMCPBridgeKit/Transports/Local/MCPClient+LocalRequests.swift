import Foundation
import ToolCore

#if os(macOS)
extension MCPClient {
    func request<Params: Encodable>(
        method: String,
        params: Params
    ) async throws -> JSONValue {
        if let terminalBridgeError {
            throw terminalBridgeError
        }

        let requestID = nextRequestID
        nextRequestID += 1

        let request = MCPRequest(jsonrpc: "2.0", id: .int(requestID), method: method, params: params)

        let payload = try JSONEncoder().encode(request)

        let writeHandle = MCPCancellableTaskHandle()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
                pendingResponses[requestID] = continuation
                pendingRequestMethods[requestID] = method

                // Writes are serialized and asynchronous (routed through the
                // writer actor outside this actor), so perform the write off the
                // synchronous continuation body. The response continuation is
                // already registered, so an early response is captured; on write
                // failure or cancellation we claim and resume it exactly once.
                //
                // The write runs in an UNSTRUCTURED task, which does not inherit
                // the caller's cancellation. Publish it to the handle so the
                // onCancel below can cancel it too; otherwise a cancelled request
                // would still be delivered to the bridge, which would execute a
                // tool call whose result nobody awaits.
                writeHandle.adopt(
                    Task(name: "MCP local request write") { [self] in
                        do {
                            try await self.write(payload)
                        } catch {
                            self.claimAndResumeResponse(id: requestID, with: .failure(error))
                        }
                    }
                )
            }
        } onCancel: {
            writeHandle.cancel()
            Task(name: "MCP local request cancellation") {
                await self.cancelPendingResponse(id: requestID)
            }
        }
    }

    func notify<Params: Encodable>(method: String, params: Params) async throws {
        let notification = MCPNotification(jsonrpc: "2.0", method: method, params: params)

        let payload = try JSONEncoder().encode(notification)
        try await write(payload)
    }

    func write(_ payload: Data) async throws {
        if let terminalBridgeError {
            throw terminalBridgeError
        }

        // Do not hand a payload to the writer for a request the caller already
        // abandoned: the bridge would still execute the tool call whose result
        // nobody awaits.
        try Task.checkCancellation()

        guard let writer else {
            throw MCPClientError.connectionClosed
        }

        guard let process else {
            throw MCPClientError.connectionClosed
        }

        guard process.isRunning else {
            throw exitError(for: process)
        }

        do {
            try await writer.enqueue(payload)
        } catch is CancellationError {
            // Don't mask cooperative cancellation as a bridge-exit error.
            throw CancellationError()
        } catch {
            throw exitError(for: process)
        }
    }

    /// Atomically claims a pending response continuation (if still registered)
    /// and resumes it. Idempotent with `cancelPendingResponse(id:)` and
    /// `resumeAllPending(with:)`: whichever removes the entry first wins, so a
    /// continuation is never resumed twice across the write-failure and
    /// cancellation paths.
    func claimAndResumeResponse(id: Int, with result: Result<JSONValue, Error>) {
        guard let continuation = pendingResponses.removeValue(forKey: id) else {
            return
        }
        pendingRequestMethods.removeValue(forKey: id)
        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}
#endif
