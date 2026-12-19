//
//  ScreenShareGateTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The host side of `macos.screen`: the refusals the host decides before the
//  feature is invoked, the order of ownership around the invocation, and the
//  release on stop, on closing the session, and on shutdown of the executor
//  (which also stops the capture). The tool has no authorization of its own.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

private typealias Owner = SwiftFeatureScreenShare.Owner
private typealias Delivery = SwiftFeatureScreenShare.Delivery

/// What a stand-in for the feature saw when the executor invoked it.
private final class InvocationProbe: Sendable {
    private let state = Mutex<(invocations: Int, activeOwner: Owner?, latestSequence: UInt64?)>(
        (0, nil, nil)
    )

    var invocations: Int { state.withLock { $0.invocations } }
    /// The owner of the share at the moment of the (last) invocation.
    var ownerAtInvocation: Owner? { state.withLock { $0.activeOwner } }
    /// The sequence of the frame the share kept before the invocation returned.
    var latestSequenceBeforeReturn: UInt64? { state.withLock { $0.latestSequence } }

    func record(activeOwner: Owner?, latestSequence: UInt64? = nil) {
        state.withLock {
            $0.invocations += 1
            $0.activeOwner = activeOwner
            $0.latestSequence = latestSequence
        }
    }
}

private struct Fixture {
    let executor: DirectToolExecutor
    let runtime: SwiftFeatureRuntime

    var share: SwiftFeatureScreenShare { runtime.screenShare }

    func owner(_ sessionID: String) -> Owner {
        Owner(executorID: executor.screenShareOwnerID, sessionID: sessionID)
    }

    /// A second executor of the same runtime, as the backend that replaces this
    /// one after a change of model or of agent.
    func sibling(delivery: Delivery? = .imageItems) -> DirectToolExecutor {
        let sibling = DirectToolExecutor(
            swiftFeatureRuntime: runtime,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        if let delivery {
            runtime.screenShare.declare(delivery, executorID: sibling.screenShareOwnerID)
        }
        return sibling
    }
}

/// The feature that serves `macos.screen`, with an executable that does not
/// exist: a call that reaches it registers its persistent process before the
/// start fails, so `persistentProcessesByFeatureID` tells whether the feature
/// was reached.
private func screenFeature() -> SwiftFeatureBundle {
    let missing = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-share-gate-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(SwiftFeatureScreenShare.sourceFeatureID)
    return SwiftFeatureBundle(
        id: SwiftFeatureScreenShare.sourceFeatureID,
        executableURL: missing,
        tools: [],
        toolNamePrefixes: ["macos."],
        supportsPersistentSession: true
    )
}

/// A fixture whose runtime loads `features` (none by default); `delivery` is
/// what the executor declares for its model (`nil`: nothing, so `.unsupported`).
private func makeFixture(
    delivery: Delivery? = .imageItems,
    features: [SwiftFeatureBundle] = []
) -> Fixture {
    let runtime = SwiftFeatureRuntime(features: features)
    let executor = DirectToolExecutor(
        swiftFeatureRuntime: runtime,
        subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
    )
    if let delivery {
        runtime.screenShare.declare(delivery, executorID: executor.screenShareOwnerID)
    }
    return Fixture(executor: executor, runtime: runtime)
}

/// Polls until the host asked the feature to stop the capture at least
/// `count` times: the request is made by a task the release spawns.
private func waitForStopRequests(
    of runtime: SwiftFeatureRuntime,
    atLeast count: Int = 1
) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while runtime.screenCaptureStopRequestCount < count {
        guard ContinuousClock.now < deadline else {
            return false
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// Runs `body` with the support directory scoped to a new UUID-named one, so
/// nothing reads or writes the real `~/.zencode`.
private func isolated<T>(_ body: () async throws -> T) async throws -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-share-gate-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try await AppStorageDirectory.withSupportDirectoryURL(root) {
        try await body()
    }
}

private let workingDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("screen-share-gate-workspace", isDirectory: true)

private func screenCall(
    _ action: String?,
    toolName: String = "macos.screen"
) -> DirectAgentToolCall {
    var arguments: [String: Any] = [:]
    if let action {
        arguments["action"] = action
    }
    // The JSON a feature that receives the call reads, as the model wrote it.
    let json = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]))
        .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    return DirectAgentToolCall(
        id: "call-\(UUID().uuidString)",
        name: toolName,
        argumentsObject: arguments,
        argumentsJSON: json
    )
}

private func featureResult(streaming: Bool) -> SwiftFeatureInvocationResult {
    SwiftFeatureInvocationResult(
        output: """
        {
          "action" : "start",
          "ok" : true,
          "streaming" : \(streaming),
          "summary" : "Sharing the main display with the model."
        }
        """,
        attachments: []
    )
}

private func frameEvent(sequence: UInt64) -> FeaturePersistentProcessEvent {
    .event(FeaturePersistentEvent(
        event: "screen.frame",
        attributes: [
            "sequence": String(sequence),
            "width": "1280",
            "height": "720",
            "capturedAt": "2001-01-01T00:00:00Z",
            "contentType": "image/jpeg"
        ],
        data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9])
    ))
}

private struct StopFailure: Error {}

@Suite
struct ScreenShareGateTests {
    // MARK: No authorization of its own

    @Test
    func macosScreenAsksNoAuthorizationOfItsOwn() async throws {
        try await isolated {
            #expect(!DirectToolExecutor.destructiveGatedToolNames.contains("macos.screen"))

            // With a handler that would refuse everything, and with none: the
            // gate has nothing to say about any action of the tool.
            let refusing = DirectToolExecutor(
                authorizationHandler: { _ in false },
                swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
                subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
            )
            let unattended = makeFixture().executor
            for action in ["start", " START ", "status", "stop", "pause", ""] {
                let call = screenCall(action)
                #expect(
                    DirectToolExecutor.destructiveAuthorizationRequest(
                        sessionID: "session-1",
                        toolCall: call,
                        workingDirectory: workingDirectory
                    ) == nil,
                    "\(action.debugDescription) builds no request"
                )
                for executor in [refusing, unattended] {
                    let denial = await executor.deniedDestructiveToolOutputIfNeeded(
                        sessionID: "session-1",
                        toolCall: call,
                        workingDirectory: workingDirectory
                    )
                    #expect(denial == nil, "\(action.debugDescription) is never denied by the host")
                }
            }
        }
    }

    // MARK: Refusals the host decides

    @Test
    func theStartRefusalRules() {
        let executorID = UUID()
        let own = Owner(executorID: executorID, sessionID: "session-1")
        let otherSession = Owner(executorID: executorID, sessionID: "session-2")
        let otherExecutor = Owner(executorID: UUID(), sessionID: "session-1")

        func refusal(
            sessionID: String? = "session-1",
            delivery: Delivery = .imageItems,
            activeOwner: Owner? = nil
        ) -> DirectToolExecutor.ScreenShareStartRefusal? {
            DirectToolExecutor.screenShareStartRefusal(
                sessionID: sessionID,
                executorID: executorID,
                delivery: delivery,
                activeOwner: activeOwner
            )
        }

        // A model that takes no frames is refused first.
        #expect(refusal(delivery: .unsupported) == .unsupportedModel)
        #expect(refusal(sessionID: nil, delivery: .unsupported) == .unsupportedModel)
        #expect(refusal(delivery: .unsupported, activeOwner: otherSession) == .unsupportedModel)

        for delivery in [Delivery.videoStream, .imageItems, .imagePerRequest] {
            #expect(refusal(delivery: delivery) == nil)
            // The share of the same owner is restarted, not refused.
            #expect(refusal(delivery: delivery, activeOwner: own) == nil)
            #expect(refusal(delivery: delivery, activeOwner: otherSession) == .anotherShareActive)
            #expect(refusal(delivery: delivery, activeOwner: otherExecutor) == .anotherShareActive)
        }

        // A call with no session has nothing to own the share.
        #expect(refusal(sessionID: nil) == .noSession)
        #expect(refusal(sessionID: "") == .noSession)
        #expect(refusal(sessionID: "  \n") == .noSession)
    }

    @Test
    func theRefusalMessagesSayWhy() {
        let unsupported = DirectToolExecutor.ScreenShareStartRefusal.unsupportedModel.message
        #expect(unsupported.hasPrefix("The selected model cannot receive the shared screen"))
        #expect(unsupported.contains("nothing was shared"))
        #expect(DirectToolExecutor.ScreenShareStartRefusal.anotherShareActive.message
            .contains("already shared with another session"))
        #expect(DirectToolExecutor.ScreenShareStartRefusal.noSession.message.contains("session"))
    }

    @Test
    func aModelThatTakesNoFramesRefusesBeforeTheFeature() async throws {
        try await isolated {
            let fixture = makeFixture(delivery: nil, features: [screenFeature()])

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: workingDirectory
            )

            #expect(result.status == .failed)
            #expect(result.output.contains("The selected model cannot receive the shared screen"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func anotherActiveShareRefusesBeforeTheFeature() async throws {
        try await isolated {
            let fixture = makeFixture(features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: workingDirectory
            )

            #expect(result.status == .failed)
            #expect(result.output.contains("already shared with another session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            // The share of the other owner is untouched.
            #expect(fixture.share.activeOwner() == other)
        }
    }

    @Test
    func aCallWithNoSessionRefusesBeforeTheFeature() async throws {
        try await isolated {
            let fixture = makeFixture(features: [screenFeature()])

            let result = await fixture.executor.execute(
                sessionID: nil,
                toolCall: screenCall("start"),
                workingDirectory: workingDirectory
            )

            #expect(result.status == .failed)
            #expect(result.output.contains("needs a session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func theOwnerOfTheShareIsNotRefusedWhenItRestarts() async throws {
        try await isolated {
            let fixture = makeFixture(features: [screenFeature()])
            let owner = fixture.owner("session-1")
            #expect(fixture.share.begin(owner: owner) != nil)

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: workingDirectory
            )

            // Not refused as busy: the call reaches the feature, whose
            // executable does not exist, so it fails there.
            #expect(result.status == .failed)
            #expect(!result.output.contains("already shared with another session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
        }
    }

    @Test
    func theShareOpensOnlyWhereTheFeatureIsInvoked() async throws {
        try await isolated {
            // No feature serves the tool: nothing was invoked, so nothing was
            // opened.
            let fixture = makeFixture()

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: workingDirectory
            )

            #expect(result.status == .failed)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func aSessionWithoutTheToolIsNotToldAboutSharing() async throws {
        try await isolated {
            // The model of the executor takes no frames, and a share of another
            // owner is live: every refusal of the host is there to be given.
            let fixture = makeFixture(delivery: nil, features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            // The session has the tool for one allowlist and not for the other.
            for (sessionID, allowedToolNames, hasTheTool) in [
                ("session-1", Set(["local.read"]), false),
                (nil, Set(["local.read"]), false),
                ("session-1", Set<String>(), false),
                ("session-1", Set(["macos."]), true)
            ] as [(String?, Set<String>, Bool)] {
                let error = await #expect(throws: DirectToolError.self) {
                    _ = try await fixture.executor.executeThrowingResult(
                        sessionID: sessionID,
                        toolCall: screenCall("start"),
                        workingDirectory: workingDirectory,
                        allowedToolNames: allowedToolNames
                    )
                }
                let message = error?.localizedDescription ?? ""
                if hasTheTool {
                    #expect(message.contains("cannot receive the shared screen"))
                } else {
                    #expect(
                        message.contains("macos.screen") && !message.lowercased().contains("shar"),
                        "\(message.debugDescription) is the ordinary answer of a missing tool"
                    )
                }
            }

            // Nor does a runtime that has no feature at all say anything about it.
            let bare = makeFixture(delivery: nil)
            let error = await #expect(throws: DirectToolError.self) {
                _ = try await bare.executor.executeThrowingResult(
                    sessionID: nil,
                    toolCall: screenCall("start"),
                    workingDirectory: workingDirectory,
                    allowedToolNames: nil
                )
            }
            let message = error?.localizedDescription ?? ""
            #expect(message.contains("macos.screen") && !message.lowercased().contains("shar"))

            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == other)
        }
    }

    // MARK: Ownership around the invocation

    @Test
    func aStartOpensTheShareBeforeTheFeatureIsInvoked() async throws {
        try await isolated {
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
                share.receiveForCapture(frameEvent(sequence: 1))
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
        try await isolated {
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
                    share.receiveForCapture(frameEvent(sequence: 1))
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
        try await isolated {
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
        try await isolated {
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
        try await isolated {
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
        try await isolated {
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
        try await isolated {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")
            let share = fixture.share

            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: screenCall("start")
            ) { _ in
                share.receiveForCapture(frameEvent(sequence: 7))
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
            share.receiveForCapture(frameEvent(sequence: 3))
            #expect(share.latestFrame(for: owner)?.sequence == 7)
            share.receiveForCapture(frameEvent(sequence: 8))
            #expect(share.latestFrame(for: owner)?.sequence == 8)
        }
    }

    @Test
    func aStartNeverInvokesTheFeatureWhenTheShareCannotOpen() async throws {
        try await isolated {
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
        try await isolated {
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
        try await isolated {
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
        try await isolated {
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
        try await isolated {
            // The real path, from the executor down to the feature runtime: the
            // executable of the feature does not exist, so a call that reached it
            // would register its persistent process before failing.
            let fixture = makeFixture(features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("status"),
                workingDirectory: workingDirectory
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
                workingDirectory: workingDirectory
            )
            #expect(!reached.output.contains("The screen is shared by another session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
        }
    }

    @Test
    func aStatusWithNoShareStillReachesTheFeature() async throws {
        try await isolated {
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
        try await isolated {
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
        try await isolated {
            // The real path, from the executor down to the feature runtime: the
            // executable of the feature does not exist, so a call that reached it
            // would register its persistent process before failing.
            let fixture = makeFixture(features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            let refused = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("stop"),
                workingDirectory: workingDirectory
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
                workingDirectory: workingDirectory
            )
            #expect(!reached.output.contains("only that session can stop it"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func statusClosesTheShareOnlyWhenTheFeatureSaysItIsNotStreaming() async throws {
        try await isolated {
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
        try await isolated {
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
            share.receiveForCapture(frameEvent(sequence: 1))
            await #expect(throws: DirectToolError.self) { try await invoke(nil) }
            await #expect(throws: DirectToolError.self) { try await invoke("session-2") }
            try await invoke("session-1", expecting: first.id)
            #expect(share.activeCapture() == first)
            share.markImagesUnsupported(owner)
            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
            share.end(owner: owner)
            let next = try #require(share.begin(owner: owner, awaitingStart: true))
            share.receiveForCapture(frameEvent(sequence: 1))
            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
            try #require(share.confirmStart(next))
            try await invoke("session-1", expecting: next.id)
            share.end(owner: owner)
            await #expect(throws: DirectToolError.self) { try await invoke("session-1") }
        }
    }

    @Test
    func otherToolsAreInvokedAsTheyAre() async throws {
        try await isolated {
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

    // MARK: Release

    @Test
    func closingTheSessionReleasesItsShare() async throws {
        try await isolated {
            let fixture = makeFixture()
            let owned = fixture.owner("session-1")
            #expect(fixture.share.begin(owner: owned) != nil)

            // Another session of the same executor, and another executor: the
            // share is not theirs to close.
            await fixture.executor.removeToolProviders(sessionID: "session-2")
            #expect(fixture.share.activeOwner() == owned)
            let sibling = fixture.sibling()
            await sibling.removeToolProviders(sessionID: "session-1")
            #expect(fixture.share.activeOwner() == owned)

            // Nothing of what was not the owner's asked the feature to stop.
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)

            await fixture.executor.removeToolProviders(sessionID: "session-1")
            #expect(fixture.share.activeOwner() == nil)
            let stopRequested = try await waitForStopRequests(of: fixture.runtime)
            #expect(stopRequested)
            // The model of the executor is still there for the next share.
            #expect(fixture.share.delivery(executorID: fixture.executor.screenShareOwnerID) == .imageItems)
        }
    }

    @Test
    func shuttingTheExecutorDownReleasesAndForgetsIt() async throws {
        try await isolated {
            let fixture = makeFixture()
            let executorID = fixture.executor.screenShareOwnerID
            #expect(fixture.share.begin(owner: fixture.owner("session-1")) != nil)
            fixture.share.markImagesUnsupported(fixture.owner("session-1"))

            await fixture.executor.shutdown()

            #expect(fixture.share.activeOwner() == nil)
            #expect(fixture.share.delivery(executorID: executorID) == .unsupported)
            #expect(!fixture.share.imagesUnsupported(fixture.owner("session-1")))
        }
    }

    @Test
    func shuttingTheExecutorDownStopsTheCapture() async throws {
        try await isolated {
            // The host asks the feature to stop when the executor shuts down with
            // a live share: a change of model or of agent would otherwise leave
            // the screen captured for the rest of the five minutes.
            let fixture = makeFixture()
            #expect(fixture.share.begin(owner: fixture.owner("session-1")) != nil)
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)

            await fixture.executor.shutdown()

            let stopRequested = try await waitForStopRequests(of: fixture.runtime)
            #expect(stopRequested)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func shuttingDownWithNoShareOrAnotherExecutorsAsksNothing() async throws {
        try await isolated {
            let fixture = makeFixture()
            let sibling = fixture.sibling()
            let siblingOwner = Owner(executorID: sibling.screenShareOwnerID, sessionID: "session-1")

            // No share at all, then a share of another executor, which is not this
            // one's to stop.
            await fixture.executor.shutdown()
            #expect(fixture.share.begin(owner: siblingOwner) != nil)
            await fixture.executor.shutdown()

            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)
            #expect(fixture.share.activeOwner() == siblingOwner)
        }
    }

    @Test
    func shuttingDownDoesNotCloseTheShareOfAnotherExecutor() async throws {
        try await isolated {
            let fixture = makeFixture()
            let sibling = fixture.sibling()
            let siblingOwner = Owner(executorID: sibling.screenShareOwnerID, sessionID: "session-1")
            #expect(fixture.share.begin(owner: siblingOwner) != nil)

            await fixture.executor.shutdown()

            #expect(fixture.share.activeOwner() == siblingOwner)
            #expect(fixture.share.delivery(executorID: sibling.screenShareOwnerID) == .imageItems)
        }
    }

    @Test
    func aBackendThatReplacesAnotherCanShareOnceTheOldOneShutDown() async throws {
        try await isolated {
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
                activeOwner: fixture.share.activeOwner()
            )
            #expect(beforeShutdown == .anotherShareActive)

            await fixture.executor.shutdown()

            let afterShutdown = DirectToolExecutor.screenShareStartRefusal(
                sessionID: "session-1",
                executorID: replacement.screenShareOwnerID,
                delivery: fixture.share.delivery(executorID: replacement.screenShareOwnerID),
                activeOwner: fixture.share.activeOwner()
            )
            #expect(afterShutdown == nil)
        }
    }

    // MARK: The feature process

    @Test
    func stoppingTheCaptureNeverStartsTheFeature() async throws {
        try await isolated {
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
            await fixture.runtime.stopScreenCaptureIfRunning(UUID())
            await fixture.executor.shutdown()

            // The runtime is an actor: it answers after the stop it was asked has
            // gone through its checks, and none of them registered a process.
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == nil)
        }
    }
}

/// The feature `macos-tools` as a shell script: a real child that logs every
/// request it receives, and answers each one as a `macos.screen` that streams.
private struct ScriptedFeature {
    let root: URL
    let executable: URL

    /// Same model as `FeaturePersistentProcessLifecycleTests.makeFixture`: a
    /// `#!/bin/sh` loop that reads one framed request per line. Unlike that one
    /// it appends each line to `requests.log` before it answers. The script is
    /// the versioned, executable `Fixtures/screen-feature-requests.sh`, and the
    /// test never writes an executable it is about to run: a sibling test forking
    /// at that moment fails the exec with "Text file busy" on Linux
    /// (`CONTRIBUTING.md`). The folder of the test only links the script under
    /// the feature's name, so `$0` is that link and the log lands in the folder.
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "screen-share-feature-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        executable = root.appendingPathComponent(SwiftFeatureScreenShare.sourceFeatureID)
        try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: Self.script)
    }

    /// `Tests/ZenCODECoreTests/Fixtures/screen-feature-requests.sh`, found from
    /// this file, whatever the working directory of the test run is.
    private static let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/screen-feature-requests.sh")

    var bundle: SwiftFeatureBundle {
        SwiftFeatureBundle(
            id: SwiftFeatureScreenShare.sourceFeatureID,
            executableURL: executable,
            tools: [],
            toolNamePrefixes: ["macos."],
            supportsPersistentSession: true
        )
    }

    /// Requests in arrival order. Ignore a last line still being written.
    func requests() -> [FeaturePersistentRequest] {
        let log = root.appendingPathComponent("requests.log")
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            try? JSONDecoder().decode(FeaturePersistentRequest.self, from: Data($0.utf8))
        }
    }

    func screenActions() -> [String] {
        requests().compactMap { request in
            guard request.operation == .invoke,
                request.toolName == DirectToolExecutor.screenShareToolName,
                let input = request.inputData,
                let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any]
            else {
                return nil
            }
            return object["action"] as? String
        }
    }
}

/// Runs `body` with a runtime whose `macos-tools` is a shell script, and shuts
/// the runtime down, which ends the child, whatever `body` does.
private func withScriptedFeature(
    _ body: (ScriptedFeature, Fixture) async throws -> Void
) async throws {
    try await isolated {
        let feature = try ScriptedFeature()
        defer { try? FileManager.default.removeItem(at: feature.root) }
        let fixture = makeFixture(features: [feature.bundle])
        do {
            try await body(feature, fixture)
        } catch {
            await fixture.runtime.shutdown()
            throw error
        }
        await fixture.runtime.shutdown()
    }
}

/// Polls until `condition` holds; a timeout only bounds a failure.
private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            return false
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    return true
}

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

            let arrived = try await waitUntil { feature.screenActions().count >= 2 }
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

            let arrived = try await waitUntil { feature.screenActions().count >= 2 }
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
