//
//  ScreenShareGateTests+Release.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

extension ScreenShareGateTests {
    // MARK: Release

    @Test
    func closingTheSessionReleasesItsShare() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owned = fixture.owner("session-1")
            #expect(fixture.share.begin(owner: owned) != nil)

            // Another session of the same executor, and another executor: the
            // share is not theirs to close.
            await fixture.executor.removeToolProviders(sessionID: "session-2")
            #expect(fixture.share.activeCapture()?.owner == owned)
            let sibling = fixture.sibling()
            await sibling.removeToolProviders(sessionID: "session-1")
            #expect(fixture.share.activeCapture()?.owner == owned)

            // Nothing of what was not the owner's asked the feature to stop.
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)

            await fixture.executor.removeToolProviders(sessionID: "session-1")
            #expect(fixture.share.activeCapture()?.owner == nil)
            let stopRequested = try await waitForStopRequests(of: fixture.runtime)
            #expect(stopRequested)
            // The model of the executor is still there for the next share.
            #expect(fixture.share.delivery(executorID: fixture.executor.screenShareOwnerID) == .imageItems)
        }
    }

    @Test
    func shuttingTheExecutorDownReleasesAndForgetsIt() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let executorID = fixture.executor.screenShareOwnerID
            #expect(fixture.share.begin(owner: fixture.owner("session-1")) != nil)
            fixture.share.markImagesUnsupported(fixture.owner("session-1"))

            await fixture.executor.shutdown()

            #expect(fixture.share.activeCapture()?.owner == nil)
            #expect(fixture.share.delivery(executorID: executorID) == .unsupported)
            #expect(!fixture.share.imagesUnsupported(fixture.owner("session-1")))
        }
    }

    @Test
    func shuttingTheExecutorDownStopsTheCapture() async throws {
        try await withIsolatedSupportDirectory {
            // The host asks the feature to stop when the executor shuts down with
            // a live share: a change of model or of agent would otherwise leave
            // the screen captured for the rest of the five minutes.
            let fixture = makeFixture()
            #expect(fixture.share.begin(owner: fixture.owner("session-1")) != nil)
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)

            await fixture.executor.shutdown()

            let stopRequested = try await waitForStopRequests(of: fixture.runtime)
            #expect(stopRequested)
            #expect(fixture.share.activeCapture()?.owner == nil)
        }
    }

    @Test
    func shuttingDownWithNoShareOrAnotherExecutorsAsksNothing() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let sibling = fixture.sibling()
            let siblingOwner = Owner(executorID: sibling.screenShareOwnerID, sessionID: "session-1")

            // No share at all, then a share of another executor, which is not this
            // one's to stop.
            await fixture.executor.shutdown()
            #expect(fixture.share.begin(owner: siblingOwner) != nil)
            await fixture.executor.shutdown()

            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)
            #expect(fixture.share.activeCapture()?.owner == siblingOwner)
        }
    }

    @Test
    func shuttingDownDoesNotCloseTheShareOfAnotherExecutor() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let sibling = fixture.sibling()
            let siblingOwner = Owner(executorID: sibling.screenShareOwnerID, sessionID: "session-1")
            #expect(fixture.share.begin(owner: siblingOwner) != nil)

            await fixture.executor.shutdown()

            #expect(fixture.share.activeCapture()?.owner == siblingOwner)
            #expect(fixture.share.delivery(executorID: sibling.screenShareOwnerID) == .imageItems)
        }
    }

    @Test
    func aBackendThatReplacesAnotherCanShareOnceTheOldOneShutDown() async throws {
        try await withIsolatedSupportDirectory {
            // A change of model or of agent replaces the backend, and the old
            // one shuts down with its executor. The share must be gone by then:
            // the new executor is another owner, and would be refused.
            let fixture = makeFixture()
            #expect(fixture.share.begin(owner: fixture.owner("session-1")) != nil)
            let replacement = fixture.sibling()

            let beforeShutdown = DirectToolExecutor.screenShareStartRefusal(
                sessionID: "session-1",
                executorID: replacement.screenShareOwnerID,
                delivery: fixture.share.delivery(executorID: replacement.screenShareOwnerID),
                source: SampleScreen.source,
                active: fixture.share.activeCapture()
            )
            #expect(beforeShutdown == .anotherShareActive)

            await fixture.executor.shutdown()

            let afterShutdown = DirectToolExecutor.screenShareStartRefusal(
                sessionID: "session-1",
                executorID: replacement.screenShareOwnerID,
                delivery: fixture.share.delivery(executorID: replacement.screenShareOwnerID),
                source: SampleScreen.source,
                active: fixture.share.activeCapture()
            )
            #expect(afterShutdown == nil)
        }
    }

    // MARK: The feature process

    @Test
    func stoppingTheCaptureNeverStartsTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            // The executable does not exist: if the runtime tried to start the
            // process, it would register it first.
            let fixture = makeFixture(features: [screenFeature()])
            #expect(fixture.share.begin(owner: fixture.owner("session-1")) != nil)

            // The release closes the share and spawns the task that asks the
            // feature to stop: wait for that task to have run before looking.
            await fixture.executor.removeToolProviders(sessionID: "session-1")
            let stopRequested = try await waitForStopRequests(of: fixture.runtime)
            #expect(stopRequested)

            // The same, called and awaited, and the shutdown of an executor that
            // has nothing left to release.
            await fixture.runtime.stopScreenCaptureIfRunning(
                SwiftFeatureScreenShare.Capture(owner: fixture.owner("session-1"), source: SampleScreen.source)
            )
            await fixture.executor.shutdown()

            // The runtime is an actor: it answers after the stop it was asked has
            // gone through its checks, and none of them registered a process.
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeCapture()?.owner == nil)
        }
    }
}
