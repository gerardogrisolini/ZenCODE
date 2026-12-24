//
//  ScreenShareTestSupport.swift
//  ZenCODECoreTests
//

import FeatureKit
import Foundation
import ToolCore
@testable import ZenCODERuntime

typealias Owner = SwiftFeatureScreenShare.Owner

/// A feature that shares the screen, and the frame and the event the suites of
/// the screen share feed it.
enum SampleScreen {
    static let featureID = "sample-screen"
    static let toolName = "sample.screen"
    /// A tool of the same feature that acts on the screen.
    static let controlToolName = "sample.control"
    static let contract = ToolHostContract(liveFrames: ToolLiveFrameSource(
        guidance: "To act on the screen, use sample.control.",
        staleFrameHint: "Look again with sample.control.",
        unsupportedModelHint: "use sample.control to describe the screen instead."
    ))
    static let source = source()

    static func source(
        featureID: String = featureID,
        toolName: String = toolName
    ) -> SwiftFeatureScreenShare.Source {
        SwiftFeatureScreenShare.Source(
            featureID: featureID,
            toolName: toolName,
            declaration: contract.liveFrames ?? ToolLiveFrameSource()
        )
    }

    static var guidance: String { RemoteGenerationClient.screenGuidance(from: source) }

    /// What the consent gate establishes about a call of `toolCall`'s tool, which
    /// the feature `featureID` serves: ``toolName`` shares the screen, and the
    /// preflight of any other tool answers `use`.
    static func gate(
        for toolCall: DirectAgentToolCall,
        featureID: String = featureID,
        use: FeatureLiveFrameUse? = nil
    ) -> DirectToolHostGate {
        let sharesTheScreen = toolCall.name == toolName
        let contract = sharesTheScreen ? contract : ToolHostContract(requiresPreflight: true)
        return DirectToolHostGate(
            declaration: SwiftFeatureToolDeclaration(
                feature: SwiftFeatureBundle(
                    id: featureID,
                    executableURL: FileManager.default.temporaryDirectory.appendingPathComponent(featureID),
                    tools: []
                ),
                contract: contract,
                requiresPreflight: contract.requiresPreflight,
                isUncertain: false,
                isListingComplete: true,
                isAdmittedByReadOnlyGrant: true,
                catalogRevision: 0
            ),
            preflight: sharesTheScreen ? nil : FeatureToolPreflight(liveFrames: use)
        )
    }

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

/// The sample feature serves the share, unless a test says otherwise.
extension SwiftFeatureScreenShare {
    func begin(owner: Owner, awaitingStart: Bool = false) -> Capture? {
        begin(owner: owner, source: SampleScreen.source, awaitingStart: awaitingStart)
    }

    func receive(_ event: FeaturePersistentProcessEvent) {
        receive(event, from: SampleScreen.featureID)
    }

    func markFrameChangingCall(for owner: Owner, at instant: ContinuousClock.Instant = .now) -> Bool {
        markFrameChangingCall(for: owner, by: SampleScreen.controlToolName, at: instant)
    }
}

extension DirectToolExecutor {
    /// Tracks a call of the sample feature, whose preflight answers `use`.
    func trackingScreenShare(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        use: FeatureLiveFrameUse? = nil,
        invoke: @Sendable (UUID?) async throws -> SwiftFeatureInvocationResult?
    ) async throws -> SwiftFeatureInvocationResult? {
        try await trackingScreenShare(
            sessionID: sessionID,
            toolCall: toolCall,
            gate: SampleScreen.gate(for: toolCall, use: use),
            invoke: invoke
        )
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
