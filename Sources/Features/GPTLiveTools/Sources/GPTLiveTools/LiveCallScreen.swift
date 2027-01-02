import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
@preconcurrency import WebRTC

/// The shared screen as the video track of a call. Owned by the
/// `LiveCallConnection` that made it, and used only there.
final class LiveCallScreen {
    private let sender: RTCRtpSender
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private let track: RTCVideoTrack
    private var converter = ScreenFrameConverter()
    private var last: RTCCVPixelBuffer?

    init(sender: RTCRtpSender, factory: RTCPeerConnectionFactory) {
        self.sender = sender
        source = factory.videoSource(forScreenCast: true)
        capturer = RTCVideoCapturer(delegate: source)
        track = factory.videoTrack(with: source, trackId: "screen")
    }

    /// Sends `jpeg`. The first image of a share puts the track on the call.
    func show(jpeg: Data) throws {
        last = RTCCVPixelBuffer(pixelBuffer: try converter.pixelBuffer(from: jpeg))
        if sender.track == nil {
            sender.track = track
        }
        sendLast()
    }

    /// Sends the last image again, if the screen is shared.
    func sendLast() {
        guard let last else {
            return
        }
        source.capturer(capturer, didCapture: RTCVideoFrame(
            buffer: last,
            rotation: ._0,
            timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds)
        ))
    }

    /// Takes the track off the call, so the provider gets no more images.
    func stop() {
        last = nil
        sender.track = nil
    }
}

/// Turns the JPEG images of the shared screen into video frames. All of them get
/// the size of the first one, with even sides, as H.264 needs: a change of size
/// would restart the encoder. An image with another shape fills the whole frame,
/// so that a point keeps its fraction of the width and of the height.
struct ScreenFrameConverter {
    private var size: (width: Int, height: Int)?

    mutating func pixelBuffer(from jpeg: Data) throws -> CVPixelBuffer {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LiveCallError.invalidFrame
        }
        let size = size ?? (max(2, image.width & ~1), max(2, image.height & ~1))

        var created: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            size.width,
            size.height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &created
        )
        guard let buffer = created, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw LiveCallError.invalidFrame
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: size.width,
            height: size.height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            throw LiveCallError.invalidFrame
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        self.size = size
        return buffer
    }
}
