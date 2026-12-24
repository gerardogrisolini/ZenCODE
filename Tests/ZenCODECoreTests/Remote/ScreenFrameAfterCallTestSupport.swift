//
//  ScreenFrameAfterCallTestSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/12/26.
//

import FeatureKit
import Foundation
import Testing
@testable import ZenCODERuntime

private typealias Frame = SwiftFeatureScreenShare.Frame

/// A confirmed share of a new owner whose executor declared
/// `.imagePerRequest`, with the frame `sequence` when one is given.
func makeSharedScreen(sequence: UInt64? = 1) throws -> (SwiftFeatureScreenShare, Owner) {
    let share = SwiftFeatureScreenShare()
    let owner = Owner(executorID: UUID(), sessionID: "session-\(UUID().uuidString)")
    share.declare(.imagePerRequest, executorID: owner.executorID)
    _ = try #require(share.begin(owner: owner))
    if let sequence {
        share.receiveForCapture(SampleScreen.event(sequence: sequence))
    }
    return (share, owner)
}

/// A call of the tool that acts on the screen, with `arguments`.
func runCall(_ arguments: [String: Any], toolName: String = SampleScreen.controlToolName) throws -> DirectAgentToolCall {
    DirectAgentToolCall(
        id: "call-\(UUID().uuidString)",
        name: toolName,
        argumentsObject: arguments,
        argumentsJSON: String(
            decoding: try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]),
            as: UTF8.self
        )
    )
}

func featureResult() -> SwiftFeatureInvocationResult {
    SwiftFeatureInvocationResult(output: #"{"ok": true}"#, attachments: [])
}

/// The preflight of a call that may change the screen, and that of one that
/// only depends on it.
let mayChangeFrames = FeatureLiveFrameUse(requiresActiveCapture: false, mayChangeFrames: true)
let requiresFrames = FeatureLiveFrameUse(requiresActiveCapture: true, mayChangeFrames: false)

struct ActionFailure: Error {}

/// An executor on its own runtime that declared `.imagePerRequest`.
struct ExecutorFixture {
    let executor: DirectToolExecutor
    let runtime: SwiftFeatureRuntime

    init() {
        runtime = SwiftFeatureRuntime(features: [])
        executor = DirectToolExecutor(
            swiftFeatureRuntime: runtime,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        runtime.screenShare.declare(.imagePerRequest, executorID: executor.screenShareOwnerID)
    }

    var share: SwiftFeatureScreenShare { runtime.screenShare }

    func owner(_ sessionID: String) -> Owner {
        Owner(executorID: executor.screenShareOwnerID, sessionID: sessionID)
    }

    /// Runs `call` for `sessionID` through the executor's tracking, with a
    /// feature whose preflight says `use` and that answers or fails.
    @discardableResult
    func run(
        _ call: DirectAgentToolCall,
        use: FeatureLiveFrameUse? = mayChangeFrames,
        sessionID: String?,
        failing: Bool = false
    ) async throws -> SwiftFeatureInvocationResult? {
        try await executor.trackingScreenShare(sessionID: sessionID, toolCall: call, use: use) { _ in
            if failing {
                throw ActionFailure()
            }
            return featureResult()
        }
    }
}

func elapsed(since start: ContinuousClock.Instant) -> Duration {
    start.duration(to: .now)
}
