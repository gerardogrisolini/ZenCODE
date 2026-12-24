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
/// shared error handle at `/dev/null`. Only the fallback of a mail delivery
/// writes to them, so stray diagnostics during the run cannot become cron
/// output.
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

/// Sends through the ``ZenCronMailDelivery/mailServiceKind`` service of an
/// installed feature, invoked directly rather than through a model turn: the
/// content is fixed and no agent is involved. Scheduling the job with a
/// `MAILTO` is the user's approval of the message.
package struct ZenCronFeatureMailSender {
    let workingDirectory: URL
    /// The features that may offer the service; `nil` reads the installed and
    /// enabled ones at every send.
    private let bundles: [SwiftFeatureBundle]?
    /// What each feature declares.
    private let declaration: @Sendable (SwiftFeatureBundle) -> SwiftFeatureHostDeclaration?

    package init(workingDirectory: URL) {
        self.init(workingDirectory: workingDirectory, bundles: nil)
    }

    init(
        workingDirectory: URL,
        bundles: [SwiftFeatureBundle]?,
        declaration: @escaping @Sendable (SwiftFeatureBundle) -> SwiftFeatureHostDeclaration? = { $0.host }
    ) {
        self.workingDirectory = workingDirectory
        self.bundles = bundles
        self.declaration = declaration
    }

    /// Throws when the message was not sent, for whatever reason, an
    /// attachment the service cannot read included.
    package func send(to recipient: String, subject: String, body: String, attachments: [URL]) async throws {
        // `defaultFeatureBundles()` holds only installed and enabled features.
        // Of the features offering the service, the first by ID sends.
        let bundles = bundles ?? SwiftFeatureRuntime.defaultFeatureBundles()
        guard let provider = SwiftBundledFeatureCatalog
            .serviceProviders(
                ofKind: ZenCronMailDelivery.mailServiceKind,
                in: bundles,
                declaredBy: declaration
            )
            .min(by: { $0.featureID < $1.featureID }) else {
            throw ZenCronMailDeliveryError.mailServiceUnavailable
        }
        // A runtime of the provider alone: no other feature is started or
        // asked for its tools.
        let runtime = SwiftFeatureRuntime(features: bundles.filter { $0.id == provider.featureID })
        let result: SwiftFeatureInvocationResult?
        do {
            // Every feature-side failure (`ok: false`, a failing exit status, a
            // timeout) is thrown by the runtime.
            result = try await runtime.executeResultIfAvailable(
                toolCall: ZenCronMailDelivery.sendToolCall(
                    service: provider.service,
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
            throw ZenCronMailDeliveryError.mailServiceUnavailable
        }
    }
}

enum ZenCronMailDeliveryError: LocalizedError, Equatable {
    /// No installed and enabled feature offers the mail service.
    case mailServiceUnavailable

    var errorDescription: String? {
        switch self {
        case .mailServiceUnavailable:
            // The features of the catalog that could, to say what to install.
            let names = SwiftBundledFeatureCatalog
                .catalogServiceProviders(ofKind: ZenCronMailDelivery.mailServiceKind)
                .map { SwiftFeatureRuntime.adoptedDisplayName(for: $0.featureID) }
            let suggestion = names.isEmpty
                ? "one that can"
                : "the \(names.joined(separator: " or ")) feature"
            return "no installed and enabled feature can send mail "
                + "(install or enable \(suggestion) with `zen --setup`)"
        }
    }
}
