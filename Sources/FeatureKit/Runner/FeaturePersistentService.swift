import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Server-side implementation of the private JSON-lines protocol used by
/// opt-in session-scoped feature processes.
///
/// This is deliberately separate from `--list-tools` and `--invoke`: those
/// commands remain one-shot and keep their existing wire formats for manual
/// callers and every feature that does not opt in to persistence.
public enum FeaturePersistentService {
    /// The one writer of this process' stdout while serving. Responses, the
    /// shutdown acknowledgement, and events all go through it, one whole line at
    /// a time. It is closed outside `run`, so `emit` fails there.
    private static let standardOutput = FeaturePersistentOutput(
        descriptor: FileHandle.standardOutput.fileDescriptor
    )
    private static let maximumRequestFrameBytes = 16 * 1024 * 1024
    /// How long a request cancelled by EOF may still run before the service ends
    /// without it.
    private static let cancellationGrace: Duration = .seconds(2)

    /// Sends an event to the host over the persistent channel.
    ///
    /// Safe to call from any task or thread while `run` is serving; lines never
    /// interleave with responses or with other events. Returns false, writing
    /// nothing, outside `--serve` (and after `run` returned), when the host
    /// stopped reading, and when the encoded line would exceed the frame limit a
    /// host accepts. A feature should emit only while
    /// `FeatureContext.hostAcceptsEvents` is true: a host that does not handle
    /// events skips the line, so it is wasted work.
    @discardableResult
    public static func emit(_ event: FeaturePersistentEvent) -> Bool {
        emit(event, to: standardOutput)
    }

    package static func emit(_ event: FeaturePersistentEvent, to output: FeaturePersistentOutput) -> Bool {
        guard output.isOpen,
              let json = try? FeatureProcessProtocol.renderJSON(event),
              json.count + 1 <= FeaturePersistentWire.maximumResponseFrameBytes else {
            return false
        }
        return output.writeLine(json)
    }

    /// Serves requests serially from standard input until EOF or a shutdown
    /// frame. Serial execution protects stateful feature integrations (notably
    /// MCP clients) and ensures one response frame corresponds to one request.
    ///
    /// `handler` runs in a task of its own, so that input is read while it works:
    /// a cancel frame for its request, or EOF, cancels that task. The handler
    /// still answers, or throws. At EOF, `shutdown` runs once the handler ended,
    /// or after two seconds if it ignores the cancellation; only then can the two
    /// overlap, just before the process ends.
    public static func run(
        handler: @escaping (FeaturePersistentRequest) async throws -> Data,
        shutdown: @escaping () async -> Void = {}
    ) async {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        // A host that stopped reading must surface as a failed write (so `emit`
        // can say false), not kill the process before it can run `shutdown`.
        FeatureProcessDescriptors.ignoreSIGPIPEOnce()
        standardOutput.open()
        defer { standardOutput.close() }
        await serve(
            input: FileHandle.standardInput.fileDescriptor,
            output: standardOutput,
            handler: handler,
            shutdown: shutdown
        )
        #else
        _ = handler
        await shutdown()
        #endif
    }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    /// `run` on the given descriptors, so tests can serve a pipe.
    package static func serve(
        input inputDescriptor: Int32,
        output: FeaturePersistentOutput,
        handler: @escaping (FeaturePersistentRequest) async throws -> Data,
        shutdown: @escaping () async -> Void
    ) async {
        setNonBlocking(inputDescriptor)
        var queue = FeaturePersistentRequestQueue()
        var shutdownFrame: Data?
        var lineBuffer = Data()
        var scratch = [UInt8](repeating: 0, count: 16_384)

        reading: while !Task.isCancelled {
            if let shutdownFrame, queue.isIdle {
                // A shutdown request is acknowledged by `handle`, then the
                // protocol has no more useful work to do on this connection.
                await handle(frame: shutdownFrame, output: output, handler: handler, shutdown: shutdown)
                return
            }

            let bytesRead = scratch.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return read(inputDescriptor, baseAddress, rawBuffer.count)
            }

            if bytesRead > 0 {
                // After a shutdown frame only EOF still counts.
                guard shutdownFrame == nil else {
                    continue
                }
                lineBuffer.append(contentsOf: scratch[0 ..< bytesRead])
                guard lineBuffer.count <= maximumRequestFrameBytes else {
                    break reading
                }

                while let newline = lineBuffer.firstIndex(of: 0x0A) {
                    let frame = lineBuffer.subdata(in: lineBuffer.startIndex ..< newline)
                    lineBuffer.removeSubrange(lineBuffer.startIndex ... newline)
                    guard let request = try? JSONDecoder().decode(FeaturePersistentRequest.self, from: frame) else {
                        continue
                    }
                    switch request.operation {
                    case .cancel:
                        if queue.cancel(request.id) {
                            respond(
                                FeaturePersistentResponse(
                                    id: request.id,
                                    responseData: nil,
                                    error: "The request was cancelled before it started."
                                ),
                                to: output
                            )
                        }
                    case .shutdown:
                        shutdownFrame = frame
                        continue reading
                    case .listTools, .invoke, .preflight:
                        // Safe although `handler` is not `Sendable`: the queue
                        // never runs two requests at once, and this task does not
                        // call it.
                        nonisolated(unsafe) let handler = handler
                        queue.append(id: request.id) {
                            await answer(request, output: output, handler: handler)
                        }
                    }
                }
                continue
            }

            if bytesRead == 0 {
                break
            }

            let capturedErrno = errno
            if capturedErrno == EINTR {
                continue
            }
            guard capturedErrno == EAGAIN || capturedErrno == EWOULDBLOCK else {
                break
            }
            do {
                // This loop can remain idle for an entire agent session, so
                // keep polling responsive without waking hundreds of times
                // per second when no request is pending.
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                break
            }
        }

        await queue.cancelAll(waitingAtMost: cancellationGrace)
        await shutdown()
    }

    /// Handles one request frame and writes its response (or the shutdown
    /// acknowledgement) through `output`.
    package static func handle(
        frame: Data,
        output: FeaturePersistentOutput,
        handler: @escaping (FeaturePersistentRequest) async throws -> Data,
        shutdown: @escaping () async -> Void
    ) async {
        let decoder = JSONDecoder()
        guard let request = try? decoder.decode(FeaturePersistentRequest.self, from: frame) else {
            return
        }

        switch request.operation {
        case .shutdown:
            // Complete feature-owned cleanup (for example, disconnecting an MCP
            // bridge) before acknowledging shutdown. Once the parent receives
            // the acknowledgement it may terminate this process immediately.
            await shutdown()
            respond(FeaturePersistentResponse(id: request.id, responseData: Data()), to: output)
        case .cancel:
            // Only `serve` knows the request it is about.
            return
        case .listTools, .invoke, .preflight:
            await answer(request, output: output, handler: handler)
        }
    }

    private static func answer(
        _ request: FeaturePersistentRequest,
        output: FeaturePersistentOutput,
        handler: (FeaturePersistentRequest) async throws -> Data
    ) async {
        do {
            let responseData = try await handler(request)
            try writeResponse(FeaturePersistentResponse(id: request.id, responseData: responseData), to: output)
        } catch {
            respond(
                FeaturePersistentResponse(id: request.id, responseData: nil, error: error.localizedDescription),
                to: output
            )
        }
    }

    /// Writes one response line; a host that is gone is not an error the feature
    /// can act on, so a failed write is dropped.
    private static func respond(_ response: FeaturePersistentResponse, to output: FeaturePersistentOutput) {
        try? writeResponse(response, to: output)
    }

    private static func writeResponse(_ response: FeaturePersistentResponse, to output: FeaturePersistentOutput) throws {
        output.writeLine(try FeatureProcessProtocol.renderJSON(response))
    }

    private static func setNonBlocking(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0 else {
            return
        }
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
    }
    #endif
}
