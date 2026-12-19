import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import ImageIO
import ScreenCaptureKit

/// Receives the ScreenCaptureKit buffers, encodes each one as a small JPEG, and
/// hands it to the outbox that sends it to `zen`.
///
/// ScreenCaptureKit delivers on `queue`, a serial queue of its own. The pixels are
/// encoded there, inside the callback: no IOSurface or pixel buffer is retained
/// or passed to another executor, only the JPEG bytes leave. ScreenCaptureKit
/// reports `idle` instead of a frame while the display does not change, so a
/// still screen sends nothing; `minimumFrameInterval` caps the rest at one frame
/// per second.
final class ScreenFrames: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    /// The longest side of a frame, in pixels, as configured on the stream.
    static let maximumLongSide = 768
    static let jpegQuality = 0.6

    /// The serial queue ScreenCaptureKit delivers the buffers on.
    let queue = DispatchQueue(label: "macos.screen.frames")

    private let outbox: ScreenFrameOutbox
    private let ended: @Sendable (ScreenEndReason, String?) -> Void
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// `ended` is called, from any queue and possibly more than once, when the
    /// capture cannot continue; the owner decides what to do with it.
    init(captureID: UUID, ended: @escaping @Sendable (ScreenEndReason, String?) -> Void) {
        self.ended = ended
        self.outbox = ScreenFrameOutbox(captureID: captureID, sendFailed: {
            ended(.captureFailed, "ZenCODE stopped reading the shared screen. Start sharing again to resume.")
        })
        super.init()
    }

    /// Stops sending frames and, when `announcingWithoutFrames` or a frame went
    /// out already, sends `screen.ended`. Call `drained()` to wait for it.
    func close(reason: ScreenEndReason, announcingWithoutFrames: Bool) {
        outbox.close(reason: reason, announcingWithoutFrames: announcingWithoutFrames)
    }

    func drained() async {
        await outbox.drained()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, outbox.isOpen,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return }
        switch status {
        case .complete, .started:
            // `started` is the first frame of the stream and carries an image when the
            // display has content already; a status without an image is skipped.
            guard let pixels = sample.imageBuffer else { return }
            autoreleasepool { encode(pixels) }
        case .blank, .suspended:
            // Do not keep the last visible frame as current after the display goes blank.
            ended(.displayUnavailable, ScreenEndReason.displayUnavailable.hint)
        case .idle, .stopped:
            break
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        ended(Self.reason(for: error), error.localizedDescription)
    }

    private func encode(_ pixels: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard width > 0, height > 0,
              let jpeg = context.jpegRepresentation(
                of: CIImage(cvPixelBuffer: pixels),
                colorSpace: colorSpace,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): Self.jpegQuality]
              ) else { return }
        outbox.submit(ScreenFrame(jpeg: jpeg, width: width, height: height, capturedAt: Date()))
    }

    /// A stop the user or the model asked for is `stopped`; a display that went
    /// away is `display_unavailable`; anything else is a capture failure.
    static func reason(for error: any Error) -> ScreenEndReason {
        guard let streamError = error as? SCStreamError else { return .captureFailed }
        switch streamError.code {
        case .userStopped: return .stopped
        case .noDisplayList, .noCaptureSource: return .displayUnavailable
        default: return .captureFailed
        }
    }
}
