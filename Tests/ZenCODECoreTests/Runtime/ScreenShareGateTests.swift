//
//  ScreenShareGateTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The host side of a tool that shares the screen, here one of a made-up feature:
//  the refusals the host decides before the feature is invoked, the order of ownership around the invocation, and the
//  release on stop, on closing the session, and on shutdown of the executor
//  (which also stops the capture). The tool has no authorization of its own.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
import ToolCore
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

    /// Runs `toolCall` for `sessionID` in `workingDirectory`.
    func execute(
        _ toolCall: DirectAgentToolCall,
        sessionID: String? = "session-1",
        in workingDirectory: URL = screenShareWorkspace
    ) async -> DirectAgentToolResult {
        await executor.execute(sessionID: sessionID, toolCall: toolCall, workingDirectory: workingDirectory)
    }

    /// Like ``execute(_:sessionID:in:)``, for the calls that reach a real child.
    /// `execute` makes the evidence of every file change of the process uncertain
    /// while a feature runs (`OperationMutationUncertainty`): a child lasts long
    /// enough to disturb the suites that check that evidence next to this one.
    func dispatch(
        _ toolCall: DirectAgentToolCall,
        in workingDirectory: URL
    ) async -> DirectAgentToolResult {
        do {
            let output = try await executor.executeThrowingResult(
                sessionID: "session-1",
                toolCall: toolCall,
                workingDirectory: workingDirectory,
                allowedToolNames: nil
            ).output
            return DirectAgentToolResult(output: output, summary: output)
        } catch {
            let output = error.localizedDescription
            return DirectAgentToolResult(output: output, summary: output, status: .failed)
        }
    }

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

/// The sample feature, with an executable that does not exist: a call that reaches it registers its persistent process before the
/// start fails, so `persistentProcessesByFeatureID` tells whether the feature
/// was reached.
func screenFeature(
    id: String = SampleScreen.featureID,
    toolName: String = SampleScreen.toolName,
    contract: ToolHostContract? = SampleScreen.contract,
    manifestHost: SwiftFeatureHostDeclaration? = nil
) -> SwiftFeatureBundle {
    let missing = FileManager.default.temporaryDirectory
        .appendingPathComponent("screen-share-gate-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(id)
    return SwiftFeatureBundle(
        id: id,
        executableURL: missing,
        tools: [ToolDescriptor(
            name: toolName, description: "Shares the screen.", inputSchema: "{}", hostContract: contract
        )],
        toolNamePrefixes: [String(toolName.prefix { $0 != "." }) + "."],
        supportsPersistentSession: true,
        manifestHost: manifestHost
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
    toolName: String = SampleScreen.toolName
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
    func aToolThatSharesTheScreenAsksNoAuthorizationOfItsOwn() async throws {
        try await withIsolatedSupportDirectory {
            // With a handler that would refuse everything, and with none: the
            // gate has nothing to say about any action of the tool.
            let refusing = DirectToolExecutor(
                authorizationHandler: { _ in false },
                swiftFeatureRuntime: SwiftFeatureRuntime(features: [screenFeature()]),
                subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
            )
            let unattended = makeFixture(features: [screenFeature()]).executor
            await refusing.swiftFeatureRuntime.screenShare.declare(.imageItems, executorID: refusing.screenShareOwnerID)
            for action in ["start", " START ", "status", "stop", "pause", ""] {
                for executor in [refusing, unattended] {
                    // It throws when the user refuses.
                    let gate = try await executor.passConsentGate(
                        sessionID: "session-1",
                        toolCall: screenCall(action),
                        workingDirectory: screenShareWorkspace,
                        directlyAllowed: true,
                        featureAllowed: true,
                        readOnlyGrant: false
                    )
                    #expect(gate.declaration != nil)
                    #expect(gate.hostGatedToolName == nil, "\(action.debugDescription) is not gated by the host")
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
            activeOwner: Owner? = nil,
            activeSource: SwiftFeatureScreenShare.Source = SampleScreen.source
        ) -> DirectToolExecutor.ScreenShareStartRefusal? {
            DirectToolExecutor.screenShareStartRefusal(
                sessionID: sessionID,
                executorID: executorID,
                delivery: delivery,
                source: SampleScreen.source,
                active: activeOwner.map { SwiftFeatureScreenShare.Capture(owner: $0, source: activeSource) }
            )
        }

        // A model that takes no frames is refused first, with what the feature
        // suggests instead.
        let unsupported = DirectToolExecutor.ScreenShareStartRefusal.unsupportedModel(
            hint: SampleScreen.contract.liveFrames?.unsupportedModelHint
        )
        #expect(refusal(delivery: .unsupported) == unsupported)
        #expect(refusal(sessionID: nil, delivery: .unsupported) == unsupported)
        #expect(refusal(delivery: .unsupported, activeOwner: otherSession) == unsupported)

        for delivery in [Delivery.videoStream, .imageItems, .imagePerRequest] {
            #expect(refusal(delivery: delivery) == nil)
            // The share of the same owner is restarted, not refused.
            #expect(refusal(delivery: delivery, activeOwner: own) == nil)
            #expect(refusal(delivery: delivery, activeOwner: otherSession) == .anotherShareActive)
            #expect(refusal(delivery: delivery, activeOwner: otherExecutor) == .anotherShareActive)
            // The owner has one share, whatever tool opened it: another tool, of
            // the same feature or of another one, does not restart it.
            for (featureID, toolName) in [
                (SampleScreen.featureID, "sample.camera"), ("other-screen", SampleScreen.toolName)
            ] {
                let other = SampleScreen.source(featureID: featureID, toolName: toolName)
                #expect(refusal(delivery: delivery, activeOwner: own, activeSource: other)
                    == .anotherToolActive(toolName: toolName))
                #expect(refusal(delivery: delivery, activeOwner: otherSession, activeSource: other)
                    == .anotherShareActive)
            }
        }

        // A call with no session has nothing to own the share.
        #expect(refusal(sessionID: nil) == .noSession)
        #expect(refusal(sessionID: "") == .noSession)
        #expect(refusal(sessionID: "  \n") == .noSession)
    }

    @Test
    func theRefusalMessagesSayWhy() {
        let unsupported = DirectToolExecutor.ScreenShareStartRefusal.unsupportedModel(hint: nil).message
        #expect(unsupported.hasPrefix("The selected model cannot receive the shared screen"))
        #expect(unsupported.contains("nothing was shared"))
        #expect(DirectToolExecutor.ScreenShareStartRefusal.anotherShareActive.message
            .contains("already shared with another session"))
        #expect(DirectToolExecutor.ScreenShareStartRefusal.noSession.message.contains("session"))
        #expect(DirectToolExecutor.ScreenShareStartRefusal.anotherToolActive(toolName: "sample.camera").message
            .contains("already shares the screen through sample.camera"))
    }

    @Test
    func aModelThatTakesNoFramesRefusesBeforeTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(delivery: nil, features: [screenFeature()])

            let result = await fixture.execute(screenCall("start"))

            #expect(result.status == .failed)
            #expect(result.output.contains("The selected model cannot receive the shared screen"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeCapture()?.owner == nil)
        }
    }

    @Test
    func anotherActiveShareRefusesBeforeTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(features: [screenFeature()])
            let other = Owner(executorID: UUID(), sessionID: "session-other")
            #expect(fixture.share.begin(owner: other) != nil)

            let result = await fixture.execute(screenCall("start"))

            #expect(result.status == .failed)
            #expect(result.output.contains("already shared with another session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            // The share of the other owner is untouched.
            #expect(fixture.share.activeCapture()?.owner == other)
        }
    }

    @Test
    func aCallWithNoSessionRefusesBeforeTheFeature() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(features: [screenFeature()])

            let result = await fixture.execute(screenCall("start"), sessionID: nil)

            #expect(result.status == .failed)
            #expect(result.output.contains("needs a session"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeCapture()?.owner == nil)
        }
    }

    @Test
    func theOwnerOfTheShareIsNotRefusedWhenItRestarts() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(features: [screenFeature()])
            let owner = fixture.owner("session-1")
            #expect(fixture.share.begin(owner: owner) != nil)

            let result = await fixture.execute(screenCall("start"))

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

            let result = await fixture.execute(screenCall("start"))

            #expect(result.status == .failed)
            #expect(fixture.share.activeCapture()?.owner == nil)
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
                ("session-1", Set(["sample."]), true)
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
                        message.contains("sample.screen") && !message.lowercased().contains("shar"),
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
            #expect(message.contains("sample.screen") && !message.lowercased().contains("shar"))

            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeCapture()?.owner == other)
        }
    }
}

/// The sample feature as a shell script: a real child that lists its tools with
/// their contracts, logs every request it receives, sends a frame when it is
/// asked to start and the host takes its events, and answers that it streams.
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
        executable = root.appendingPathComponent(SampleScreen.featureID)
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
            id: SampleScreen.featureID,
            executableURL: executable,
            tools: [],
            toolNamePrefixes: ["sample."],
            discoversToolsAtRuntime: true,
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

    /// The requests that ran a tool.
    func invocations() -> [FeaturePersistentRequest] {
        requests().filter { $0.operation == .invoke }
    }

    func screenActions() -> [String] {
        invocations().compactMap { request in
            guard request.toolName == SampleScreen.toolName,
                let input = request.inputData,
                let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any]
            else {
                return nil
            }
            return object["action"] as? String
        }
    }
}

/// Runs `body` with a runtime whose only feature is the shell script, and shuts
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
