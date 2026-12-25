import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension FeaturePersistentProcess {
    /// With `requestID`, nothing is written once that request is no longer the
    /// pending one, so a frame about it never lands inside the next request. Such
    /// a frame must fit in one pipe write, which is whole or not at all.
    func writePayload(_ payload: Data, generation: UUID, whilePending requestID: UUID? = nil) async throws {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        guard self.generation == generation,
              let inputHandle else {
            throw transportError(kind: .closed, message: "Feature persistent process is not connected.")
        }

        let descriptor = inputHandle.fileDescriptor
        var offset = 0
        while offset < payload.count {
            try Task.checkCancellation()
            guard self.generation == generation else {
                throw transportError(kind: .closed, message: "Feature persistent process was replaced during write.")
            }
            if let requestID, pendingResponse?.id != requestID {
                return
            }

            let bytesWritten = payload.withUnsafeBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return write(descriptor, baseAddress.advanced(by: offset), rawBuffer.count - offset)
            }
            if bytesWritten > 0 {
                offset += bytesWritten
                continue
            }

            let capturedErrno = errno
            if capturedErrno == EINTR {
                continue
            }
            if capturedErrno == EAGAIN || capturedErrno == EWOULDBLOCK {
                try await Task.sleep(for: .milliseconds(5))
                continue
            }
            throw POSIXError(POSIXErrorCode(rawValue: capturedErrno) ?? .EIO)
        }
        #else
        _ = payload
        _ = generation
        _ = requestID
        throw transportError(kind: .unavailable, message: "Persistent feature processes are unavailable on this platform.")
        #endif
    }

    enum OutputStreamKind {
        case stdout
        case stderr
    }

    nonisolated static func readLoop(
        descriptor: Int32,
        stream: OutputStreamKind,
        owner: WeakOwner,
        generation: UUID
    ) async {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        var scratch = [UInt8](repeating: 0, count: 16_384)
        while !Task.isCancelled {
            let bytesRead = scratch.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return 0
                }
                return read(descriptor, baseAddress, rawBuffer.count)
            }
            if bytesRead > 0 {
                await owner.value?.received(Data(scratch[0 ..< bytesRead]), from: stream, generation: generation)
                continue
            }
            if bytesRead == 0 {
                await owner.value?.streamClosed(stream, generation: generation)
                return
            }

            let capturedErrno = errno
            if capturedErrno == EINTR {
                continue
            }
            if capturedErrno == EAGAIN || capturedErrno == EWOULDBLOCK {
                do {
                    // Readers remain alive for the whole agent session; avoid a
                    // high-frequency idle wake-up loop while retaining low
                    // interactive response latency.
                    try await Task.sleep(for: .milliseconds(20))
                } catch {
                    return
                }
                continue
            }

            await owner.value?.streamFailed(
                stream,
                message: POSIXError(POSIXErrorCode(rawValue: capturedErrno) ?? .EIO)
                    .localizedDescription,
                generation: generation
            )
            return
        }
        #else
        _ = descriptor
        _ = stream
        _ = owner
        _ = generation
        #endif
    }

    private func received(_ chunk: Data, from stream: OutputStreamKind, generation: UUID) {
        guard self.generation == generation else {
            return
        }
        if stream == .stderr {
            appendDiagnostic(chunk)
            return
        }

        stdoutBuffer.append(chunk)
        guard stdoutBuffer.count <= Self.maximumResponseFrameBytes else {
            failCurrentRequest(
                transportError(kind: .malformedResponse, message: "Feature persistent response exceeded the frame limit.")
            )
            return
        }

        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let frame = stdoutBuffer.subdata(in: stdoutBuffer.startIndex ..< newline)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex ... newline)
            guard !frame.isEmpty else {
                continue
            }
            guard let decodedFrame = try? JSONDecoder().decode(FeaturePersistentFrame.self, from: frame) else {
                failCurrentRequest(
                    transportError(kind: .malformedResponse, message: "Feature persistent process returned an invalid response frame.")
                )
                return
            }
            let response: FeaturePersistentResponse
            switch decodedFrame {
            case let .event(event):
                // An event belongs to no request: it neither completes nor fails
                // the one in flight. Events after `.processEnded` are dropped.
                if pendingEndNotice == generation {
                    eventHandler?(.event(event))
                }
                continue
            case let .response(decodedResponse):
                response = decodedResponse
            }
            guard response.id == pendingResponse?.id else {
                continue
            }
            let pending = pendingResponse
            pendingResponse = nil
            if pending?.isCancelled == true {
                pending?.continuation.resume(throwing: SettledCancellation())
            } else if let error = response.error, !error.isEmpty {
                pending?.continuation.resume(throwing: transportError(kind: .remote, message: error))
            } else if let responseData = response.responseData {
                pending?.continuation.resume(returning: responseData)
            } else {
                pending?.continuation.resume(throwing: transportError(
                    kind: .malformedResponse,
                    message: "Feature persistent response did not include a payload."
                ))
            }
        }
    }
}
