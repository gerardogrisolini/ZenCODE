//
//  ScreenShareGateTests+Sources.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

extension ScreenShareGateTests {
    // MARK: Two features that share the screen

    /// The open share belongs to the feature that serves it: the same call of
    /// another feature neither uses it nor closes it.
    @Test
    func theShareIsNotThatOfAnotherFeatureOfTheSameSession() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let share = fixture.share
            let capture = try #require(share.begin(owner: fixture.owner("session-1")))
            share.receiveForCapture(gateFrameEvent(sequence: 1))
            let probe = InvocationProbe()
            func call(
                _ toolCall: DirectAgentToolCall, use: FeatureLiveFrameUse? = nil
            ) async throws -> SwiftFeatureInvocationResult? {
                try await fixture.executor.trackingScreenShare(
                    sessionID: "session-1",
                    toolCall: toolCall,
                    gate: SampleScreen.gate(for: toolCall, featureID: "other-screen", use: use)
                ) { id in
                    #expect(id == nil)
                    probe.record(activeOwner: share.activeCapture()?.owner)
                    return featureResult(streaming: false)
                }
            }

            let start = await #expect(throws: DirectToolError.self) { try await call(screenCall("start")) }
            #expect(start?.localizedDescription.contains("already shares the screen through sample.screen") == true)
            let pointer = await #expect(throws: DirectToolError.self) {
                try await call(
                    screenCall("click", toolName: SampleScreen.controlToolName),
                    use: FeatureLiveFrameUse(requiresActiveCapture: true, mayChangeFrames: true)
                )
            }
            #expect(pointer?.localizedDescription == DirectToolExecutor.screenShareRequiredMessage)
            #expect(probe.invocations == 0)

            // Its own answers say nothing about the share of the other one.
            _ = try await call(screenCall("status"))
            _ = try await call(screenCall("stop"))
            #expect(probe.invocations == 2)
            #expect(share.activeCapture() == capture)
            #expect(fixture.runtime.screenCaptureStopRequestCount == 0)
        }
    }

    /// The action of any feature may change what the shared screen shows.
    @Test
    func anActionOfAnotherFeatureMarksTheShare() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture()
            let owner = fixture.owner("session-1")
            _ = try #require(fixture.share.begin(owner: owner))
            let click = screenCall("click", toolName: "other.click")

            _ = try await fixture.executor.trackingScreenShare(
                sessionID: "session-1",
                toolCall: click,
                gate: SampleScreen.gate(
                    for: click, featureID: "other",
                    use: FeatureLiveFrameUse(requiresActiveCapture: false, mayChangeFrames: true)
                )
            ) { _ in featureResult(streaming: false) }

            #expect(fixture.share.frameChangingCallMarker(for: owner)?.toolName == "other.click")
        }
    }

    @Test
    func aSecondSourceIsRefusedBeforeItsFeature() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(features: [
                screenFeature(), screenFeature(id: "other-screen", toolName: "other.share")
            ])
            let owner = fixture.owner("session-1")
            #expect(fixture.share.begin(owner: owner) != nil)

            let result = await fixture.execute(screenCall("start", toolName: "other.share"))

            #expect(result.status == .failed)
            #expect(result.output.contains("already shares the screen through sample.screen"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
            #expect(fixture.share.activeCapture()?.owner == owner)

            // With nothing shared, the second one opens its own.
            fixture.share.endAll()
            _ = await fixture.execute(screenCall("start", toolName: "other.share"))
            #expect(await Array(fixture.runtime.persistentProcessesByFeatureID.keys) == ["other-screen"])
        }
    }

    // MARK: A feature built before the contract

    /// The catalog knows that the tool shares the screen, the installed feature
    /// does not say how: the user is told what to update, and nothing runs.
    @Test
    func aSourceWithoutAContractAsksToBeUpdated() async throws {
        try await withIsolatedSupportDirectory {
            let host = SwiftFeatureHostDeclaration(liveFrameTools: [SampleScreen.toolName])
            for contract in [nil, ToolHostContract(requiresPreflight: true)] {
                let fixture = makeFixture(features: [screenFeature(contract: contract, manifestHost: host)])
                for action in ["start", " START "] {
                    let result = await fixture.execute(screenCall(action))
                    #expect(result.status == .failed)
                    #expect(result.output.contains("Nothing was shared: the installed feature 'sample-screen'"))
                    #expect(result.output.contains("Update it with `zen --setup`"))
                }
                #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
                #expect(fixture.share.activeCapture()?.owner == nil)

                // The other actions have nothing to refuse.
                _ = await fixture.execute(screenCall("status"))
                #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
            }
        }
    }

    /// No update makes a model take images: the refusal says so at once.
    @Test
    func aSourceWithoutAContractIsNotToBeUpdatedForAModelWithoutImages() async throws {
        try await withIsolatedSupportDirectory {
            let host = SwiftFeatureHostDeclaration(liveFrameTools: [SampleScreen.toolName])
            let fixture = makeFixture(
                delivery: .unsupported, features: [screenFeature(contract: nil, manifestHost: host)]
            )

            let result = await fixture.execute(screenCall("start"))

            #expect(result.status == .failed)
            #expect(result.output.contains("The selected model cannot receive the shared screen"))
            #expect(!result.output.contains("zen --setup"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.isEmpty)
        }
    }

    /// An update cannot help when the tools of the feature could not be read: the
    /// feature may declare how it shares the screen.
    @Test
    func aSourceWhoseToolsCannotBeReadAsksToTryAgain() async throws {
        try await withIsolatedSupportDirectory {
            let missing = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("missing")
            let fixture = makeFixture(features: [SwiftFeatureBundle(
                id: SampleScreen.featureID, executableURL: missing, tools: [],
                toolNamePrefixes: ["sample."], discoversToolsAtRuntime: true,
                manifestHost: SwiftFeatureHostDeclaration(liveFrameTools: [SampleScreen.toolName])
            )])

            let result = await fixture.execute(screenCall("start"))

            #expect(result.status == .failed)
            #expect(result.output.contains("could not read the tools of the installed feature 'sample-screen'"))
            #expect(result.output.contains("Try again"))
            #expect(!result.output.contains("zen --setup"))
            #expect(fixture.share.activeCapture() == nil)
        }
    }

    /// A tool that merely has an action named `start` is an ordinary one.
    @Test
    func aStartOfAnyOtherToolIsNotASharing() async throws {
        try await withIsolatedSupportDirectory {
            let fixture = makeFixture(delivery: nil, features: [screenFeature(contract: nil)])

            let result = await fixture.execute(screenCall("start"))

            #expect(!result.output.contains("othing was shared"))
            #expect(await fixture.runtime.persistentProcessesByFeatureID.count == 1)
            #expect(fixture.share.activeCapture()?.owner == nil)
        }
    }
}
