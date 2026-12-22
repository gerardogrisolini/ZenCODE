//
//  ZenCronFeatureMailSender.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

// MARK: - Fallback streams

/// Private duplicates of the process's real standard output and standard
/// error, taken before `AgentOutput.silenceAllStandardError()` points the
/// shared error handle at `/dev/null`. Only the Mail.app fallback writes to
/// them, so stray diagnostics during the run cannot become cron output.
package struct ZenCronFallbackOutput {
    package let standardOutput: FileHandle
    package let standardError: FileHandle

    /// Duplicates the handles `AgentOutput` keeps for the original streams.
    /// If a descriptor cannot be duplicated, the shared handle is used: it
    /// still works for standard output, while standard error then ends up
    /// silenced together with it.
    package static func duplicatingAgentOutput() -> ZenCronFallbackOutput {
        ZenCronFallbackOutput(
            standardOutput: duplicate(AgentOutput.standardOutput),
            standardError: duplicate(AgentOutput.standardError)
        )
    }

    private static func duplicate(_ handle: FileHandle) -> FileHandle {
        let fileDescriptor = dup(handle.fileDescriptor)
        guard fileDescriptor >= 0 else {
            return handle
        }
        return FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
    }
}

// MARK: - Sending

/// Sends through the `macos.mail` tool of the macOS feature, invoked directly
/// rather than through a model turn: the content is fixed and no agent is
/// involved.
package struct ZenCronFeatureMailSender {
    let workingDirectory: URL
    package init(workingDirectory: URL) {
        self.workingDirectory = workingDirectory
    }

    /// Throws when the message was not sent, for whatever reason, an
    /// attachment Mail cannot read included.
    package func send(to recipient: String, subject: String, body: String, attachments: [URL]) async throws {
        // Only enabled features are loaded, so a disabled macOS feature is
        // reported as unavailable instead of being run.
        let runtime = SwiftFeatureRuntime()
        let result: SwiftFeatureInvocationResult?
        do {
            // Every feature-side failure (`ok: false`, a failing exit status, a
            // timeout) is thrown by the runtime.
            result = try await runtime.executeResultIfAvailable(
                toolCall: ZenCronMailDelivery.sendToolCall(
                    recipient: recipient,
                    subject: subject,
                    body: body,
                    attachments: attachments
                ),
                workingDirectory: workingDirectory
            )
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
        guard result != nil else {
            throw ZenCronMailDeliveryError.mailToolUnavailable
        }
    }
}

enum ZenCronMailDeliveryError: LocalizedError, Equatable {
    /// No enabled feature provides `macos.mail`.
    case mailToolUnavailable

    var errorDescription: String? {
        switch self {
        case .mailToolUnavailable:
            return "the \(ZenCronMailDelivery.mailToolName) tool is unavailable "
                + "(the macOS feature is not installed or not enabled)"
        }
    }
}
