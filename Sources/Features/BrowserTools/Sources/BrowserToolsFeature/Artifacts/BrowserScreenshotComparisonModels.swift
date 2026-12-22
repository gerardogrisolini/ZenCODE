//
//  BrowserScreenshotComparisonModels.swift
//  BrowserToolsFeature
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// Legacy encoded-byte metadata. These fields remain part of the public output
/// for compatibility, but they are not used as the visual equivalence result.
struct BrowserScreenshotByteComparison: Codable, Hashable, Sendable {
    let comparedByteCount: Int
    let changedByteCount: Int
    let sizeDeltaBytes: Int
    let encodedBytesIdentical: Bool
    let samePixelDimensions: Bool
}

struct BrowserScreenshotDiffBoundingBox: Codable, Hashable, Sendable {
    /// Left-most changed pixel, zero-based from the image's left edge.
    let x: Int
    /// Top-most changed pixel, zero-based from the image's top edge.
    let y: Int
    let width: Int
    let height: Int
}
