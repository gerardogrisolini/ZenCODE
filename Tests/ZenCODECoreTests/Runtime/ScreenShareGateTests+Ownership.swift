//
//  ScreenShareGateTests+Ownership.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

extension ScreenShareGateTests {
    // MARK: Ownership around the invocation

    @Test
    func aStartOpensTheShareBeforeTheFeatureIsInvoked() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")
            let share = fixture.share
            let probe = InvocationProbe()

            let result = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("start")
            ) { _ in
                // The feature sends its first frame before it answers `start`.
                probe.record(activeOwner: share.activeOwner())
                share.receiveForCapture(gateFrameEvent(sequence: 1))
                // The early frame is buffered, not yet usable for visual assistance.
                #expect(share.streamingCapture(for: owner) == nil)
                #expect(share.currentFrame(for: owner) == nil)
                probe.record(
                    activeOwner: share.activeOwner(),
                    latestSequence: share.latestFrame(for: owner)?.sequence
                )
                return featureResult(streaming: true)
            }

            #expect(result != nil)
            #expect(probe.ownerAtInvocation == owner)
            #expect(probe.latestSequenceBeforeReturn == 1)
            // A start that streams keeps the share, and the first frame.
            #expect(share.activeOwner() == owner)
            #expect(share.latestFrame(for: owner)?.sequence == 1)
            #expect(share.currentFrame(for: owner)?.frame.sequence == 1)
        }
    }

    @Test
    func aStartThatDoesNotStreamClosesTheShare() async throws {
        try await withIsolatedSupportDirectory {
            let outputs = [
                featureResult(streaming: false).output,
                #"{"ok": true}"#,
                "not json at all",
                "[true]",
                ""
            ]
            for output in outputs {
                let fixture = makeFixture()
                let share = fixture.share
                let owner = fixture.owner("session-1")
                let result = try await fixture.executor.trackingScreenShare(
                    sessionID: "session-1",
                    toolCall: screenCall("start")
                ) { _ in
                    share.receiveForCapture(gateFrameEvent(sequence: 1))
                    #expect(share.currentFrame(for: owner) == nil)
                    return SwiftFeatureInvocationResult(output: output, attachments: [])
                }

                #expect(share.latestFrame(for: owner) == nil)
                #expect(result?.output == output)
                #expect(fixture.share.activeOwner() == nil, "\(output.debugDescription) is not streaming")
            }
        }
    }

    @Test
    func aStartThatFailsClosesTheShare() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let share = fixture.share
            let probe = InvocationProbe()

            await #expect(throws: StopFailure.self) {
                _ = try await fixture.executor.trackingScreenShare(
                    sessionID: "session-1",
                    toolCall: screenCall("start")
                ) { _ in
                    probe.record(activeOwner: share.activeOwner())
                    throw StopFailure()
                }
            }

            #expect(probe.ownerAtInvocation == fixture.owner("session-1"))
            #expect(share.activeOwner() == nil)
        }
    }

    @Test
    func aStartNoFeatureServedClosesTheShare() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()

            let result = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("start")
            ) { _ in
                nil
            }

            #expect(result == nil)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func aStartThatFindsTheShareClosedFailsAndStopsTheCapture() async throws {
        try await withIsolatedSupportDirectory {
            // What closes a share while the feature is starting: the child that
            // died, the end of this capture, the session that ends.
            let closings: [(String, @Sendable (SwiftFeatureScreenShare, Owner) -> Void)] = [
                ("processEnded", { share, _ in share.receive(.processEnded) }),
                ("screen.ended", { share, _ in
                    share.receiveForCapture(.event(FeaturePersistentEvent(
                        event: "screen.ended",
                        attributes: ["reason": "stopped"]
                    )))
                }),
                ("end(owner:)", { share, owner in share.end(owner: owner) })
            ]
            for (name, close) in closings {
                let fixture = makeFixture()
                let share = fixture.share
                let owner = fixture.owner("session-1")

                let error = await #expect(throws: DirectToolError.self) {
                    _ = try await fixture.executor.trackingScreenShare(
                        sessionID: "session-1",
                        toolCall: screenCall("start")
                    ) { _ in
                        close(share, owner)
                        return featureResult(streaming: true)
                    }
                }

                #expect(
                    error?.localizedDescription == DirectToolExecutor.screenShareInterruptedMessage,
                    "\(name) is reported as an interrupted start"
                )
                #expect(share.activeOwner() == nil, "\(name) leaves nothing shared")
                let stopRequested = try await waitForStopRequests(of: fixture.runtime)
                #expect(stopRequested, "\(name) stops the capture the feature started")
            }
        }
    }

    @Test
    func aStartThatKeepsTheShareReturnsTheResultAndStopsNothing() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()

            let result = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("start")
            ) { _ in
                featureResult(streaming: true)
            }

            #expect(result != nil)
            #expect(fixture.share.activeOwner() == fixture.owner("session-1"))
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)
        }
    }

    @Test
    func aSecondStartOfTheOwnerKeepsTheFrameAndTheSequence() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")
            let share = fixture.share

            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("start")
            ) { _ in
                share.receiveForCapture(gateFrameEvent(sequence: 7))
                return featureResult(streaming: true)
            }
            #expect(share.latestFrame(for: owner)?.sequence == 7)

            // The feature does not restart the capture on a second start, so the
            // frame it already sent, and its numbering, stay.
            let second = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("start")
            ) { _ in
                featureResult(streaming: true)
            }

            #expect(second != nil)
            #expect(share.activeOwner() == owner)
            #expect(share.latestFrame(for: owner)?.sequence == 7)
            // A frame older than the one kept is still dropped.
            share.receiveForCapture(gateFrameEvent(sequence: 3))
            #expect(share.latestFrame(for: owner)?.sequence == 7)
            share.receiveForCapture(gateFrameEvent(sequence: 8))
            #expect(share.latestFrame(for: owner)?.sequence == 8)
        }
    }

    @Test
    func aStartNeverInvokesTheFeatureWhenTheShareCannotOpen() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)
            let probe = InvocationProbe()

            await #expect(throws: DirectToolError.self) {
                _ = try await fixture.executor.trackingScreenShare(
                    sessionID: "session-1",
                    toolCall: screenCall("start")
                ) { _ in
                    probe.record(activeOwner: nil)
                    return featureResult(streaming: true)
                }
            }
            await #expect(throws: DirectToolError.self) {
                _ = try await fixture.executor.trackingScreenShare(
                    sessionID: nil,
                    toolCall: screenCall("start")
                ) { _ in
                    probe.record(activeOwner: nil)
                    return featureResult(streaming: true)
                }
            }

            #expect(probe.invocations == 0)
            #expect(fixture.share.activeOwner() == other)
        }
    }

    @Test
    func stopClosesTheShareWhateverTheFeatureDoes() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")

            #expect(fixture.share.begin(owner: owner) != nil)
            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("stop")
            ) { _ in
                featureResult(streaming: false)
            }
            #expect(fixture.share.activeOwner() == nil)

            // Even when the feature does not answer, the frames stop reaching
            // the model.
            #expect(fixture.share.begin(owner: owner) != nil)
            await #expect(throws: StopFailure.self) {
                _ = try await fixture.executor.trackingScreenShare(
                    sessionID: "session-1",
                    toolCall: screenCall("stop")
                ) { _ in
                    throw StopFailure()
                }
            }
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func aStopNeverReachesTheFeatureWhileAnotherOwnerHasTheShare() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)
            let probe = InvocationProbe()

            for sessionID in ["session-1", "session-other", nil] as [String?] {
                // The same session of another executor is another owner too, and
                // a call with no session owns nothing.
                let error = await #expect(throws: DirectToolError.self) {
                    _ = try await fixture.executor.trackingScreenShare(
                        sessionID: sessionID,
                        toolCall: screenCall("stop")
                    ) { _ in
                        probe.record(activeOwner: nil)
                        return featureResult(streaming: false)
                    }
                }
                #expect(error?.localizedDescription == DirectToolExecutor.screenShareStopRefusalMessage)
            }

            #expect(probe.invocations == 0)
            #expect(fixture.share.activeOwner() == other)
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)
        }
    }

    @Test
    func aStatusOfAnotherSessionIsAnsweredByTheHostWithoutTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)
            let probe = InvocationProbe()

            // Another session, the same session of another executor, and a call
            // with no session: none of them receives the frames of the share, and
            // the feature, which has one capture, would say that it is streaming.
            for sessionID in ["session-1", "session-other", nil] as [String?] {
                let result = try await fixture.executor.trackingScreenShare(
                    sessionID: sessionID,
                    toolCall: screenCall("status")
                ) { _ in
                    probe.record(activeOwner: nil)
                    return featureResult(streaming: true)
                }

                let output = try #require(result?.output)
                #expect(DirectToolExecutor.screenShareIsStreaming(in: output) == false)
                #expect(output.contains(DirectToolExecutor.screenShareElsewhereStatusMessage))
                #expect(output.contains("shared by another session"))
                #expect(output.contains("receives no frames"))
            }

            #expect(probe.invocations == 0)
            // The share of the other owner is untouched, and nothing asked the
            // feature to stop it.
            #expect(fixture.share.activeOwner() == other)
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)
        }
    }

    @Test
    func aStatusOfAnotherSessionNeverReachesTheRealFeature() async throws {
        try await withIsolatedSupportDirectory {
            // The real path, from the executor down to the feature runtime: the
            // executable of the feature does not exist, so a call that reached it
            // would register its persistent process before failing.
            let fixture = makeFixture(features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("status"),
                workingDirectory: screenShareWorkspace
            )

            #expect(result.status != .failed)
            #expect(result.output.contains("The screen is shared by another session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == other)

            // The owner of the share, by contrast, does reach the feature.
            let owner = fixture.owner("session-1")
            fixture.share.endAll()
            #expect(fixture.share.begin(owner: owner) != nil)
            let reached = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("status"),
                workingDirectory: screenShareWorkspace
            )
            #expect(!reached.output.contains("The screen is shared by another session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
        }
    }

    @Test
    func aStatusWithNoShareStillReachesTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let probe = InvocationProbe()

            let result = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("status")
            ) { _ in
                probe.record(activeOwner: nil)
                return featureResult(streaming: false)
            }

            #expect(probe.invocations == 1)
            #expect(result?.output == featureResult(streaming: false).output)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func aStopWithNoShareStillReachesTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            // Nothing live host side does not mean nothing captures: the feature
            // is asked, and the owner's own share closes whatever it answers.
            let fixture = makeFixture()
            let probe = InvocationProbe()

            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("stop")
            ) { _ in
                probe.record(activeOwner: nil)
                return featureResult(streaming: false)
            }

            #expect(probe.invocations == 1)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func aStopOfAnotherSessionDoesNotStartOrReachTheRealFeature() async throws {
        try await withIsolatedSupportDirectory {
            // The real path, from the executor down to the feature runtime: the
            // executable of the feature does not exist, so a call that reached it
            // would register its persistent process before failing.
            let fixture = makeFixture(features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            let refused = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("stop"),
                workingDirectory: screenShareWorkspace
            )

            #expect(refused.status == .failed)
            #expect(refused.output.contains("only that session can stop it"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == other)
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)

            // The owner of the share, by contrast, does reach the feature.
            let owner = fixture.owner("session-1")
            fixture.share.endAll()
            #expect(fixture.share.begin(owner: owner) != nil)
            let reached = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("stop"),
                workingDirectory: screenShareWorkspace
            )
            #expect(!reached.output.contains("only that session can stop it"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func statusClosesTheShareOnlyWhenTheFeatureSaysItIsNotStreaming() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")

            for output in [featureResult(streaming: true).output, "not json", #"{"ok": true}"#] {
                #expect(fixture.share.begin(owner: owner) != nil)
                _ = try await fixture.executor.trackingScreenShare(
                    sessionID: "session-1",
                    toolCall: screenCall("status")
                ) { _ in
                    SwiftFeatureInvocationResult(output: output, attachments: [])
                }
                #expect(fixture.share.activeOwner() == owner, "\(output.debugDescription) keeps the share")
            }

            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("status")
            ) { _ in
                featureResult(streaming: false)
            }
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test(arguments: [false, true])
    func normalizedPointerInputRequiresAnImageFromTheSameSession(batch: Bool) async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")
            let share = fixture.share
            let click: [String: Any] = ["action": "click", "coordinate_space": "screen_normalized", "x": 0.5, "y": 0.5]
            let arguments: [String: Any] = batch ? ["action": "batch", "steps": [click]] : click
            let call = DirectAgentToolCall(
                id: UUID().uuidString, name: "macos.run", argumentsObject: arguments,
                argumentsJSON: String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
            )
            func invoke(_ session: String?, expecting id: UUID? = nil) async throws {
                let result = try await fixture.executor.trackingScreenShare(sessionID: session, toolCall: call) { actual in
                    #expect(id != nil && actual == id)
                    return featureResult(streaming: false)
                }
                #expect(result != nil)
            }

            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
            let first = try #require(share.begin(owner: owner))
            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
            share.receiveForCapture(gateFrameEvent(sequence: 1))
            await #expect(throws: DirectToolError.self) { try await invoke(nil) }
            await #expect(throws: DirectToolError.self) { try await invoke("session-2") }
            try await invoke("session-1", expecting: first.id)
            #expect(share.activeCapture() == first)
            share.markImagesUnsupported(owner)
            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
            share.end(owner: owner)
            let next = try #require(share.begin(owner: owner, awaitingStart: true))
            share.receiveForCapture(gateFrameEvent(sequence: 1))
            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
            try #require(share.confirmStart(next))
            try await invoke("session-1", expecting: next.id)
            share.end(owner: owner)
            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
        }
    }

    @Test
    func otherToolsAreInvokedAsTheyAre() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")
            #expect(fixture.share.begin(owner: owner) != nil)
            let probe = InvocationProbe()

            let result = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("start", toolName: "macos.run")
            ) { _ in
                probe.record(activeOwner: nil)
                return featureResult(streaming: false)
            }

            #expect(result != nil)
            #expect(probe.invocations == 1)
            #expect(fixture.share.activeOwner() == owner)
        }
    }
}
