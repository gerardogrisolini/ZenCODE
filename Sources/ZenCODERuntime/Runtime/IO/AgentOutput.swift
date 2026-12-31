//
//  AgentOutput.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if canImport(Darwin)

import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

public enum AgentOutput {
    private static let nullPath = "/dev/null"

    public static let standardOutput: FileHandle = {
        let fileDescriptor = dup(STDOUT_FILENO)
        guard fileDescriptor >= 0 else {
            return .standardOutput
        }
        return FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
    }()

    public static let standardError: FileHandle = {
        let fileDescriptor = dup(STDERR_FILENO)
        guard fileDescriptor >= 0 else {
            return .standardError
        }
        return FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
    }()

    public static var standardErrorIsTerminal: Bool {
        isatty(standardError.fileDescriptor) == 1
    }

    public static var standardOutputIsTerminal: Bool {
        isatty(standardOutput.fileDescriptor) == 1
    }

    public static func clearTerminalScreenIfNeeded() {
        guard standardErrorIsTerminal else {
            return
        }
        standardError.writeString("\u{1B}[2J\u{1B}[H")
    }

    public static func silenceInheritedProcessOutput() {
        _ = standardOutput
        _ = standardError

        redirectToNull([STDOUT_FILENO, STDERR_FILENO])
    }

    /// Redirects the inherited standard output descriptor to `/dev/null`, after
    /// preserving ``standardOutput``: a program that owns the descriptor for its
    /// own protocol (ACP writes JSON-RPC on stdout) keeps writing through the
    /// preserved handle, while a child process, or other code in this process
    /// that writes to `STDOUT_FILENO`, cannot corrupt the stream.
    public static func silenceInheritedStandardOutput() {
        _ = standardOutput

        redirectToNull([STDOUT_FILENO])
    }

    public static func silenceInheritedProcessError() {
        _ = standardError

        redirectToNull([STDERR_FILENO])
    }

    /// Redirects both the inherited stderr descriptor and the preserved stderr
    /// handle to `/dev/null`. JSONL mode owns stdout as a strict protocol and
    /// must not leak diagnostics to stderr, including diagnostics emitted by
    /// shared subsystems through `AgentOutput.standardError`.
    public static func silenceAllStandardError() {
        _ = standardError
        redirectToNull([STDERR_FILENO, standardError.fileDescriptor])
    }

    private static func redirectToNull(_ fileDescriptors: [Int32]) {
        let nullFileDescriptor = open(nullPath, O_WRONLY)
        guard nullFileDescriptor >= 0 else {
            return
        }
        defer { close(nullFileDescriptor) }

        for fileDescriptor in fileDescriptors {
            _ = dup2(nullFileDescriptor, fileDescriptor)
        }
    }
}
