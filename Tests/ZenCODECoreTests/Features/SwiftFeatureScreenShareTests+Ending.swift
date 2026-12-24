//
//  SwiftFeatureScreenShareTests+Ending.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Testing
@testable import ZenCODERuntime

extension SwiftFeatureScreenShareTests {
    // MARK: End of the share

    @Test(arguments: ["stopped", "expired", "display_unavailable", "capture_failed", "something_new"])
    func screenEndedClosesTheShare(reason: String) {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(screenEvent(sequence: 1))

        share.receiveForCapture(endedEvent(reason: reason))

        #expect(share.activeCapture()?.owner == nil)
        #expect(share.latestFrame(for: owner) == nil)
        // A late frame of the closed share is dropped, not carried over.
        share.receiveForCapture(screenEvent(sequence: 2))
        #expect(share.latestFrame(for: owner) == nil)

        // The next share starts clean.
        #expect(share.begin(owner: owner) != nil)
        #expect(share.latestFrame(for: owner) == nil)
        share.receiveForCapture(screenEvent(sequence: 1))
        #expect(share.latestFrame(for: owner)?.sequence == 1)
    }

    @Test
    func theEndOfTheProcessClosesTheShare() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let next = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(screenEvent(sequence: 1))

        share.receive(.processEnded)

        #expect(share.activeCapture()?.owner == nil)
        #expect(share.latestFrame(for: owner) == nil)
        #expect(share.begin(owner: next) != nil)
    }

    @Test
    func theEndEventsDoNothingWithoutAShare() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()

        share.receive(.processEnded)
        share.receiveForCapture(endedEvent(reason: "stopped"))

        #expect(share.activeCapture()?.owner == nil)
        #expect(share.begin(owner: owner) != nil)
    }

    // MARK: Images

    @Test
    func imagesUnsupportedIsKeptPerOwner() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let otherSession = makeOwner(executorID: owner.executorID)
        let otherExecutor = makeOwner(sessionID: owner.sessionID)

        #expect(!share.imagesUnsupported(owner))
        share.markImagesUnsupported(owner)

        #expect(share.imagesUnsupported(owner))
        #expect(!share.imagesUnsupported(otherSession))
        #expect(!share.imagesUnsupported(otherExecutor))
    }

    @Test
    func imagesUnsupportedSurvivesTheEndAndClearsOnTheNextBegin() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let other = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.markImagesUnsupported(owner)
        share.markImagesUnsupported(other)

        share.receiveForCapture(endedEvent(reason: "stopped"))
        share.endAll()
        #expect(share.imagesUnsupported(owner))

        // A new share probes the model again, for its owner only.
        #expect(share.begin(owner: owner) != nil)
        #expect(!share.imagesUnsupported(owner))
        #expect(share.imagesUnsupported(other))
    }

    @Test
    func forgettingTheExecutorClearsItsImageMarks() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let bystander = makeOwner()
        share.markImagesUnsupported(owner)
        share.markImagesUnsupported(makeOwner(executorID: owner.executorID))
        share.markImagesUnsupported(bystander)

        share.forget(executorID: owner.executorID)

        #expect(!share.imagesUnsupported(owner))
        #expect(share.imagesUnsupported(bystander))
    }

    // MARK: Concurrency

    @Test
    func concurrentEventsAndReadsKeepTheNewestFrame() async {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        let count: UInt64 = 300

        await withTaskGroup(of: Void.self) { group in
            for sequence in 1...count {
                group.addTask {
                    share.receiveForCapture(screenEvent(sequence: sequence, jpeg: Data([UInt8(truncatingIfNeeded: sequence)])))
                    _ = share.latestFrame(for: owner)
                    _ = share.activeCapture()?.owner
                    _ = share.imagesUnsupported(owner)
                }
            }
        }

        #expect(share.latestFrame(for: owner)?.sequence == count)
    }

    // MARK: Runtime

    @Test
    func runtimeOwnsOneShareAndClosesItOnShutdown() async {
        let runtime = SwiftFeatureRuntime(features: [], featureSearchRoots: [])
        let other = SwiftFeatureRuntime(features: [], featureSearchRoots: [])
        let owner = makeOwner()
        #expect(runtime.screenShare === runtime.screenShare)
        #expect(runtime.screenShare !== other.screenShare)

        #expect(runtime.screenShare.begin(owner: owner) != nil)
        #expect(other.screenShare.activeCapture()?.owner == nil)

        await runtime.shutdown()

        #expect(runtime.screenShare.activeCapture()?.owner == nil)
    }

    @Test
    func runtimeClosesTheShareWhenTheFeatureBundlesReload() async {
        let runtime = SwiftFeatureRuntime(features: [], featureSearchRoots: [])
        let owner = makeOwner()
        #expect(runtime.screenShare.begin(owner: owner) != nil)
        runtime.screenShare.receiveForCapture(screenEvent(sequence: 1))

        await runtime.reloadFeatureBundles()

        #expect(runtime.screenShare.activeCapture()?.owner == nil)
        #expect(runtime.screenShare.latestFrame(for: owner) == nil)
    }

    /// Every process reports to the share, which takes the events of the feature
    /// that serves the open share and of no other.
    @Test
    func onlyTheFeatureThatServesTheShareAffectsIt() throws {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let capture = try #require(share.begin(owner: owner))
        func receive(_ event: FeaturePersistentProcessEvent, from featureID: String) {
            guard case let .event(value) = event else { return share.receive(event, from: featureID) }
            var attributes = value.attributes
            attributes["captureID"] = capture.id.uuidString
            share.receive(
                .event(FeaturePersistentEvent(event: value.event, attributes: attributes, data: value.data)),
                from: featureID
            )
        }

        receive(screenEvent(sequence: 1), from: SampleScreen.featureID)
        for other in ["other-screen", "sample-screen-copy", ""] {
            // Even with the ID of the open capture.
            receive(screenEvent(sequence: 2), from: other)
            receive(endedEvent(reason: "stopped"), from: other)
            receive(.processEnded, from: other)
            #expect(share.activeCapture() == capture, "\(other)")
            #expect(share.latestFrame(for: owner)?.sequence == 1, "\(other)")
        }

        receive(screenEvent(sequence: 2), from: SampleScreen.featureID)
        #expect(share.latestFrame(for: owner)?.sequence == 2)
        receive(.processEnded, from: SampleScreen.featureID)
        #expect(share.activeCapture()?.owner == nil)
    }
}
