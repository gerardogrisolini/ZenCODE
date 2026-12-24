//
//  ScreenShareCaptureStopProcessTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Testing
@testable import ZenCODERuntime

/// The stop of the capture against a live feature child, which the cases of
/// `ScreenShareGateTests` cannot see: they run without one.
// Serialized: each case spawns a real child through Foundation.Process, whose
// exit servicing is process-global.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ScreenShareCaptureStopProcessTests {
    @Test
    func shuttingTheExecutorDownSendsTheStopToTheLiveChild() async throws {
        try await withScriptedFeature { feature, fixture in
            let started = await fixture.dispatch(screenCall("start"), in: feature.root)
            #expect(started.status != .failed, "\(started.output)")
            #expect(fixture.share.activeCapture()?.owner == fixture.owner("session-1"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
            #expect(feature.screenActions() == ["start"])

            // A change of model or of agent: the executor of the old backend goes.
            await fixture.executor.shutdown()

            let arrived = await eventuallyHolds { feature.screenActions().count >= 2 }
            #expect(arrived)
            #expect(feature.screenActions() == ["start", "stop"])
            #expect(fixture.share.activeCapture()?.owner == nil)
        }
    }

    @Test
    func closingTheSessionSendsTheStopToTheLiveChild() async throws {
        try await withScriptedFeature { feature, fixture in
            let started = await fixture.dispatch(screenCall("start"), in: feature.root)
            #expect(started.status != .failed, "\(started.output)")

            // Another session closing is not the owner's: nothing is stopped.
            await fixture.executor.removeToolProviders(sessionID: "session-2")
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)

            await fixture.executor.removeToolProviders(sessionID: "session-1")

            let arrived = await eventuallyHolds { feature.screenActions().count >= 2 }
            #expect(arrived)
            #expect(feature.screenActions() == ["start", "stop"])
        }
    }

    /// The child is born to list the tools, before the host knows that one of them
    /// sends events, and its first frame still arrives.
    @Test
    func theFramesArriveThroughAProcessBornToListTheTools() async throws {
        try await withScriptedFeature { feature, fixture in
            // A call that no feature serves asks no feature for its tools.
            _ = await fixture.dispatch(screenCall("start", toolName: "todo.read"), in: feature.root)
            #expect(feature.requests().isEmpty)

            let started = await fixture.dispatch(screenCall("start"), in: feature.root)

            #expect(started.status != .failed, "\(started.output)")
            #expect(feature.requests().map(\.operation) == [.listTools, .invoke])
            let current = try #require(fixture.share.currentFrame(for: fixture.owner("session-1")))
            #expect(current.frame.sequence == 1)
            #expect(current.capture.source.featureID == SampleScreen.featureID)
            #expect(current.capture.source.toolName == SampleScreen.toolName)
            #expect(current.capture.source.guidance == "To act on the screen, use sample.control.")
        }
    }

    @Test
    func onlyTheCallsAboutTheFramesSayThatTheHostTakesEvents() async throws {
        try await withScriptedFeature { feature, fixture in
            let control = screenCall("click", toolName: "sample.control")
            // Its coordinates refer to a frame there is not: it does not run.
            let refused = await fixture.dispatch(control, in: feature.root)
            #expect(refused.output.contains(DirectToolExecutor.screenShareRequiredMessage))
            #expect(feature.invocations().isEmpty)

            _ = await fixture.dispatch(screenCall("start"), in: feature.root)
            let capture = try #require(fixture.share.activeCapture())
            let acted = await fixture.dispatch(control, in: feature.root)
            #expect(acted.status != .failed, "\(acted.output)")
            let marker = fixture.share.frameChangingCallMarker(for: fixture.owner("session-1"))
            #expect(marker?.toolName == "sample.control")
            #expect(marker?.frameSequence == 1)
            _ = await fixture.dispatch(screenCall("start", toolName: "sample.plain"), in: feature.root)
            _ = await fixture.dispatch(screenCall("pause"), in: feature.root)
            _ = await fixture.dispatch(screenCall("stop"), in: feature.root)
            _ = await fixture.dispatch(screenCall("status"), in: feature.root)

            let calls = feature.invocations()
            #expect(calls.map(\.toolName) == [
                "sample.screen", "sample.control", "sample.plain", "sample.screen", "sample.screen", "sample.screen"
            ])
            #expect(calls.map(\.hostAcceptsEvents) == [true, true, nil, true, true, true])
            #expect(calls.map(\.eventStreamID) == [capture.id, capture.id, nil, nil, capture.id, nil])
        }
    }

    @Test
    func aDelayedStopTargetsOnlyTheRetiredCapture() async throws {
        try await withScriptedFeature { feature, fixture in
            let started = await fixture.dispatch(screenCall("start"), in: feature.root)
            #expect(started.status != .failed, "\(started.output)")
            #expect(feature.screenActions() == ["start"])

            let first = try #require(fixture.share.activeCapture())
            #expect(feature.invocations().first?.eventStreamID == first.id)
            fixture.share.endAll()
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            let second = try #require(fixture.share.begin(owner: other))

            // A delayed cleanup must not target the capture now active, even
            // though the same child is still serving requests.
            await fixture.runtime.stopScreenCaptureIfRunning(first)
            #expect(feature.screenActions() == ["start", "stop"])
            #expect(feature.requests().last?.eventStreamID == first.id)
            #expect(fixture.share.activeCapture() == second)
        }
    }
}
