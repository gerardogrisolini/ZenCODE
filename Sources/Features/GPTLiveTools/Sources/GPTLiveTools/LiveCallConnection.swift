import Foundation
@preconcurrency import WebRTC

/// The WebRTC side of one call: the microphone, the voice of the model, and,
/// when asked for, the shared screen.
///
/// The factory belongs to the call, and with it the audio device module, which
/// opens the default devices when the call connects.
actor LiveCallConnection {
    private static let gatheringLimit: Duration = .seconds(10)
    private static let connectionLimit: Duration = .seconds(15)
    /// How long an interrupted connection may take to recover.
    private static let interruptionLimit: Duration = .seconds(10)
    /// A change of device comes as a burst of changes.
    private static let deviceSettling: Duration = .milliseconds(300)
    private static let pollInterval: Duration = .milliseconds(50)
    private static let watchInterval: Duration = .milliseconds(100)
    /// A still screen has no new images: the last one is sent again at this
    /// pace, so the provider always has a recent one.
    private static let repeatInterval: Duration = .milliseconds(500)

    private static let isSSLReady = RTCInitializeSSL()

    private let factory: RTCPeerConnectionFactory
    private let peer: RTCPeerConnection
    /// The provider needs this channel to be there. Its messages are ignored:
    /// the events of the session reach `zen` on a connection of its own.
    private let events: RTCDataChannel
    private let audio: RTCRtpTransceiver
    private let video: RTCRtpTransceiver?
    private var screen: LiveCallScreen?
    private var repeater: Task<Void, Never>?
    /// The devices WebRTC opened.
    private var devices = DefaultAudioDevices.current

    /// - Parameter microphone: tests pass `false`, so that no audio device is
    ///   opened.
    init(microphone: Bool = true, video: Bool) throws {
        _ = Self.isSSLReady
        factory = RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
        // No ICE server: the provider is reachable from any network.
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        guard let peer = factory.peerConnection(with: configuration, constraints: Self.noConstraints, delegate: nil),
              let events = peer.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration()),
              let audio = Self.addAudio(to: peer, factory: factory, microphone: microphone) else {
            throw LiveCallError.connectionUnavailable
        }
        self.peer = peer
        self.events = events
        self.audio = audio
        guard video else {
            self.video = nil
            return
        }
        let sending = RTCRtpTransceiverInit()
        sending.direction = .sendOnly
        sending.streamIds = ["screen"]
        guard let video = peer.addTransceiver(of: .video, init: sending) else {
            throw LiveCallError.connectionUnavailable
        }
        self.video = video
    }

    /// The SDP offer, with the candidates found within the limit.
    func offer() async throws -> String {
        try await peer.setLocalDescription()
        _ = try await wait(atMost: Self.gatheringLimit) { peer.iceGatheringState == .complete }
        guard let description = peer.localDescription else {
            throw LiveCallError.connectionUnavailable
        }
        return description.sdp
    }

    /// Connects with the SDP answer of the provider, and returns whether it
    /// takes the video.
    func connect(answer sdp: String) async throws -> Bool {
        devices = .current
        try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp))
        let isConnected = try await wait(atMost: Self.connectionLimit) {
            switch peer.connectionState {
            case .failed, .closed:
                throw LiveCallError.connectionFailed
            case .connected:
                return events.readyState == .open
            default:
                return false
            }
        }
        guard isConnected else {
            throw LiveCallError.connectionTimedOut
        }
        guard let video, Self.isSending(video) else {
            return false
        }
        screen = LiveCallScreen(sender: video.sender, factory: factory)
        return true
    }

    /// Shows `jpeg` as the shared screen, or stops sharing when it is `nil`.
    func show(jpeg: Data?) throws {
        guard let jpeg else {
            stopSharing()
            return
        }
        guard let screen else {
            throw LiveCallError.noVideo
        }
        try screen.show(jpeg: jpeg)
        repeater?.cancel()
        repeater = Task(name: "Live call screen") { [weak self] in
            while (try? await Task.sleep(for: Self.repeatInterval)) != nil {
                await self?.repeatImage()
            }
        }
    }

    func setPlayback(enabled: Bool) {
        audio.receiver.track?.isEnabled = enabled
    }

    /// Follows the connected call until it ends on its own, and returns why, or
    /// `nil` when the task is cancelled. `onSpeaking` gets every change of the
    /// voice of the model.
    func watch(onSpeaking: @Sendable (Bool) -> Void) async -> LiveCallEvent.EndReason? {
        var speech = SpeechActivity()
        var interruption = Streak()
        var deviceChange = Streak()
        while (try? await Task.sleep(for: Self.watchInterval)) != nil {
            let level = await receivedLevel()
            guard !Task.isCancelled else {
                return nil
            }
            let now = ContinuousClock.now
            if let isSpeaking = speech.update(level: level, at: now) {
                onSpeaking(isSpeaking)
            }
            let state = peer.connectionState
            let interrupted = interruption.length(while: state == .disconnected, at: now)
            if state == .failed || state == .closed || interrupted >= Self.interruptionLimit {
                return .connectionLost
            }
            let changed = deviceChange.length(while: DefaultAudioDevices.current != devices, at: now)
            if changed >= Self.deviceSettling {
                return .deviceChanged
            }
        }
        return nil
    }

    func close() {
        stopSharing()
        screen = nil
        peer.close()
    }

    // MARK: -

    private func stopSharing() {
        repeater?.cancel()
        repeater = nil
        screen?.stop()
    }

    private func repeatImage() {
        screen?.sendLast()
    }

    private static var noConstraints: RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    }

    private static func addAudio(
        to peer: RTCPeerConnection,
        factory: RTCPeerConnectionFactory,
        microphone: Bool
    ) -> RTCRtpTransceiver? {
        guard microphone else {
            let receiving = RTCRtpTransceiverInit()
            receiving.direction = .recvOnly
            return peer.addTransceiver(of: .audio, init: receiving)
        }
        // Without constraints WebRTC cancels the echo, reduces the noise, and
        // controls the gain.
        let source = factory.audioSource(with: nil)
        return peer.addTransceiver(with: factory.audioTrack(with: source, trackId: "microphone"))
    }

    private static func isSending(_ transceiver: RTCRtpTransceiver) -> Bool {
        var direction = RTCRtpTransceiverDirection.inactive
        return transceiver.currentDirection(&direction) && direction == .sendOnly
    }

    /// Waits for `condition`, and returns `false` when `limit` passed first.
    private func wait(atMost limit: Duration, until condition: () throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while try !condition() {
            guard ContinuousClock.now < deadline else {
                return false
            }
            try await Task.sleep(for: Self.pollInterval)
        }
        return true
    }

    /// The level of the voice being played, from 0 to 1. WebRTC measures it
    /// after the volume, so it is 0 while playback is off.
    private func receivedLevel() async -> Double {
        let report = await peer.statistics(for: audio.receiver)
        return report.statistics.values
            .first { $0.type == "inbound-rtp" }?
            .values["audioLevel"] as? Double ?? 0
    }
}
