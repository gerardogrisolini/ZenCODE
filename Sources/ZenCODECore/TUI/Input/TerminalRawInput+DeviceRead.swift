//
//  TerminalRawInput+DeviceRead.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation

extension TerminalRawInput {
    func readDeviceByte(timeoutMilliseconds: Int32?) -> ByteReadResult {
        guard fileDescriptor >= 0 else {
            return .endOfInput
        }
        var didAttemptForegroundRecovery = false

        if let timeoutMilliseconds {
            while true {
                var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
                let pollResult = poll(&descriptor, 1, timeoutMilliseconds)
                if pollResult == 0 {
                    return .timedOut
                }
                if pollResult < 0 {
                    let pollError = errno
                    if pollError == EINTR {
                        continue
                    }
                    if pollError == EIO,
                       !didAttemptForegroundRecovery {
                        didAttemptForegroundRecovery = true
                        if Self.reclaimStaleForegroundTerminalIfNeeded(
                            fileDescriptor: fileDescriptor
                        ) {
                            continue
                        }
                    }
                    return .endOfInput
                }
                guard (descriptor.revents & Int16(POLLIN)) != 0 else {
                    // POLLHUP/POLLERR/POLLNVAL without readable buffered data is
                    // a real end condition. Do not reinterpret it as job control.
                    return .endOfInput
                }
                break
            }
        }

        while true {
            var byte: UInt8 = 0
            let readCount = read(fileDescriptor, &byte, 1)
            if readCount == 1 {
                return .byte(byte)
            }
            if readCount < 0 {
                let readError = errno
                if readError == EINTR {
                    continue
                }
                if readError == EIO,
                   !didAttemptForegroundRecovery {
                    didAttemptForegroundRecovery = true
                    if Self.reclaimStaleForegroundTerminalIfNeeded(
                        fileDescriptor: fileDescriptor
                    ) {
                        continue
                    }
                }
            }
            return .endOfInput
        }
    }
}
