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
    public static func run(
        handler: @escaping (FeaturePersistentRequest) async throws -> Data,
        shutdown: @escaping () async -> Void = {}
    ) async {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        // A host that stopped reading must surface as a failed write (so `emit`
        // can say false), not kill the process before it can run `shutdown`.
        FeatureProcessDescriptors.ignoreSIGPIPEOnce()
        setNonBlocking(FileHandle.standardInput.fileDescriptor)
        standardOutput.open()
        defer { standardOutput.close() }

        var lineBuffer = Data()
        var scratch = [UInt8](repeating: 0, count: 16_384)
        let inputDescriptor = FileHandle.standardInput.fileDescriptor

        while !Task.isCancelled {
            let bytesRead = scratch.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return read(inputDescriptor, baseAddress, rawBuffer.count)
            }

            if bytesRead > 0 {
                lineBuffer.append(contentsOf: scratch[0 ..< bytesRead])
                guard lineBuffer.count <= maximumRequestFrameBytes else {
                    await shutdown()
                    return
                }

                while let newline = lineBuffer.firstIndex(of: 0x0A) {
                    let frame = lineBuffer.subdata(in: lineBuffer.startIndex ..< newline)
                    lineBuffer.removeSubrange(lineBuffer.startIndex ... newline)
                    guard !frame.isEmpty else {
                        continue
                    }
                    await handle(frame: frame, output: standardOutput, handler: handler, shutdown: shutdown)
                    // A shutdown request is acknowledged by `handle`, then the
                    // protocol has no more useful work to do on this connection.
                    if let request = try? JSONDecoder().decode(
                        FeaturePersistentRequest.self,
                        from: frame
                    ), request.operation == .shutdown {
                        return
                    }
                }
                continue
            }

            if bytesRead == 0 {
                await shutdown()
                return
            }

            let capturedErrno = errno
            if capturedErrno == EINTR {
                continue
            }
            if capturedErrno == EAGAIN || capturedErrno == EWOULDBLOCK {
                do {
                    // This loop can remain idle for an entire agent session, so
                    // keep polling responsive without waking hundreds of times
                    // per second when no request is pending.
                    try await Task.sleep(for: .milliseconds(20))
                } catch {
                    await shutdown()
                    return
                }
                continue
            }

            await shutdown()
            return
        }

        await shutdown()
        #else
        _ = handler
        await shutdown()
        #endif
    }

    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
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

        if request.operation == .shutdown {
            // Complete feature-owned cleanup (for example, disconnecting an MCP
            // bridge) before acknowledging shutdown. Once the parent receives
            // the acknowledgement it may terminate this process immediately.
            await shutdown()
            respond(FeaturePersistentResponse(id: request.id, responseData: Data()), to: output)
            return
        }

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
