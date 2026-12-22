//
//  FigmaScreenshotFitting.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Keeps a rendered Figma image within the per-image limits model providers
//  enforce. OpenAI rejects an image over 30,000 patches of 32 px instead of
//  resizing it, and Anthropic rejects a side over 8,000 px or an image over
//  5 MB as base64; a rejected image fails every later request of the
//  conversation. The feature cannot re-encode images on every platform, so an
//  oversized render is requested again from Figma at a lower scale.
//

import Foundation

struct FigmaImageLimits: Equatable, Sendable {
    let maximumLongEdge: Int
    let maximumPixels: Int
    let maximumBytes: Int

    /// Accepted by every provider and beyond the resolution models read:
    /// 2048 x 2048 px is about 4,100 OpenAI patches, a 4,096 px side is half
    /// of Anthropic's limit, and 3.5 MB is about 4.7 MB as base64.
    static let modelContext = FigmaImageLimits(
        maximumLongEdge: 4096,
        maximumPixels: 2048 * 2048,
        maximumBytes: 3_500_000
    )

    /// Uniform factor in (0, 1] that brings an image of `width` x `height`
    /// px and `bytes` within the limits; 1 when it already fits. Unknown
    /// dimensions are checked by size only. The encoded size is taken to
    /// shrink with the scale raised to `byteExponent` (2 when it follows the
    /// pixel count, 1 when it shrinks more slowly).
    func fittingFactor(width: Int?, height: Int?, bytes: Int, byteExponent: Double = 1.5) -> Double {
        var factor = 1.0
        if let width, let height, width > 0, height > 0 {
            let longEdge = max(width, height)
            if longEdge > maximumLongEdge {
                factor = min(factor, Double(maximumLongEdge) / Double(longEdge))
            }
            let pixels = Double(width) * Double(height)
            if pixels > Double(maximumPixels) {
                factor = min(factor, (Double(maximumPixels) / pixels).squareRoot())
            }
        }
        if bytes > maximumBytes {
            let exponent = min(2, max(1, byteExponent))
            factor = min(factor, pow(Double(maximumBytes) / Double(bytes), 1 / exponent) * 0.95)
        }
        return factor
    }
}

struct FigmaFittedRender: Sendable {
    let data: Data
    let width: Int?
    let height: Int?
    let scale: Double
    let requestedScale: Double

    var isDownscaled: Bool { scale < requestedScale }
}

enum FigmaScreenshotFitting {
    /// Renders requested from Figma per call, the first included.
    static let maximumRenderAttempts = 3
    static let minimumScale = 0.01

    /// Renders at `requestedScale` and, while the image exceeds `limits`,
    /// renders again at a scale lowered in proportion to the overage.
    static func render(
        nodeID: String,
        requestedScale: Double,
        format: String,
        render: (Double) async throws -> Data
    ) async throws -> FigmaFittedRender {
        let limits: FigmaImageLimits = .modelContext
        var scale = requestedScale
        var attempt = 1
        var previous: (scale: Double, bytes: Int)?
        while true {
            let data = try await render(scale)
            let dimensions = try FigmaImageHeader.validate(data, format: format)
            let factor = limits.fittingFactor(
                width: dimensions?.width,
                height: dimensions?.height,
                bytes: data.count,
                byteExponent: previous.flatMap { byteExponent(from: $0, to: (scale, data.count)) } ?? 1.5
            )
            if factor >= 1 {
                return FigmaFittedRender(
                    data: data,
                    width: dimensions?.width,
                    height: dimensions?.height,
                    scale: scale,
                    requestedScale: requestedScale
                )
            }
            guard attempt < maximumRenderAttempts, let lower = reducedScale(scale, factor: factor) else {
                let size = dimensions.map { "\($0.width)x\($0.height) px, " } ?? ""
                let jpegHint = format == "png" && data.count > limits.maximumBytes ? ", or use format jpg" : ""
                throw FigmaToolsError.renderFailed(
                    "node \(nodeID) is too large to attach to the model even at scale \(FigmaFormat.number(scale)) "
                        + "(\(size)\(data.count) bytes). Render a smaller child node (figma.get_metadata lists them)"
                        + "\(jpegHint)."
                )
            }
            previous = (scale, data.count)
            scale = lower
            attempt += 1
        }
    }

    /// How the encoded size changed between two renders, as the exponent of
    /// the scale ratio; nil when the two renders do not allow a measure.
    static func byteExponent(from earlier: (scale: Double, bytes: Int), to later: (scale: Double, bytes: Int)) -> Double? {
        guard earlier.scale > later.scale, earlier.bytes > later.bytes, later.bytes > 0 else { return nil }
        let exponent = log(Double(earlier.bytes) / Double(later.bytes)) / log(earlier.scale / later.scale)
        return exponent.isFinite ? exponent : nil
    }

    /// `scale` reduced by `factor` with a small margin for rounding, floored
    /// to the hundredth sent to Figma; nil below the minimum Figma accepts.
    static func reducedScale(_ scale: Double, factor: Double) -> Double? {
        let floored = (scale * factor * 0.98 * 100).rounded(.down) / 100
        guard floored >= minimumScale, floored < scale else { return nil }
        return floored
    }
}

enum FigmaImageHeader {
    /// Confirms the payload is the requested image type and returns its
    /// dimensions when the header carries them.
    static func validate(_ data: Data, format: String) throws -> (width: Int, height: Int)? {
        let bytes = [UInt8](data.prefix(24))
        if format == "png" {
            let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            guard bytes.count == 24, bytes.starts(with: signature) else {
                throw FigmaToolsError.renderFailed("the downloaded file is not a PNG image.")
            }
            func bigEndian(_ offset: Int) -> Int {
                bytes[offset ..< offset + 4].reduce(0) { ($0 << 8) | Int($1) }
            }
            return (bigEndian(16), bigEndian(20))
        }
        guard bytes.starts(with: [0xFF, 0xD8, 0xFF]) else {
            throw FigmaToolsError.renderFailed("the downloaded file is not a JPEG image.")
        }
        return jpegDimensions(data)
    }

    /// Width and height from the first start-of-frame segment of a JPEG.
    static func jpegDimensions(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        var index = 2
        while index < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            while index < bytes.count, bytes[index] == 0xFF {
                index += 1
            }
            guard index < bytes.count else { return nil }
            let marker = bytes[index]
            index += 1
            if marker == 0x01 || (0xD0 ... 0xD8).contains(marker) {
                continue
            }
            if marker == 0xD9 || marker == 0xDA {
                return nil
            }
            guard index + 1 < bytes.count else { return nil }
            let length = Int(bytes[index]) << 8 | Int(bytes[index + 1])
            guard length >= 2 else { return nil }
            if (0xC0 ... 0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                guard length >= 7, index + 6 < bytes.count else { return nil }
                let height = Int(bytes[index + 3]) << 8 | Int(bytes[index + 4])
                let width = Int(bytes[index + 5]) << 8 | Int(bytes[index + 6])
                guard width > 0, height > 0 else { return nil }
                return (width, height)
            }
            index += length
        }
        return nil
    }
}
