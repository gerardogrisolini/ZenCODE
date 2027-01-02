import CoreGraphics
import Foundation
import Synchronization
import Testing
@preconcurrency import WebRTC
@testable import GPTLiveTools

/// Calls between two connections of this Mac. Neither has a microphone, and no
/// audio is sent, so no audio device is opened.
struct LiveCallConnectionTests {
    /// The side of the provider.
    private final class Provider: Sendable {
        private let factory = RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )
        private let peer: RTCPeerConnection
        private let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

        init() throws {
            let configuration = RTCConfiguration()
            configuration.sdpSemantics = .unifiedPlan
            peer = try #require(factory.peerConnection(with: configuration, constraints: constraints, delegate: nil))
        }

        func answer(_ offer: String) async throws -> String {
            try await peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer))
            try await peer.setLocalDescription()
            try await eventually { peer.iceGatheringState == .complete }
            return try #require(peer.localDescription).sdp
        }

        /// The track drops `screen` when it is released.
        func render(on screen: Screen) throws -> RTCVideoTrack {
            let receiver = try #require(peer.transceivers.first { $0.mediaType == .video }).receiver
            let track = try #require(receiver.track as? RTCVideoTrack)
            track.add(screen)
            return track
        }

        func close() {
            peer.close()
        }
    }

    /// The sizes of the frames the provider received.
    private final class Screen: NSObject, RTCVideoRenderer, Sendable {
        let sizes = Mutex<[CGSize]>([])

        func setSize(_ size: CGSize) {}

        func renderFrame(_ frame: RTCVideoFrame?) {
            guard let frame else { return }
            sizes.withLock { $0.append(CGSize(width: Int(frame.width), height: Int(frame.height))) }
        }
    }

    private static func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCallWithVideoSharesTheScreen() async throws {
        let call = try LiveCallConnection(microphone: false, video: true)
        let provider = try Provider()
        let offer = try await call.offer()
        #expect(offer.contains("m=application"))
        #expect(offer.contains("a=sendonly"))
        #expect(offer.contains("H264/90000"))
        #expect(offer.contains("a=candidate:"))
        #expect(try await call.connect(answer: provider.answer(offer)))

        let screen = Screen()
        let track = try provider.render(on: screen)
        try await call.show(jpeg: ScreenFrameConverterTests.jpeg(width: 641, height: 481))
        // One image is enough for several frames.
        try await Self.eventually { screen.sizes.withLock { $0.count } >= 3 }

        try await call.show(jpeg: nil)
        try await Task.sleep(for: .milliseconds(300))
        let count = screen.sizes.withLock { $0.count }
        try await Task.sleep(for: .milliseconds(1_200))
        #expect(screen.sizes.withLock { $0.count } == count)

        // A second share keeps the size of the first.
        try await call.show(jpeg: ScreenFrameConverterTests.jpeg(width: 300, height: 800))
        try await Self.eventually { screen.sizes.withLock { $0.count } >= count + 2 }
        #expect(screen.sizes.withLock { $0.allSatisfy { $0 == CGSize(width: 640, height: 480) } })

        track.remove(screen)
        await call.close()
        provider.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCallWithoutVideoTakesNoFrames() async throws {
        let call = try LiveCallConnection(microphone: false, video: false)
        let provider = try Provider()
        let offer = try await call.offer()
        #expect(!offer.contains("m=video"))
        #expect(try await !call.connect(answer: provider.answer(offer)))

        let jpeg = try ScreenFrameConverterTests.jpeg(width: 64, height: 64)
        await #expect(throws: LiveCallError.noVideo) { try await call.show(jpeg: jpeg) }

        await call.close()
        provider.close()
    }
}
