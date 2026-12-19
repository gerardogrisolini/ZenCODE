//
//  SwiftFeatureScreenShareTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Testing
@testable import ZenCODERuntime

private typealias Owner = SwiftFeatureScreenShare.Owner
private typealias Frame = SwiftFeatureScreenShare.Frame

private let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9])

private func makeOwner(
    executorID: UUID = UUID(),
    sessionID: String = "session-\(UUID().uuidString)"
) -> Owner {
    Owner(executorID: executorID, sessionID: sessionID)
}

/// An event of the feature: a valid `screen.frame` unless an attribute or the
/// data is overridden.
private func frameEvent(
    sequence: UInt64,
    jpeg: Data? = sampleJPEG,
    width: String = "1280",
    height: String = "720",
    capturedAt: String = "2001-01-01T00:00:00Z",
    contentType: String? = "image/jpeg",
    sequenceText: String? = nil,
    omitting omitted: Set<String> = []
) -> FeaturePersistentProcessEvent {
    var attributes = [
        "sequence": sequenceText ?? String(sequence),
        "width": width,
        "height": height,
        "capturedAt": capturedAt
    ]
    if let contentType {
        attributes["contentType"] = contentType
    }
    for key in omitted {
        attributes[key] = nil
    }
    return .event(FeaturePersistentEvent(event: "screen.frame", attributes: attributes, data: jpeg))
}

private func endedEvent(reason: String) -> FeaturePersistentProcessEvent {
    .event(FeaturePersistentEvent(event: "screen.ended", attributes: ["reason": reason]))
}

extension SwiftFeatureScreenShare {
    /// Stamp synthetic events the same way as the feature outbox. Supply an
    /// explicit ID to model a frame already in flight from a previous capture.
    func receiveForCapture(_ event: FeaturePersistentProcessEvent, id: UUID? = nil) {
        guard case let .event(value) = event else {
            receive(event)
            return
        }
        var attributes = value.attributes
        attributes["captureID"] = (id ?? activeCapture()?.id)?.uuidString
        receive(.event(FeaturePersistentEvent(
            id: value.id, event: value.event, attributes: attributes, data: value.data
        )))
    }
}

@Suite
struct SwiftFeatureScreenShareTests {
    // MARK: Delivery

    @Test
    func deliveryDefaultsToUnsupportedAndFollowsDeclaration() {
        let share = SwiftFeatureScreenShare()
        let first = UUID()
        let second = UUID()

        #expect(share.delivery(executorID: first) == .unsupported)

        share.declare(.imageItems, executorID: first)
        share.declare(.videoStream, executorID: second)
        #expect(share.delivery(executorID: first) == .imageItems)
        #expect(share.delivery(executorID: second) == .videoStream)

        share.declare(.imagePerRequest, executorID: first)
        #expect(share.delivery(executorID: first) == .imagePerRequest)
        #expect(share.delivery(executorID: second) == .videoStream)

        share.forget(executorID: first)
        #expect(share.delivery(executorID: first) == .unsupported)
        #expect(share.delivery(executorID: second) == .videoStream)
    }

    // MARK: Ownership

    @Test
    func onlyOneOwnerHoldsTheShare() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let otherSession = makeOwner(executorID: owner.executorID)
        let otherExecutor = makeOwner(sessionID: owner.sessionID)

        #expect(share.activeOwner() == nil)
        #expect(share.begin(owner: owner) != nil)
        #expect(share.activeOwner() == owner)

        // A pair differs by either half.
        #expect(share.begin(owner: otherSession) == nil)
        #expect(share.begin(owner: otherExecutor) == nil)
        #expect(share.activeOwner() == owner)
    }

    @Test
    func theSameOwnerReopeningItsShareKeepsFrameAndSequence() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 40))
        #expect(share.latestFrame(for: owner)?.sequence == 40)

        // A second start does not restart the capture in the feature, so the
        // share holds what it had.
        #expect(share.begin(owner: owner) != nil)
        #expect(share.activeOwner() == owner)
        #expect(share.latestFrame(for: owner)?.sequence == 40)
        // The sequence goes on from where it was: an older frame is still dropped.
        share.receiveForCapture(frameEvent(sequence: 1))
        #expect(share.latestFrame(for: owner)?.sequence == 40)
        share.receiveForCapture(frameEvent(sequence: 41))
        #expect(share.latestFrame(for: owner)?.sequence == 41)
    }

    @Test
    func theMarkOfARefusedImageSurvivesTheReopeningOfALiveShare() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.markImagesUnsupported(owner)

        #expect(share.begin(owner: owner) != nil)

        #expect(share.imagesUnsupported(owner))
    }

    @Test
    func aClosedShareOfTheSameOwnerOpensAnewFromScratch() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        // The feature ended the capture (here on its deadline): a start is a new
        // capture.
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 40))
        share.markImagesUnsupported(owner)
        share.receiveForCapture(endedEvent(reason: "expired"))
        #expect(share.activeOwner() == nil)

        #expect(share.begin(owner: owner) != nil)

        #expect(share.activeOwner() == owner)
        #expect(share.latestFrame(for: owner) == nil)
        #expect(!share.imagesUnsupported(owner))
        // The feature numbers a new capture from its start.
        share.receiveForCapture(frameEvent(sequence: 1))
        #expect(share.latestFrame(for: owner)?.sequence == 1)
    }

    @Test
    func onlyTheOwnerEndsTheShare() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let stranger = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 1))

        // `end` says whether it closed the share, so a caller that has to stop the
        // capture does not check beforehand.
        #expect(share.end(owner: stranger) == nil)
        #expect(share.activeOwner() == owner)
        #expect(share.latestFrame(for: owner)?.sequence == 1)

        #expect(share.end(owner: owner) != nil)
        #expect(share.activeOwner() == nil)
        #expect(share.latestFrame(for: owner) == nil)
        #expect(share.begin(owner: stranger) != nil)
        // A share that is already closed is not closed again.
        #expect(share.end(owner: owner) == nil)
        #expect(share.activeOwner() == stranger)
    }

    @Test
    func endAllClosesTheShareOfAnyOwner() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 1))

        share.endAll()

        #expect(share.activeOwner() == nil)
        #expect(share.latestFrame(for: owner) == nil)
        // Frames after the end belong to nobody.
        share.receiveForCapture(frameEvent(sequence: 2))
        #expect(share.latestFrame(for: owner) == nil)
    }

    @Test
    func forgettingTheExecutorClosesItsShareOnly() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let bystander = makeOwner()

        #expect(share.begin(owner: owner) != nil)
        #expect(share.forget(executorID: bystander.executorID) == nil)
        #expect(share.activeOwner() == owner)

        // It says it closed the share it owned.
        #expect(share.forget(executorID: owner.executorID) != nil)
        #expect(share.activeOwner() == nil)
        #expect(share.begin(owner: bystander) != nil)
    }

    @Test
    func forgettingAnExecutorWithNoShareClosesNothingButDropsItsState() {
        let share = SwiftFeatureScreenShare()
        let executorID = UUID()
        let owner = makeOwner(executorID: executorID)
        share.declare(.videoStream, executorID: executorID)
        share.markImagesUnsupported(owner)

        // An expired share, or one that was closed already, leaves the delivery
        // and the mark behind, and forgetting says that no share was closed.
        #expect(share.forget(executorID: executorID) == nil)

        #expect(share.delivery(executorID: executorID) == .unsupported)
        #expect(!share.imagesUnsupported(owner))
    }

    // MARK: Duration

    @Test
    func theHostKeepsNoDeadline() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let other = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 1))

        // Only the feature ends the capture on its deadline, with `screen.ended`:
        // until then the share stays open, and another owner stays out.
        #expect(share.activeOwner() == owner)
        #expect(share.latestFrame(for: owner)?.sequence == 1)
        #expect(share.begin(owner: other) == nil)

        share.receiveForCapture(endedEvent(reason: "expired"))
        #expect(share.activeOwner() == nil)
        #expect(share.latestFrame(for: owner) == nil)
        #expect(share.begin(owner: other) != nil)
    }

    @Test(arguments: [false, true])
    func delayedEventsCannotCrossCaptureBoundaries(sameOwner: Bool) throws {
        let share = SwiftFeatureScreenShare()
        let first = makeOwner()
        let next = sameOwner ? first : makeOwner()
        let original = try #require(share.begin(owner: first))
        #expect(share.begin(owner: first) == original)
        #expect(share.end(owner: first) == original.id)
        let current = try #require(share.begin(owner: next))
        #expect(current.id != original.id)

        share.receiveForCapture(frameEvent(sequence: 19), id: original.id)
        share.receive(frameEvent(sequence: 20)) // Untagged events fail closed.
        #expect(share.latestFrame(for: next) == nil)
        share.receiveForCapture(frameEvent(sequence: 1), id: current.id)
        share.receiveForCapture(endedEvent(reason: "stopped"), id: original.id)
        share.receive(endedEvent(reason: "expired"))
        #expect(share.end(owner: first, matching: original.id) == nil)
        #expect(share.activeCapture() == current)
        #expect(share.latestFrame(for: next)?.sequence == 1)
        share.receiveForCapture(endedEvent(reason: "expired"), id: current.id)
        #expect(share.activeCapture() == nil)
    }

    // MARK: Frames

    @Test
    func aValidFrameIsKeptForItsOwnerOnly() throws {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let stranger = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        #expect(share.latestFrame(for: owner) == nil)

        share.receiveForCapture(frameEvent(sequence: 7, capturedAt: "2001-01-01T00:00:01Z"))

        let frame = try #require(share.latestFrame(for: owner))
        #expect(frame.sequence == 7)
        #expect(frame.jpeg == sampleJPEG)
        #expect(frame.width == 1280)
        #expect(frame.height == 720)
        #expect(frame.capturedAt == Date(timeIntervalSinceReferenceDate: 1))
        #expect(share.latestFrame(for: stranger) == nil)
        // Reading does not consume the frame.
        #expect(share.latestFrame(for: owner) == frame)
    }

    @Test
    func capturedAtAcceptsFractionsAndOffsets() throws {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)

        share.receiveForCapture(frameEvent(sequence: 1, capturedAt: "2001-01-01T00:00:01.500Z"))
        let fractional = try #require(share.latestFrame(for: owner))
        #expect(abs(fractional.capturedAt.timeIntervalSinceReferenceDate - 1.5) < 0.001)

        share.receiveForCapture(frameEvent(sequence: 2, capturedAt: "2001-01-01T01:00:00+01:00"))
        let offset = try #require(share.latestFrame(for: owner))
        #expect(offset.sequence == 2)
        #expect(offset.capturedAt == Date(timeIntervalSinceReferenceDate: 0))
    }

    @Test
    func framesBeforeTheShareOpensBelongToNobody() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        share.receiveForCapture(frameEvent(sequence: 5))

        #expect(share.begin(owner: owner) != nil)
        #expect(share.latestFrame(for: owner) == nil)
    }

    @Test
    func theSequenceMustGrow() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)

        // The first frame of a share may carry any number, zero included.
        share.receiveForCapture(frameEvent(sequence: 0))
        #expect(share.latestFrame(for: owner)?.sequence == 0)

        share.receiveForCapture(frameEvent(sequence: 10))
        #expect(share.latestFrame(for: owner)?.sequence == 10)

        share.receiveForCapture(frameEvent(sequence: 10, jpeg: Data([0x01])))
        share.receiveForCapture(frameEvent(sequence: 9, jpeg: Data([0x02])))
        #expect(share.latestFrame(for: owner)?.sequence == 10)
        #expect(share.latestFrame(for: owner)?.jpeg == sampleJPEG)

        share.receiveForCapture(frameEvent(sequence: 11, jpeg: Data([0x03])))
        #expect(share.latestFrame(for: owner)?.sequence == 11)
        #expect(share.latestFrame(for: owner)?.jpeg == Data([0x03]))
    }

    @Test
    func theSequenceIsForgottenWhenANewShareBegins() {
        let share = SwiftFeatureScreenShare()
        let first = makeOwner()
        let second = makeOwner()
        #expect(share.begin(owner: first) != nil)
        share.receiveForCapture(frameEvent(sequence: 500))
        share.end(owner: first)

        #expect(share.begin(owner: second) != nil)
        share.receiveForCapture(frameEvent(sequence: 1))
        #expect(share.latestFrame(for: second)?.sequence == 1)
        #expect(share.latestFrame(for: first) == nil)
    }

    @Test
    func theSizeOfTheFrameIsBounded() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        let limit = SwiftFeatureScreenShare.maximumFrameBytes
        #expect(limit == 4 * 1024 * 1024)

        share.receiveForCapture(frameEvent(sequence: 1, jpeg: Data(count: limit)))
        #expect(share.latestFrame(for: owner)?.jpeg.count == limit)

        share.receiveForCapture(frameEvent(sequence: 2, jpeg: Data(count: limit + 1)))
        #expect(share.latestFrame(for: owner)?.sequence == 1)
        #expect(share.activeOwner() == owner)
    }

    @Test
    func onlyJPEGFramesAreKept() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)

        share.receiveForCapture(frameEvent(sequence: 1, contentType: "image/png"))
        share.receiveForCapture(frameEvent(sequence: 2, contentType: "IMAGE/JPEG"))
        share.receiveForCapture(frameEvent(sequence: 3, contentType: nil))
        #expect(share.latestFrame(for: owner) == nil)
        #expect(share.activeOwner() == owner)

        share.receiveForCapture(frameEvent(sequence: 4, contentType: "image/jpeg"))
        #expect(share.latestFrame(for: owner)?.sequence == 4)
    }

    @Test
    func aFrameWithMissingOrMalformedPartsIsDropped() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)

        let invalid: [FeaturePersistentProcessEvent] = [
            frameEvent(sequence: 1, jpeg: nil),
            frameEvent(sequence: 2, jpeg: Data()),
            frameEvent(sequence: 3, omitting: ["sequence"]),
            frameEvent(sequence: 4, sequenceText: "abc"),
            frameEvent(sequence: 5, sequenceText: "-1"),
            frameEvent(sequence: 6, omitting: ["width"]),
            frameEvent(sequence: 7, width: "0"),
            frameEvent(sequence: 8, width: "wide"),
            frameEvent(sequence: 9, omitting: ["height"]),
            frameEvent(sequence: 10, height: "-720"),
            frameEvent(sequence: 11, omitting: ["capturedAt"]),
            frameEvent(sequence: 12, capturedAt: "yesterday")
        ]
        for event in invalid {
            share.receiveForCapture(event)
        }

        #expect(share.latestFrame(for: owner) == nil)
        #expect(share.activeOwner() == owner)
    }

    @Test
    func aRejectedFrameKeepsThePreviousOne() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 3))

        share.receiveForCapture(frameEvent(sequence: 4, contentType: "image/png"))
        share.receiveForCapture(frameEvent(sequence: 5, width: "0"))

        #expect(share.latestFrame(for: owner)?.sequence == 3)
        // A rejected frame does not move the sequence either.
        share.receiveForCapture(frameEvent(sequence: 4))
        #expect(share.latestFrame(for: owner)?.sequence == 4)
    }

    @Test
    func otherEventsAreIgnored() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 1))

        share.receiveForCapture(.event(FeaturePersistentEvent(event: "screen.unknown", data: sampleJPEG)))
        share.receiveForCapture(.event(FeaturePersistentEvent(event: "other.frame", attributes: ["sequence": "2"])))

        #expect(share.activeOwner() == owner)
        #expect(share.latestFrame(for: owner)?.sequence == 1)
    }

    // MARK: End of the share

    @Test(arguments: ["stopped", "expired", "display_unavailable", "capture_failed", "something_new"])
    func screenEndedClosesTheShare(reason: String) {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 1))

        share.receiveForCapture(endedEvent(reason: reason))

        #expect(share.activeOwner() == nil)
        #expect(share.latestFrame(for: owner) == nil)
        // A late frame of the closed share is dropped, not carried over.
        share.receiveForCapture(frameEvent(sequence: 2))
        #expect(share.latestFrame(for: owner) == nil)

        // The next share starts clean.
        #expect(share.begin(owner: owner) != nil)
        #expect(share.latestFrame(for: owner) == nil)
        share.receiveForCapture(frameEvent(sequence: 1))
        #expect(share.latestFrame(for: owner)?.sequence == 1)
    }

    @Test
    func theEndOfTheProcessClosesTheShare() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()
        let next = makeOwner()
        #expect(share.begin(owner: owner) != nil)
        share.receiveForCapture(frameEvent(sequence: 1))

        share.receive(.processEnded)

        #expect(share.activeOwner() == nil)
        #expect(share.latestFrame(for: owner) == nil)
        #expect(share.begin(owner: next) != nil)
    }

    @Test
    func theEndEventsDoNothingWithoutAShare() {
        let share = SwiftFeatureScreenShare()
        let owner = makeOwner()

        share.receive(.processEnded)
        share.receiveForCapture(endedEvent(reason: "stopped"))

        #expect(share.activeOwner() == nil)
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
                    share.receiveForCapture(frameEvent(sequence: sequence, jpeg: Data([UInt8(truncatingIfNeeded: sequence)])))
                    _ = share.latestFrame(for: owner)
                    _ = share.activeOwner()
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
        #expect(other.screenShare.activeOwner() == nil)

        await runtime.shutdown()

        #expect(runtime.screenShare.activeOwner() == nil)
    }

    @Test
    func runtimeClosesTheShareWhenTheFeatureBundlesReload() async {
        let runtime = SwiftFeatureRuntime(features: [], featureSearchRoots: [])
        let owner = makeOwner()
        #expect(runtime.screenShare.begin(owner: owner) != nil)
        runtime.screenShare.receiveForCapture(frameEvent(sequence: 1))

        await runtime.reloadFeatureBundles()

        #expect(runtime.screenShare.activeOwner() == nil)
        #expect(runtime.screenShare.latestFrame(for: owner) == nil)
    }

    @Test
    func runtimeHandsOverTheEventsOfMacosToolsOnly() async {
        let runtime = SwiftFeatureRuntime(features: [], featureSearchRoots: [])
        let executable = FileManager.default.temporaryDirectory
            .appendingPathComponent("screen-share-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("feature")
        func bundle(id: String) -> SwiftFeatureBundle {
            SwiftFeatureBundle(
                id: id,
                executableURL: executable,
                tools: [],
                supportsPersistentSession: true
            )
        }

        #expect(SwiftFeatureScreenShare.sourceFeatureID == "macos-tools")
        #expect(await runtime.consumesPersistentEvents(of: bundle(id: "macos-tools")))
        #expect(await !runtime.consumesPersistentEvents(of: bundle(id: "xcode-tools")))
        #expect(await !runtime.consumesPersistentEvents(of: bundle(id: "macos-tools-copy")))
    }
}
