import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import ScreenCaptureKit

/// ScreenCaptureKit delivers buffers on the server's serial queue. Encode there,
/// without retaining an IOSurface or passing pixel buffers between executors.
final class ScreenFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    private let server: MJPEGServer
    private let stopped: @Sendable (String) -> Void
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(server: MJPEGServer, stopped: @escaping @Sendable (String) -> Void) {
        self.server = server
        self.stopped = stopped
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int else { return }
        if raw == SCFrameStatus.blank.rawValue || raw == SCFrameStatus.suspended.rawValue {
            // Do not keep serving the last visible frame after the display goes blank.
            stopped("The display is blank or capture was suspended. Start a new stream to resume.")
            return
        }
        guard raw == SCFrameStatus.complete.rawValue, let pixels = sample.imageBuffer else { return }
        autoreleasepool {
            if let jpeg = context.jpegRepresentation(of: CIImage(cvPixelBuffer: pixels), colorSpace: colorSpace,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.7]) {
                server.publish(jpeg)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        stopped(error.localizedDescription)
    }
}
