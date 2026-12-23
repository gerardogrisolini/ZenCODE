//
//  ScreenShareTestSupport.swift
//  ZenCODECoreTests
//

import FeatureKit
import Foundation
@testable import ZenCODERuntime

typealias Owner = SwiftFeatureScreenShare.Owner

/// The frame and the event the suites of the screen share feed it.
enum SampleScreen {
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])

    /// A frame captured at 2001-01-01T00:00:00Z, as the share keeps it from
    /// ``event(sequence:)``.
    static func frame(sequence: UInt64 = 7) -> SwiftFeatureScreenShare.Frame {
        SwiftFeatureScreenShare.Frame(
            sequence: sequence,
            jpeg: jpeg,
            width: 768,
            height: 432,
            capturedAt: Date(timeIntervalSinceReferenceDate: 0)
        )
    }

    /// A valid `screen.frame` event of the feature.
    static func event(sequence: UInt64) -> FeaturePersistentProcessEvent {
        .event(FeaturePersistentEvent(
            event: SwiftFeatureScreenShare.frameEventName,
            attributes: [
                "sequence": String(sequence),
                "width": "768",
                "height": "432",
                "capturedAt": "2001-01-01T00:00:00Z",
                "contentType": SwiftFeatureScreenShare.jpegContentType
            ],
            data: jpeg
        ))
    }
}

/// Polls until the host asked the feature of `runtime` to stop the capture: the
/// request is made by a task the release of the share spawns.
func waitForStopRequest(of runtime: SwiftFeatureRuntime) async throws -> Bool {
    await eventuallyHolds { runtime.screenCaptureStopRequestCount >= 1 }
}

/// Runs `body` with the support directory scoped to a new UUID-named one, so
/// nothing reads or writes the real `~/.zencode`.
func withIsolatedSupportDirectory<T>(_ body: () async throws -> T) async throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-share-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try await AppStorageDirectory.withSupportDirectoryURL(root) {
        try await body()
    }
}
