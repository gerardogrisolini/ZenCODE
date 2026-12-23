//
//  VoiceAudioPipeReader.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MARK: - Reading

/// What a reader thread works with: the read loop of one pipe.
struct PipeReader {
    let descriptor: Int32
    let bufferSize: Int

    /// Calls `consume` with each piece read until the end of the stream. `read(2)`
    /// returns whatever is available; `FileHandle.read(upToCount:)` would wait
    /// for a full buffer or EOF and hold back live audio.
    func run(_ consume: (UnsafeRawBufferPointer) -> Void) {
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                read(descriptor, raw.baseAddress, raw.count)
            }
            if count < 0, errno == EINTR {
                continue
            }
            guard count > 0 else {
                return
            }
            buffer.withUnsafeBytes { raw in
                consume(UnsafeRawBufferPointer(rebasing: raw[0..<count]))
            }
        }
    }
}

// MARK: - Writing

/// Writes all of `data` to `descriptor`, blocking while the pipe is full.
/// Returns 0, or the `errno` of the failure (`EPIPE` when the reader is gone).
func writeFully(to descriptor: Int32, _ data: Data) -> Int32 {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else {
            return 0
        }
        var offset = 0
        while offset < raw.count {
            let written = write(descriptor, base + offset, raw.count - offset)
            if written < 0 {
                if errno == EINTR {
                    continue
                }
                return errno
            }
            offset += written
        }
        return 0
    }
}
