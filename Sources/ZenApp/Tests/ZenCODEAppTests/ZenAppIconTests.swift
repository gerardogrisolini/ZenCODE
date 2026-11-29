//
//  ZenAppIconTests.swift
//  ZenApp
//
//  The icon resource, the tile drawn from it, and the lookup of its bundle.
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import ZenCODEApp

/// Locations in the checkout, found from this file.
private enum IconPaths {
    /// The root of the `ZenApp` package (`Sources/ZenApp`).
    static let package = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // ZenCODEAppTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // ZenApp
    /// The copy of the icon that the app loads.
    static let resource = package.appendingPathComponent("Sources/ZenCODEApp/Resources/icon.svg")
    /// The source of truth, at the root of the repository.
    static let asset = package
        .deletingLastPathComponent()  // Sources
        .deletingLastPathComponent()  // repository root
        .appendingPathComponent("Assets/icon.svg")
}

/// A temporary directory that is removed with the value.
private struct TemporaryDirectory: ~Copyable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenAppIconTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// The pixels of an `NSImage` drawn into an sRGB bitmap, read back as bytes
/// so that no color conversion alters them.
private struct RenderedPixels {
    let width: Int
    private let bytes: [UInt8]
    private let bytesPerRow: Int

    /// Draws `image` over a transparent `pixels` x `pixels` bitmap.
    @MainActor
    init(drawing image: NSImage, pixels: Int) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil,
                width: pixels,
                height: pixels,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let data = try #require(context.data)
        width = pixels
        bytesPerRow = context.bytesPerRow
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: bytesPerRow * pixels))
    }

    /// The color of a pixel, each component in `0...1` (the origin is the top
    /// left). The color is not premultiplied.
    subscript(x: Int, y: Int) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        let offset = y * bytesPerRow + x * 4
        let alpha = Double(bytes[offset + 3]) / 255
        guard alpha > 0 else {
            return (0, 0, 0, 0)
        }
        func component(_ index: Int) -> Double {
            min(Double(bytes[offset + index]) / 255 / alpha, 1)
        }
        return (component(0), component(1), component(2), alpha)
    }
}

@Suite("App icon resource")
struct ZenAppIconResourceTests {
    @Test("the bundled icon is byte-identical to Assets/icon.svg")
    func bundledCopyMatchesTheAsset() throws {
        let resource = try Data(contentsOf: IconPaths.resource)
        let asset = try Data(contentsOf: IconPaths.asset)
        #expect(!resource.isEmpty)
        #expect(resource == asset)
    }
}

@Suite("App icon tile")
@MainActor
struct ZenAppIconTileTests {


}

@Suite("App icon lookup")
struct ZenAppIconLookupTests {
    private static let bundleName = "ZenApp_ZenCODEApp"

    /// A resource bundle with an `icon.svg`, laid out the shallow way.
    private func makeBundle(in directory: URL, name: String) throws {
        let bundle = directory.appendingPathComponent(name + ".bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
            .write(to: bundle.appendingPathComponent("icon.svg"))
    }




}

@Suite("App icon export")
@MainActor
struct ZenAppIconExportTests {

}
