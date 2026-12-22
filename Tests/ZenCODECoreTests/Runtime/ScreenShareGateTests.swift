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

typealias Delivery = SwiftFeatureScreenShare.Delivery

/// What a stand-in for the feature saw when the executor invoked it.
final class InvocationProbe: Sendable {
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

struct ScreenShareGateFixture {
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
func screenFeature() -> SwiftFeatureBundle {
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
func makeFixture(
    delivery: Delivery? = .imageItems,
    features: [SwiftFeatureBundle] = []
) -> ScreenShareGateFixture {
    let runtime = SwiftFeatureRuntime(features: features)
    let executor = DirectToolExecutor(
        swiftFeatureRuntime: runtime,
        subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
    )
    if let delivery {
        runtime.screenShare.declare(delivery, executorID: executor.screenShareOwnerID)
    }
    return ScreenShareGateFixture(executor: executor, runtime: runtime)
}

/// Polls until the host asked the feature to stop the capture at least
/// `count` times: the request is made by a task the release spawns.
func waitForStopRequests(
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

let screenShareWorkspace = FileManager.default.temporaryDirectory
    .appendingPathComponent("screen-share-gate-workspace", isDirectory: true)

func screenCall(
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

func featureResult(streaming: Bool) -> SwiftFeatureInvocationResult {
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

func gateFrameEvent(sequence: UInt64) -> FeaturePersistentProcessEvent {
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

struct StopFailure: Error {}

@Suite
struct ScreenShareGateTests {
    // MARK: No authorization of its own

    @Test
    func macosScreenAsksNoAuthorizationOfItsOwn() async throws {
        try await withIsolatedSupportDirectory {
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
                        workingDirectory: screenShareWorkspace
                    ) == nil,
                    "\(action.debugDescription) builds no request"
                )
                for executor in [refusing, unattended] {
                    let denial = await executor.deniedDestructiveToolOutputIfNeeded(
                        sessionID: "session-1",
                        toolCall: call,
                        workingDirectory: screenShareWorkspace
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
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(delivery: nil, features: [screenFeature()])

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: screenShareWorkspace
            )

            #expect(result.status == .failed)
            #expect(result.output.contains("The selected model cannot receive the shared screen"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func anotherActiveShareRefusesBeforeTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: screenShareWorkspace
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
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(features: [screenFeature()])

            let result = await fixture.executor.execute(
                sessionID: nil,
                toolCall: screenCall("start"),
                workingDirectory: screenShareWorkspace
            )

            #expect(result.status == .failed)
            #expect(result.output.contains("needs a session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func theOwnerOfTheShareIsNotRefusedWhenItRestarts() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(features: [screenFeature()])
            let owner = fixture.owner("session-1")
            #expect(fixture.share.begin(owner: owner) != nil)

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: screenShareWorkspace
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
        try await withIsolatedSupportDirectory {
            // No feature serves the tool: nothing was invoked, so nothing was
            // opened.
            let fixture = makeFixture()

            let result = await fixture.executor.execute(
                sessionID: "session-1",
                toolCall: screenCall("start"),
                workingDirectory: screenShareWorkspace
            )

            #expect(result.status == .failed)
            #expect(fixture.share.activeOwner() == nil)
        }
    }

    @Test
    func aSessionWithoutTheToolIsNotToldAboutSharing() async throws {
        try await withIsolatedSupportDirectory {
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
                        workingDirectory: screenShareWorkspace,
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
                    workingDirectory: screenShareWorkspace,
                    allowedToolNames: nil
                )
            }
            let message = error?.localizedDescription ?? ""
            #expect(message.contains("macos.screen") && !message.lowercased().contains("shar"))

            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeOwner() == other)
        }
    }
}

/// The feature `macos-tools` as a shell script: a real child that logs every
/// request it receives, and answers each one as a `macos.screen` that streams.
struct ScriptedFeature {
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
func withScriptedFeature(
    _ body: (ScriptedFeature, ScreenShareGateFixture) async throws -> Void
) async throws {
    try await withIsolatedSupportDirectory {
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
