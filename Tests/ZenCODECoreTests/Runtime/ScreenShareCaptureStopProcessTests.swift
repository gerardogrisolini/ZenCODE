//
//  ScreenShareCaptureStopProcessTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Synchronization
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
            let started = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: feature.root
            )
            #expect(started.status != .failed, "\(started.output)")
            #expect(fixture.share.activeOwner() == fixture.owner("session-1"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
            #expect(feature.screenActions() == ["start"])

            // A change of model or of agent: the executor of the old backend goes.
            await fixture.executor.shutdown()

            let arrived = await eventuallyHolds { feature.screenActions().count >= 2 }
            #expect(arrived)
            #expect(feature.screenActions() == ["start", "stop"])
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func closingTheSessionSendsTheStopToTheLiveChild() async throws {
        try await withScriptedFeature { feature, fixture in
            let started = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: feature.root
            )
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

    @Test
    func aDelayedStopTargetsOnlyTheRetiredCapture() async throws {
        try await withScriptedFeature { feature, fixture in
            let started = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: feature.root
            )
            #expect(started.status != .failed, "\(started.output)")
            #expect(feature.screenActions() == ["start"])

            let first = try #require(fixture.share.activeCapture())
            #expect(feature.requests().first?.eventStreamID == first.id)
            fixture.share.endAll()
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            let second = try #require(fixture.share.begin(owner: other))

            // A delayed cleanup must not target the capture now active, even
            // though the same child is still serving requests.
            await fixture.runtime.stopScreenCaptureIfRunning(first.id)
            #expect(feature.screenActions() == ["start", "stop"])
            #expect(feature.requests().last?.eventStreamID == first.id)
            #expect(fixture.share.activeCapture() == second)
        }
    }
}
