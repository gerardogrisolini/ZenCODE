//
//  ScreenFrameDesktopActionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/12/26.
//
//  The shared screen after a `macos.run` action: which actions mark the share,
//  the mark itself (only on the confirmed share of its owner, also after a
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

private typealias Owner = SwiftFeatureScreenShare.Owner
private typealias Frame = SwiftFeatureScreenShare.Frame

private let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])

/// A frame captured at 2001-01-01T00:00:00Z, as the share keeps it from
/// ``frameEvent(sequence:)``.
private func sampleFrame(sequence: UInt64) -> Frame {
    Frame(
        sequence: sequence,
        jpeg: sampleJPEG,
        width: 768,
        height: 432,
        capturedAt: Date(timeIntervalSinceReferenceDate: 0)
    )
}

/// A valid `screen.frame` event of the feature.
private func frameEvent(sequence: UInt64) -> FeaturePersistentProcessEvent {
    .event(FeaturePersistentEvent(
        event: SwiftFeatureScreenShare.frameEventName,
        attributes: [
            "sequence": String(sequence),
            "width": "768",
            "height": "432",
            "capturedAt": "2001-01-01T00:00:00Z",
            "contentType": SwiftFeatureScreenShare.jpegContentType
        ],
        data: sampleJPEG
    ))
}

/// A confirmed share of a new owner whose executor declared
/// `.imagePerRequest`, with the frame `sequence` when one is given.
private func makeSharedScreen(sequence: UInt64? = 1) throws -> (SwiftFeatureScreenShare, Owner) {
    let share = SwiftFeatureScreenShare()
    let owner = Owner(executorID: UUID(), sessionID: "session-\(UUID().uuidString)")
    share.declare(.imagePerRequest, executorID: owner.executorID)
    _ = try #require(share.begin(owner: owner))
    if let sequence {
        share.receiveForCapture(frameEvent(sequence: sequence))
    }
    return (share, owner)
}

private func mayChangeScreen(_ arguments: [String: Any]) -> Bool {
    DirectToolExecutor.desktopActionMayChangeScreen(arguments: arguments)
}

/// A `macos.run` call with `arguments`, as the model wrote it.
private func runCall(_ arguments: [String: Any], toolName: String = "macos.run") throws -> DirectAgentToolCall {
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

private func featureResult() -> SwiftFeatureInvocationResult {
    SwiftFeatureInvocationResult(output: #"{"ok": true}"#, attachments: [])
}

private struct ActionFailure: Error {}

/// An executor on its own runtime that declared `.imagePerRequest`.
private struct ExecutorFixture {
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
    /// feature that answers or fails.
    @discardableResult
    func run(
        _ call: DirectAgentToolCall,
        sessionID: String?,
        failing: Bool = false
    ) async throws -> SwiftFeatureInvocationResult? {
        try await executor.trackingScreenShare(sessionID: sessionID, toolCall: call) { _ in
            if failing {
                throw ActionFailure()
            }
            return featureResult()
        }
    }
}

/// Runs `body` with the support directory scoped to a new UUID-named one, so
/// nothing reads or writes the real `~/.zencode`.
private func isolated<T>(_ body: () async throws -> T) async throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-frame-desktop-action-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try await AppStorageDirectory.withSupportDirectoryURL(root) {
        try await body()
    }
}

private func elapsed(since start: ContinuousClock.Instant) -> Duration {
    start.duration(to: .now)
}

@Suite
struct ScreenFrameDesktopActionTests {
    // MARK: - Which actions mark the share

    @Test(arguments: [
        "permissions", "system_info", "list_apps", "list_windows", "list_elements", "read_text",
        "screenshot", "zoom", "read_clipboard", "write_clipboard", "wait", "wait_for"
    ])
    func readOnlyActionsDoNotMark(_ action: String) {
        #expect(!mayChangeScreen(["action": action]))
        // Read trimmed and in lowercase.
        #expect(!mayChangeScreen(["action": "  \(action.uppercased())\n"]))
    }

    @Test(arguments: [
        "click", "close_window", "type_text", "press_key", "open", "drag", "scroll", "move_mouse",
        "set_fullscreen", "request_permissions", "frobnicate", ""
    ])
    func actionsThatMayChangeTheScreenMark(_ action: String) {
        #expect(mayChangeScreen(["action": action]))
    }

    @Test
    func aMissingActionMarks() {
        #expect(mayChangeScreen([:]))
        #expect(mayChangeScreen(["action": 42]))
    }

    @Test
    func aBatchMarksWhenOneOfItsStepsMay() {
        let readOnly: [[String: Any]] = [
            ["action": "list_windows"], ["action": " Wait_For "], ["action": "screenshot"]
        ]
        #expect(!mayChangeScreen(["action": "batch", "steps": readOnly]))
        #expect(!mayChangeScreen(["action": " BATCH ", "steps": readOnly]))
        #expect(!mayChangeScreen(["action": "batch", "steps": [Any]()]))

        // A mixed batch, an unknown step, a step without action or that is
        // not an object, and a batch without steps all may.
        #expect(mayChangeScreen(["action": "batch", "steps": readOnly + [["action": "close_window"]]]))
        #expect(mayChangeScreen(["action": "batch", "steps": readOnly + [["action": "frobnicate"]]]))
        #expect(mayChangeScreen(["action": "batch", "steps": readOnly + [[String: Any]()]]))
        #expect(mayChangeScreen(["action": "batch", "steps": [["action": "list_windows"], "close_window"]]))
        #expect(mayChangeScreen(["action": "batch"]))
    }

    // MARK: - The mark of the share

    @Test
    func theMarkBelongsToTheConfirmedShareOfItsOwner() throws {
        let share = SwiftFeatureScreenShare()
        let owner = Owner(executorID: UUID(), sessionID: "session-\(UUID().uuidString)")
        let otherSession = Owner(executorID: owner.executorID, sessionID: "other-\(UUID().uuidString)")
        let otherExecutor = Owner(executorID: UUID(), sessionID: owner.sessionID)

        // No share.
        #expect(!share.markDesktopAction(for: owner))
        #expect(share.desktopActionMarker(for: owner) == nil)

        // A share awaiting its start takes no mark.
        let capture = try #require(share.begin(owner: owner, awaitingStart: true))
        #expect(!share.markDesktopAction(for: owner))
        #expect(share.confirmStart(capture))
        #expect(share.desktopActionMarker(for: owner) == nil)

        // Confirmed, before the first frame: sequence 0.
        let first = ContinuousClock.now
        #expect(share.markDesktopAction(for: owner, at: first))
        #expect(share.desktopActionMarker(for: owner) == .init(frameSequence: 0, endedAt: first))

        // A later action replaces it, with the sequence of the latest frame.
        share.receiveForCapture(frameEvent(sequence: 3))
        let second = first.advanced(by: .milliseconds(10))
        #expect(share.markDesktopAction(for: owner, at: second))
        #expect(share.desktopActionMarker(for: owner) == .init(frameSequence: 3, endedAt: second))

        // Other owners neither set nor see it.
        for other in [otherSession, otherExecutor] {
            #expect(!share.markDesktopAction(for: other))
            #expect(share.desktopActionMarker(for: other) == nil)
        }
        #expect(share.desktopActionMarker(for: owner) == .init(frameSequence: 3, endedAt: second))
    }

    @Test
    func aNewShareStartsWithoutTheMark() throws {
        let (share, owner) = try makeSharedScreen(sequence: 2)
        #expect(share.markDesktopAction(for: owner))
        let marker = try #require(share.desktopActionMarker(for: owner))

        // A repeated start of the live share keeps it.
        _ = try #require(share.begin(owner: owner))
        #expect(share.desktopActionMarker(for: owner) == marker)

        share.end(owner: owner)
        #expect(share.desktopActionMarker(for: owner) == nil)
        _ = try #require(share.begin(owner: owner))
        #expect(share.desktopActionMarker(for: owner) == nil)

        // Nor does a share that the feature ended carry it over.
        #expect(share.markDesktopAction(for: owner))
        share.receiveForCapture(.event(FeaturePersistentEvent(
            event: SwiftFeatureScreenShare.endedEventName,
            attributes: ["reason": "expired"]
        )))
        _ = try #require(share.begin(owner: owner))
        #expect(share.desktopActionMarker(for: owner) == nil)
    }

    // MARK: - The executor marks the share

    @Test
    func aDesktopActionMarksTheShareOfItsOwnerWhenItEnds() async throws {
        try await isolated {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            let share = fixture.share
            _ = try #require(share.begin(owner: owner))
            share.receiveForCapture(frameEvent(sequence: 2))
            let start = ContinuousClock.now

            let result = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: try runCall(["action": "close_window", "title": "Note"])
            ) { id in
                #expect(id == nil)
                // Recorded once the call ends, not before.
                #expect(share.desktopActionMarker(for: owner) == nil)
                return featureResult()
            }

            #expect(result != nil)
            let marker = try #require(share.desktopActionMarker(for: owner))
            #expect(marker.frameSequence == 2)
            #expect(marker.endedAt >= start)
        }
    }

    @Test
    func aDesktopActionThatFailsMarksTheShareToo() async throws {
        try await isolated {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            _ = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(frameEvent(sequence: 5))

            await #expect(throws: ActionFailure.self) {
                try await fixture.run(try runCall(["action": "click", "x": 10, "y": 10]), sessionID: "session-1", failing: true)
            }
            #expect(fixture.share.desktopActionMarker(for: owner)?.frameSequence == 5)
        }
    }

    @Test
    func aNormalizedPointerActionMarksTheShareToo() async throws {
        try await isolated {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            let capture = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(frameEvent(sequence: 1))
            let click: [String: Any] = [
                "action": "click", "coordinate_space": "screen_normalized", "x": 0.5, "y": 0.5
            ]

            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: try runCall(["action": "batch", "steps": [click]])
            ) { id in
                #expect(id == capture.id)
                return featureResult()
            }
            #expect(fixture.share.desktopActionMarker(for: owner)?.frameSequence == 1)
        }
    }

    @Test
    func readOnlyActionsAndOtherToolsLeaveNoMark() async throws {
        try await isolated {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            _ = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(frameEvent(sequence: 1))

            for arguments: [String: Any] in [
                ["action": "list_windows"],
                ["action": "wait_for", "title": "Note"],
                ["action": "batch", "steps": [["action": "list_elements"], ["action": "read_text"]]]
            ] {
                try await fixture.run(try runCall(arguments), sessionID: "session-1")
                _ = try? await fixture.run(try runCall(arguments), sessionID: "session-1", failing: true)
            }
            // A tool other than macos.run, even with a mutating action.
            try await fixture.run(try runCall(["action": "close_window"], toolName: "macos.other"), sessionID: "session-1")
            #expect(fixture.share.desktopActionMarker(for: owner) == nil)
        }
    }

    @Test
    func onlyTheOwnerOfAConfirmedShareIsMarked() async throws {
        try await isolated {
            let fixture = ExecutorFixture()
            let owner = fixture.owner("session-1")
            let close = try runCall(["action": "close_window"])

            // A share still awaiting its start.
            let capture = try #require(fixture.share.begin(owner: owner, awaitingStart: true))
            try await fixture.run(close, sessionID: "session-1")
            #expect(fixture.share.confirmStart(capture))
            #expect(fixture.share.desktopActionMarker(for: owner) == nil)

            // Another session of the same executor, another executor of the
            // same runtime, and a call without session.
            try await fixture.run(close, sessionID: "session-2")
            try await fixture.run(close, sessionID: nil)
            let sibling = DirectToolExecutor(
                swiftFeatureRuntime: fixture.runtime,
                subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
            )
            _ = try await sibling.trackingScreenShare(sessionID: "session-1", toolCall: close) { _ in featureResult() }
            #expect(fixture.share.desktopActionMarker(for: owner) == nil)

            try await fixture.run(close, sessionID: "session-1")
            #expect(fixture.share.desktopActionMarker(for: owner)?.frameSequence == 0)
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

        #expect(attachment == .frame(sampleFrame(sequence: 4)))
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
        #expect(empty.markDesktopAction(for: emptyOwner))
        #expect(try await settled(empty, emptyOwner) == nil)

        let (share, owner) = try makeSharedScreen()
        #expect(share.markDesktopAction(for: owner))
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
        #expect(share.markDesktopAction(for: owner))
        share.receiveForCapture(frameEvent(sequence: 2))
        let start = ContinuousClock.now

        let attachment = try await RemoteGenerationClient.settledScreenAttachment(
            in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
        )

        #expect(attachment == .frameAfterDesktopAction(sampleFrame(sequence: 2), .newerThanAction))
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func theWaitEndsAsSoonAsANewerFrameArrives() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 1)
        #expect(share.markDesktopAction(for: owner))
        let start = ContinuousClock.now

        let waiting = Task {
            try await RemoteGenerationClient.settledScreenAttachment(
                in: share, for: owner, settleLimit: .seconds(60), pollInterval: .milliseconds(5)
            )
        }
        try await Task.sleep(for: .milliseconds(30))
        share.receiveForCapture(frameEvent(sequence: 2))
        let attachment = try await waiting.value

        #expect(attachment == .frameAfterDesktopAction(sampleFrame(sequence: 2), .newerThanAction))
        #expect(elapsed(since: start) < .seconds(30))
    }

    @Test
    func theWaitStopsAtTheSettleLimit() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 3)
        let endedAt = ContinuousClock.now
        #expect(share.markDesktopAction(for: owner, at: endedAt))
        let settleLimit: Duration = .milliseconds(120)

        let attachment = try await RemoteGenerationClient.settledScreenAttachment(
            in: share, for: owner, settleLimit: settleLimit, pollInterval: .milliseconds(10)
        )

        #expect(attachment == .frameAfterDesktopAction(sampleFrame(sequence: 3), .olderThanAction))
        #expect(ContinuousClock.now >= endedAt.advanced(by: settleLimit))
    }

    @Test
    func noWaitOnceTheSettleLimitHasPassed() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 3)
        #expect(share.markDesktopAction(for: owner, at: ContinuousClock.now.advanced(by: .seconds(-60))))
        let start = ContinuousClock.now

        let attachment = try await RemoteGenerationClient.settledScreenAttachment(
            in: share, for: owner, settleLimit: .seconds(10), pollInterval: .milliseconds(5)
        )

        #expect(attachment == .frameAfterDesktopAction(sampleFrame(sequence: 3), .olderThanAction))
        #expect(elapsed(since: start) < .seconds(10))
    }

    @Test
    func aShareThatEndsWhileWaitingEndsTheWaitWithNothing() async throws {
        let (share, owner) = try makeSharedScreen(sequence: 1)
        #expect(share.markDesktopAction(for: owner))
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
        #expect(share.markDesktopAction(for: owner))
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
        try await isolated {
            let fixture = ExecutorFixture()
            let sessionID = "session-\(UUID().uuidString)"
            let owner = fixture.owner(sessionID)
            _ = try #require(fixture.share.begin(owner: owner))
            fixture.share.receiveForCapture(frameEvent(sequence: 1))
            // A mark in the future: anything but the isolated path would wait
            // for more than a minute.
            #expect(fixture.share.markDesktopAction(for: owner, at: ContinuousClock.now.advanced(by: .seconds(60))))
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
        let frame = sampleFrame(sequence: 42)
        let unchanged = "Shared screen (main display), frame 42 captured 2001-01-01T00:00:00Z. ZenCODE attaches the "
            + "latest frame to each request while sharing is active; it is not kept in the conversation.\n\n"
            + RemoteGenerationClient.screenGuidance
        #expect(RemoteGenerationClient.screenFrameLabel(for: frame) == unchanged)
        #expect(RemoteGenerationClient.screenFrameLabel(for: frame, actionTiming: nil) == unchanged)
    }

    @Test
    func theLabelSaysWhenTheFrameArrivedAfterTheLastAction() {
        #expect(RemoteGenerationClient.screenFrameLabel(for: sampleFrame(sequence: 42), actionTiming: .newerThanAction)
            == "Shared screen (main display), frame 42 captured 2001-01-01T00:00:00Z. "
            + "It arrived after the last macos.run action ended. ZenCODE attaches the "
            + "latest frame to each request while sharing is active; it is not kept in the conversation.\n\n"
            + RemoteGenerationClient.screenGuidance)
    }

    @Test
    func theLabelWarnsWhenTheFramePredatesTheLastAction() {
        #expect(RemoteGenerationClient.screenFrameLabel(for: sampleFrame(sequence: 42), actionTiming: .olderThanAction)
            == "Shared screen (main display), frame 42 captured 2001-01-01T00:00:00Z. "
            + "It was captured before the last macos.run action ended, and the screen has not visibly changed "
            + "since: the action may still be in progress or may have had no visible effect. Verify the real "
            + "state with macos.run (wait_for, list_windows, list_elements) before repeating or forcing it. "
            + "ZenCODE attaches the latest frame to each request while sharing is active; it is not kept in "
            + "the conversation.\n\n"
            + RemoteGenerationClient.screenGuidance)
    }

    @Test(arguments: [RemoteScreenFrameActionTiming.newerThanAction, .olderThanAction])
    func everyFormatCarriesTheLabelOfTheTiming(_ timing: RemoteScreenFrameActionTiming) throws {
        let frame = sampleFrame(sequence: 9)
        let attachment = RemoteScreenAttachment.frameAfterDesktopAction(frame, timing)
        let label = RemoteGenerationClient.screenFrameLabel(for: frame, actionTiming: timing)
        let dataURL = RemoteGenerationClient.screenFrameDataURL(for: frame)
        #expect(attachment.isFrame)
        #expect(attachment != .frame(frame))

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
        #expect(source["data"] as? String == sampleJPEG.base64EncodedString())
        #expect(source["media_type"] as? String == SwiftFeatureScreenShare.jpegContentType)
    }
}
