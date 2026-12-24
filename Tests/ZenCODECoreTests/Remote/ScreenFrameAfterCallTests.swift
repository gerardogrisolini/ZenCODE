//
//  ScreenFrameAfterCallTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/12/26.
//
//  The shared screen after an action that may change it: which calls mark the
//  share, as their feature says before they run, the mark itself (only on the confirmed share of its owner, also after a
//  failure, and gone with a new share), the short wait of a turn-based request
//  for a frame newer than the action, and the label that says whether the
//  frame it carries is. Every wait is bounded by an explicit, short settle
//  limit or ends on an event of the test, so the suite runs in parallel with
//  the others.
//

import FeatureKit
import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct ScreenFrameAfterCallTests {
    // MARK: - The mark of the share

    @Test
    func theMarkBelongsToTheConfirmedShareOfItsOwner() throws {
        let share = SwiftFeatureScreenShare()
        let owner = Owner(executorID: UUID(), sessionID: "session-\(UUID().uuidString)")
        let otherSession = Owner(executorID: owner.executorID, sessionID: "other-\(UUID().uuidString)")
        let otherExecutor = Owner(executorID: UUID(), sessionID: owner.sessionID)

        // No share.
        #expect(!share.markFrameChangingCall(for: owner))
        #expect(share.frameChangingCallMarker(for: owner) == nil)

        // A share awaiting its start takes no mark.
        let capture = try #require(share.begin(owner: owner, awaitingStart: true))
        #expect(!share.markFrameChangingCall(for: owner))
        #expect(share.confirmStart(capture))
        #expect(share.frameChangingCallMarker(for: owner) == nil)

        // Confirmed, before the first frame: sequence 0.
        let first = ContinuousClock.now
        #expect(share.markFrameChangingCall(for: owner, at: first))
        #expect(share.frameChangingCallMarker(for: owner) == .init(toolName: "sample.control", frameSequence: 0, endedAt: first))

        // A later action replaces it, with the sequence of the latest frame.
        share.receiveForCapture(SampleScreen.event(sequence: 3))
        let second = first.advanced(by: .milliseconds(10))
        #expect(share.markFrameChangingCall(for: owner, at: second))
        #expect(share.frameChangingCallMarker(for: owner) == .init(toolName: "sample.control", frameSequence: 3, endedAt: second))

        // Other owners neither set nor see it.
        for other in [otherSession, otherExecutor] {
            #expect(!share.markFrameChangingCall(for: other))
            #expect(share.frameChangingCallMarker(for: other) == nil)
        }
        #expect(share.frameChangingCallMarker(for: owner) == .init(toolName: "sample.control", frameSequence: 3, endedAt: second))
    }

    @Test
    func aNewShareStartsWithoutTheMark() throws {
        let (share, owner) = try makeSharedScreen(sequence: 2)
        #expect(share.markFrameChangingCall(for: owner))
        let marker = try #require(share.frameChangingCallMarker(for: owner))

        // A repeated start of the live share keeps it.
        _ = try #require(share.begin(owner: owner))
        #expect(share.frameChangingCallMarker(for: owner) == marker)

        share.end(owner: owner)
        #expect(share.frameChangingCallMarker(for: owner) == nil)
        _ = try #require(share.begin(owner: owner))
        #expect(share.frameChangingCallMarker(for: owner) == nil)

        // Nor does a share that the feature ended carry it over.
        #expect(share.markFrameChangingCall(for: owner))
        share.receiveForCapture(.event(FeaturePersistentEvent(
            event: SwiftFeatureScreenShare.endedEventName,
            attributes: ["reason": "expired"]
        )))
        _ = try #require(share.begin(owner: owner))
        #expect(share.frameChangingCallMarker(for: owner) == nil)
    }

    // MARK: - The executor marks the share

    @Test
    func aFrameChangingCallMarksTheShareOfItsOwnerWhenItEnds() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            let share = fixture.share
            _ = try #require(share.begin(owner: owner))
            share.receiveForCapture(SampleScreen.event(sequence: 2))
            let start = ContinuousClock.now

            let result = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: try runCall(["action": "close_window", "title": "Note"]),
                use: mayChangeFrames
            ) { id in
                #expect(id == nil)
                // Recorded once the call ends, not before.
                #expect(share.frameChangingCallMarker(for: owner) == nil)
                return featureResult()
            }

            #expect(result != nil)
            let marker = try #require(share.frameChangingCallMarker(for: owner))
            #expect(marker.toolName == "sample.control")
            #expect(marker.frameSequence == 2)
            #expect(marker.endedAt >= start)
        }
    }

    @Test
    func aFrameChangingCallThatFailsMarksTheShareToo() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            _ = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(SampleScreen.event(sequence: 5))

            await #expect(throws: ActionFailure.self) {
                try await fixture.run(try runCall(["action": "click", "x": 10, "y": 10]), sessionID: "session-1", failing: true)
            }
            #expect(fixture.share.frameChangingCallMarker(for: owner)?.frameSequence == 5)
        }
    }

    @Test
    func anActionThatRequiresTheFramesMarksTheShareToo() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            let capture = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(SampleScreen.event(sequence: 1))

            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: try runCall(["action": "click", "x": 0.5, "y": 0.5]),
                use: FeatureLiveFrameUse(requiresActiveCapture: true, mayChangeFrames: true)
            ) { id in
                #expect(id == capture.id)
                return featureResult()
            }
            #expect(fixture.share.frameChangingCallMarker(for: owner)?.frameSequence == 1)
        }
    }

    @Test
    func callsThatDoNotChangeTheScreenLeaveNoMark() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            _ = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(SampleScreen.event(sequence: 1))

            for use in [requiresFrames, .init(requiresActiveCapture: false, mayChangeFrames: false), nil] {
                let call = try runCall(["action": "list_windows"])
                try await fixture.run(call, use: use, sessionID: "session-1")
                _ = try? await fixture.run(call, use: use, sessionID: "session-1", failing: true)
            }
            // The tool that shares the screen, whatever its action.
            try await fixture.run(try runCall(["action": "pause"], toolName: SampleScreen.toolName), sessionID: "session-1")
            #expect(fixture.share.frameChangingCallMarker(for: owner) == nil)
        }
    }

    @Test
    func onlyTheOwnerOfAConfirmedShareIsMarked() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            let close = try runCall(["action": "close_window"])

            // A share still awaiting its start.
            let capture = try #require(fixture.share.begin(owner: owner, awaitingStart: true))
            try await fixture.run(close, sessionID: "session-1")
            #expect(fixture.share.confirmStart(capture))
            #expect(fixture.share.frameChangingCallMarker(for: owner) == nil)

            // Another session of the same executor, another executor of the
            // same runtime, and a call without session.
            try await fixture.run(close, sessionID: "session-2")
            try await fixture.run(close, sessionID: nil)
            let sibling = DirectToolExecutor(
                swiftFeatureRuntime: fixture.runtime,
                subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
            )
            _ = try await sibling.trackingScreenShare(sessionID: "session-1", toolCall: close, use: mayChangeFrames) { _ in
                featureResult()
            }
            #expect(fixture.share.frameChangingCallMarker(for: owner) == nil)

            try await fixture.run(close, sessionID: "session-1")
            #expect(fixture.share.frameChangingCallMarker(for: owner)?.frameSequence == 0)
        }
    }

    // MARK: - The wait of a request

    @Test
    func withoutAMarkTheRequestTakesTheLatestFrameAtOnce() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 4)
        let start = ContinuousClock.now

        let attachment = try await RemoteGenerationClient.settledScreenAttachment(
            in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
        )

        #expect(attachment == .frame(SampleScreen.frame(sequence: 4), SampleScreen.source))
        #expect(attachment == RemoteGenerationClient.screenAttachment(in: share, for: owner))
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func nothingOrTheNoticeNeverWait() async throws {
        let start = ContinuousClock.now
        func settled(_ share: SwiftFeatureScreenShare, _ owner: Owner) async throws -> RemoteScreenAttachment? {
            try await RemoteGenerationClient.settledScreenAttachment(
                in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
            )
        }

        // A share without frames, another owner, another delivery.
        let (empty, emptyOwner) = try makeSharedScreen(sequence: nil)
        #expect(empty.markFrameChangingCall(for: emptyOwner))
        #expect(try await settled(empty, emptyOwner) == nil)

        let (share, owner) = try makeSharedScreen()
        #expect(share.markFrameChangingCall(for: owner))
        #expect(try await settled(share, Owner(executorID: owner.executorID, sessionID: "other")) == nil)
        share.declare(.imageItems, executorID: owner.executorID)
        #expect(try await settled(share, owner) == nil)

        // A model that refused images gets the note.
        share.declare(.imagePerRequest, executorID: owner.executorID)
        share.markImagesUnsupported(owner)
        #expect(try await settled(share, owner) == .notice(RemoteGenerationClient.screenFrameUnsupportedNotice))
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func aFrameNewerThanTheActionGoesAtOnce() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 1)
        #expect(share.markFrameChangingCall(for: owner))
        share.receiveForCapture(SampleScreen.event(sequence: 2))
        let start = ContinuousClock.now

        let attachment = try await RemoteGenerationClient.settledScreenAttachment(
            in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
        )

        #expect(attachment == .frameAfterCall(
            SampleScreen.frame(sequence: 2), SampleScreen.source, .newerThanAction(toolName: "sample.control")
        ))
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func theWaitEndsAsSoonAsANewerFrameArrives() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 1)
        #expect(share.markFrameChangingCall(for: owner))
        let start = ContinuousClock.now

        let waiting = Task {
            try await RemoteGenerationClient.settledScreenAttachment(
                in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
            )
        }
        try await Task.sleep(for: .milliseconds(30))
        share.receiveForCapture(SampleScreen.event(sequence: 2))
        let attachment = try await waiting.value

        #expect(attachment == .frameAfterCall(
            SampleScreen.frame(sequence: 2), SampleScreen.source, .newerThanAction(toolName: "sample.control")
        ))
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func theWaitStopsAtTheSettleLimit() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 3)
        let endedAt = ContinuousClock.now
        #expect(share.markFrameChangingCall(for: owner, at: endedAt))
        let settleLimit: Duration = .milliseconds(120)

        let attachment = try await RemoteGenerationClient.settledScreenAttachment(
            in: share, for: owner, settleLimit: settleLimit, pollInterval: .milliseconds(10)
        )

        #expect(attachment == .frameAfterCall(
            SampleScreen.frame(sequence: 3), SampleScreen.source, .olderThanAction(toolName: "sample.control")
        ))
        #expect(ContinuousClock.now >= endedAt.advanced(by: settleLimit))
    }

    @Test
    func noWaitOnceTheSettleLimitHasPassed() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 3)
        #expect(share.markFrameChangingCall(for: owner, at: ContinuousClock.now.advanced(by: .seconds(-60))))
        let start = ContinuousClock.now

        let attachment = try await RemoteGenerationClient.settledScreenAttachment(
            in: share, for: owner, settleLimit: .seconds(10), pollInterval: .milliseconds(5)
        )

        #expect(attachment == .frameAfterCall(
            SampleScreen.frame(sequence: 3), SampleScreen.source, .olderThanAction(toolName: "sample.control")
        ))
        #expect(elapsed(since: start) < .seconds(10))
    }

    @Test
    func aShareThatEndsWhileWaitingEndsTheWaitWithNothing() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 1)
        #expect(share.markFrameChangingCall(for: owner))
        let start = ContinuousClock.now

        let waiting = Task {
            try await RemoteGenerationClient.settledScreenAttachment(
                in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
            )
        }
        try await Task.sleep(for: .milliseconds(30))
        share.end(owner: owner)

        #expect(try await waiting.value == nil)
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func cancellingTheWaitThrows() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 1)
        #expect(share.markFrameChangingCall(for: owner))
        let start = ContinuousClock.now

        let waiting = Task {
            try await RemoteGenerationClient.settledScreenAttachment(
                in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
            )
        }
        try await Task.sleep(for: .milliseconds(20))
        waiting.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await waiting.value
        }
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func aRequestIsolatedForTheMemoryNeverWaits() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = ExecutorFixture()
            let sessionID = "session-\(UUID().uuidString)"
            let owner = fixture.owner(sessionID)
            _ = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(SampleScreen.event(sequence: 1))
            // A mark in the future: anything but the isolated path would wait
            // for more than a minute.
            #expect(fixture.share.markFrameChangingCall(for: owner, at: ContinuousClock.now.advanced(by: .seconds(60))))
            let start = ContinuousClock.now

            let attachment = try await MemoryConsolidationContext.$isIsolated.withValue(true) {
                try await RemoteGenerationClient.settledScreenAttachment(
                    toolExecutor: fixture.executor,
                    sessionID: sessionID
                )
            }

            #expect(attachment == nil)
            #expect(elapsed(since: start) < .seconds(30))
        }
    }

    // MARK: - The label

    @Test
    func theLabelIsUnchangedWithoutAMark() {
        let frame = SampleScreen.frame(sequence: 42)
        let unchanged = "Shared screen (main display), frame 42 captured 2001-01-01T00:00:00Z. ZenCODE attaches the "
            + "latest frame to each request while sharing is active; it is not kept in the conversation.\n\n"
            + SampleScreen.guidance
        #expect(RemoteGenerationClient.screenFrameLabel(for: frame, from: SampleScreen.source) == unchanged)
        #expect(RemoteGenerationClient.screenFrameLabel(for: frame, from: SampleScreen.source, actionTiming: nil) == unchanged)
    }

    @Test
    func theLabelSaysWhenTheFrameArrivedAfterTheLastAction() {
        #expect(RemoteGenerationClient.screenFrameLabel(
            for: SampleScreen.frame(sequence: 42), from: SampleScreen.source,
            actionTiming: .newerThanAction(toolName: "sample.control")
        )
            == "Shared screen (main display), frame 42 captured 2001-01-01T00:00:00Z. "
            + "It arrived after the last sample.control action ended. ZenCODE attaches the "
            + "latest frame to each request while sharing is active; it is not kept in the conversation.\n\n"
            + SampleScreen.guidance)
    }

    @Test
    func theLabelWarnsWhenTheFramePredatesTheLastAction() {
        #expect(RemoteGenerationClient.screenFrameLabel(
            for: SampleScreen.frame(sequence: 42), from: SampleScreen.source,
            actionTiming: .olderThanAction(toolName: "sample.control")
        )
            == "Shared screen (main display), frame 42 captured 2001-01-01T00:00:00Z. "
            + "It was captured before the last sample.control action ended, and the screen has not visibly changed "
            + "since: the action may still be in progress or may have had no visible effect. "
            + "Look again with sample.control. "
            + "ZenCODE attaches the latest frame to each request while sharing is active; it is not kept in "
            + "the conversation.\n\n"
            + SampleScreen.guidance)
    }

    @Test(arguments: [
        RemoteScreenFrameActionTiming.newerThanAction(toolName: "sample.control"),
        .olderThanAction(toolName: "sample.control")
    ])
    func everyFormatCarriesTheLabelOfTheTiming(_ timing: RemoteScreenFrameActionTiming) throws {
        let frame = SampleScreen.frame(sequence: 9)
        let attachment = RemoteScreenAttachment.frameAfterCall(frame, SampleScreen.source, timing)
        let label = RemoteGenerationClient.screenFrameLabel(for: frame, from: SampleScreen.source, actionTiming: timing)
        let dataURL = RemoteGenerationClient.screenFrameDataURL(for: frame)
        #expect(attachment.isFrame)
        #expect(attachment != .frame(frame, SampleScreen.source))

        // Chat Completions: a new user message after the assistant.
        let chat = RemoteGenerationClient.chatCompletionsMessages(
            [["role": "assistant", "content": "ok"]],
            appendingScreenAttachment: attachment
        )
        let chatItems = try #require(chat.last?["content"] as? [[String: Any]])
        #expect(chat.count == 2)
        #expect(chatItems.count == 2)
        #expect(chatItems.first?["text"] as? String == label)
        #expect((chatItems.last?["image_url"] as? [String: Any])?["url"] as? String == dataURL)

        // Chat Completions: merged into a trailing user prompt.
        let merged = RemoteGenerationClient.chatCompletionsMessages(
            [["role": "user", "content": "Cosa vedi?"]],
            appendingScreenAttachment: attachment
        )
        let mergedItems = try #require(merged.last?["content"] as? [[String: Any]])
        #expect(merged.count == 1)
        #expect(mergedItems.map { $0["type"] as? String } == ["text", "text", "image_url"])
        #expect(mergedItems[1]["text"] as? String == label)

        // Responses.
        let input = RemoteGenerationClient.responsesInput([], appendingScreenAttachment: attachment)
        let responseItems = try #require((input.last as? [String: Any])?["content"] as? [[String: Any]])
        #expect(responseItems.first?["type"] as? String == "input_text")
        #expect(responseItems.first?["text"] as? String == label)
        #expect(responseItems.last?["image_url"] as? String == dataURL)

        // Anthropic Messages.
        let messages = RemoteGenerationClient.anthropicMessages([], appendingScreenAttachment: attachment)
        let blocks = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(blocks.first?["text"] as? String == label)
        let source = try #require(blocks.last?["source"] as? [String: Any])
        #expect(source["data"] as? String == SampleScreen.jpeg.base64EncodedString())
        #expect(source["media_type"] as? String == SwiftFeatureScreenShare.jpegContentType)
    }
}
