//
//  LiveCallMedia.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  The microphone, the voice, and the screen of a GPT-Live call. They run in
//  the process of the feature that offers the service, never in this one.
//

import FeatureKit
import Foundation
import ToolCore

// MARK: - Contract

/// The media of one call at a time. Tests of its users inject a fake.
package protocol LiveCallMedia: Sendable {
    /// Opens the microphone and returns the SDP offer of a new call. It may wait
    /// for the user to answer the permission request of the system, for as long
    /// as it takes. `onEvent` gets the events of this call, in order, also
    /// before ``answer(_:)`` returns.
    func offer(
        video: Bool,
        onEvent: @escaping @Sendable (LiveCallMediaEvent) -> Void
    ) async throws -> String
    /// Connects the call, and returns whether the provider takes the video.
    func answer(_ sdp: String) async throws -> Bool
    /// Shows `jpeg` as the shared screen, or ends the sharing when it is `nil`.
    func show(_ jpeg: Data?) async throws
    /// Plays the voice of the model, or silences it. A new call plays it.
    func setPlayback(enabled: Bool) async throws
    /// Ends the call, also one that is still being offered. The microphone is
    /// released when it returns. Idempotent.
    func close() async
}

package enum LiveCallMediaEvent: Sendable, Equatable {
    /// The voice of the model, as the user hears it, started or stopped.
    case speaking(Bool)
    /// The connection dropped. The microphone is already released.
    case connectionLost
    /// Another microphone or speaker is in use. The call ended, and the
    /// microphone is already released.
    case deviceChanged
    /// The process of the media is gone, and the call with it.
    case processEnded
}

package enum LiveCallMediaError: Error, LocalizedError, Equatable, Sendable {
    /// The feature refused the request, in its own words.
    case refused(String)
    /// The feature does not run, or does not answer.
    case unavailable

    package var errorDescription: String? {
        switch self {
        case let .refused(message):
            message
        case .unavailable:
            "The audio of the call stopped working."
        }
    }
}

// MARK: - Feature process

/// The media in the process of the feature that offers the
/// ``LiveCallController/serviceKind`` service.
///
/// Every offer starts a process of its own, which ends with the call. This is
/// what releases the microphone for certain: a feature that waits for the user
/// to answer the permission request would otherwise open it later, whatever it
/// was asked meanwhile.
actor LiveCallFeatureMedia: LiveCallMedia {
    private struct Arguments: Encodable {
        let action: String
        var video: Bool?
        var sdp: String?
        var jpeg: Data?
        var enabled: Bool?
    }

    private struct Reply: Decodable {
        struct Output: Decodable {
            let sdp: String?
            let video: Bool?
        }

        let ok: Bool
        let output: Output?
        let error: String?
    }

    /// How long a request may take, in seconds. The feature gives the slowest
    /// one, the connection, 15 seconds.
    private static let requestTimeout: TimeInterval = 20

    private let executableURL: URL
    private let toolName: String
    private var process: FeaturePersistentProcess?

    init(executableURL: URL, toolName: String) {
        self.executableURL = executableURL
        self.toolName = toolName
    }

    func offer(
        video: Bool,
        onEvent: @escaping @Sendable (LiveCallMediaEvent) -> Void
    ) async throws -> String {
        await close()
        // A caller that closes the call cancels its offer first: from here on
        // either this throws, or closing finds the process.
        try Task.checkCancellation()
        process = FeaturePersistentProcess(
            executableURL: executableURL,
            workingDirectory: executableURL.deletingLastPathComponent(),
            environment: DeveloperToolEnvironment.processEnvironment(),
            eventHandler: { event in
                if let event = LiveCallMediaEvent(event) {
                    onEvent(event)
                }
            }
        )
        // No time limit: the user may take any time to answer the permission
        // request, and everything else has a limit in the feature.
        guard let sdp = try await send(Arguments(action: "offer", video: video), timeout: nil)?.sdp else {
            throw LiveCallMediaError.unavailable
        }
        return sdp
    }

    func answer(_ sdp: String) async throws -> Bool {
        try await send(Arguments(action: "answer", sdp: sdp))?.video ?? false
    }

    func show(_ jpeg: Data?) async throws {
        // In base64 twice, such an image takes 7.5 MB of the 16 MB of a request.
        guard (jpeg?.count ?? 0) <= SwiftFeatureScreenShare.maximumFrameBytes else {
            throw LiveCallMediaError.refused("The image of the screen is too large.")
        }
        _ = try await send(Arguments(action: "frame", jpeg: jpeg))
    }

    func setPlayback(enabled: Bool) async throws {
        _ = try await send(Arguments(action: "playback", enabled: enabled))
    }

    func close() async {
        let process = process
        self.process = nil
        // An idle process closes its call before it ends; one that is busy, such
        // as with the permission request, is terminated.
        await process?.shutdown()
    }

    private func send(
        _ arguments: Arguments,
        timeout: TimeInterval? = requestTimeout
    ) async throws -> Reply.Output? {
        guard let process else {
            throw LiveCallMediaError.unavailable
        }
        let request = FeaturePersistentRequest(
            operation: .invoke,
            toolName: toolName,
            inputData: try FeatureProcessProtocol.renderJSON(arguments),
            hostGatedToolName: nil,
            hostAcceptsEvents: true
        )
        let reply: Reply
        do {
            // Only an offer starts the process: another request is about the
            // call that ended with it.
            let data = try await process.response(
                to: request,
                timeout: timeout,
                startingProcess: arguments.action == "offer"
            )
            reply = try JSONDecoder().decode(Reply.self, from: data)
        } catch {
            try Task.checkCancellation()
            // The description of the error also has what the process wrote on its
            // standard error: only the message of the feature is shown.
            if let error = error as? FeaturePersistentProcessError, error.kind == .remote {
                throw LiveCallMediaError.refused(error.message)
            }
            throw LiveCallMediaError.unavailable
        }
        guard reply.ok else {
            throw reply.error?.nilIfBlank.map(LiveCallMediaError.refused) ?? .unavailable
        }
        return reply.output
    }
}

extension LiveCallMediaEvent {
    /// The event of the feature process; `nil` for one that has no use here.
    init?(_ event: FeaturePersistentProcessEvent) {
        switch event {
        case .processEnded:
            self = .processEnded
        case let .event(event):
            switch event.event {
            case "live.speaking":
                self = .speaking(event.attributes["active"] == "true")
            case "live.ended":
                self = event.attributes["reason"] == "device_changed" ? .deviceChanged : .connectionLost
            default:
                return nil
            }
        }
    }
}
