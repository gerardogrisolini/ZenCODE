import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing
@testable import GPTLiveTools

struct ScreenFrameConverterTests {
    /// A JPEG with a red upper half and a blue lower half.
    static func jpeg(width: Int, height: Int) throws -> Data {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))

        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The blue and the red of the pixel in the middle of `row`.
    private func color(of buffer: CVPixelBuffer, row: Int) throws -> (blue: UInt8, red: UInt8) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let pixel = try #require(CVPixelBufferGetBaseAddress(buffer))
            .advanced(by: row * CVPixelBufferGetBytesPerRow(buffer) + CVPixelBufferGetWidth(buffer) / 2 * 4)
            .assumingMemoryBound(to: UInt8.self)
        return (pixel[0], pixel[2])
    }

    @Test
    func everyFrameHasTheEvenSizeOfTheFirst() throws {
        var converter = ScreenFrameConverter()
        for (width, height) in [(641, 481), (300, 801), (640, 480)] {
            let buffer = try converter.pixelBuffer(from: Self.jpeg(width: width, height: height))
            #expect(CVPixelBufferGetWidth(buffer) == 640)
            #expect(CVPixelBufferGetHeight(buffer) == 480)

            let top = try color(of: buffer, row: 20)
            let bottom = try color(of: buffer, row: 460)
            #expect(top.red > 200 && top.blue < 60)
            #expect(bottom.red < 60 && bottom.blue > 200)
        }
        #expect(throws: LiveCallError.invalidFrame) { try converter.pixelBuffer(from: Data("no image".utf8)) }
    }
}
