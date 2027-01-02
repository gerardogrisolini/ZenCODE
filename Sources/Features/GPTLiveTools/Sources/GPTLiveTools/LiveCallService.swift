import AVFoundation
import FeatureKit
import Foundation

/// Answers the `--serve` requests. It holds one call at a time, and only from
/// its offer to its end: whatever ends the call, a failure included, closes the
/// microphone too.
actor LiveCallService {
    static let toolName = "gptlive.call"

    private var connection: LiveCallConnection?
    private var watcher: Task<Void, Never>?
    /// Whether the host that opened the call reads events.
    private var hostAcceptsEvents = false

    func respond(to request: FeaturePersistentRequest) async throws -> Data {
        guard request.operation == .invoke, request.toolName == Self.toolName else {
            throw LiveCallError.unknownTool(request.toolName ?? "")
        }
        guard let input = try? JSONDecoder().decode(LiveCallRequest.self, from: request.inputData ?? Data()) else {
            throw LiveCallError.invalidArguments
        }
        let reply = try await perform(input, hostAcceptsEvents: request.hostAcceptsEvents == true)
        return try FeatureProcessProtocol.renderSuccess(
            outputData: FeatureProcessProtocol.renderJSON(reply),
            attachments: []
        )
    }

    func close() async {
        watcher?.cancel()
        watcher = nil
        let connection = connection
        self.connection = nil
        await connection?.close()
    }

    private func perform(_ request: LiveCallRequest, hostAcceptsEvents: Bool) async throws -> LiveCallReply {
        switch request {
        case .offer(let video):
            await close()
            guard await Self.requestMicrophoneAccess() else {
                throw LiveCallError.microphoneAccessDenied
            }
            try Task.checkCancellation()
            let connection = try LiveCallConnection(video: video)
            self.connection = connection
            self.hostAcceptsEvents = hostAcceptsEvents
            return LiveCallReply(sdp: try await closingOnFailure { try await connection.offer() })
        case .answer(let sdp):
            let connection = try currentConnection()
            let video = try await closingOnFailure { try await connection.connect(answer: sdp) }
            watcher = Task(name: "Live call watch") { await watch(connection) }
            return LiveCallReply(video: video)
        case .frame(let jpeg):
            try await currentConnection().show(jpeg: jpeg)
        case .playback(let enabled):
            try await currentConnection().setPlayback(enabled: enabled)
        case .close:
            await close()
        }
        return LiveCallReply()
    }

    private func currentConnection() throws -> LiveCallConnection {
        guard let connection else {
            throw LiveCallError.noCall
        }
        return connection
    }

    private func closingOnFailure<Value: Sendable>(
        _ operation: @Sendable () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch {
            await close()
            throw error
        }
    }

    private func watch(_ connection: LiveCallConnection) async {
        let hostAcceptsEvents = hostAcceptsEvents
        let emit: @Sendable (LiveCallEvent) -> Void = { event in
            if hostAcceptsEvents {
                FeaturePersistentService.emit(event.persistentEvent)
            }
        }
        guard let reason = await connection.watch(onSpeaking: { emit(.speaking($0)) }),
              self.connection === connection else {
            return
        }
        await close()
        emit(.ended(reason))
    }

    /// macOS asks the user the first time only, in the name of the app that
    /// runs `zen`.
    private static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            true
        case .notDetermined:
            await AVCaptureDevice.requestAccess(for: .audio)
        default:
            false
        }
    }
}
