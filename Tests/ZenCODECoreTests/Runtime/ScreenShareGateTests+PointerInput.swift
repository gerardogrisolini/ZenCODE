//
//  ScreenShareGateTests+PointerInput.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Testing
@testable import ZenCODERuntime

extension ScreenShareGateTests {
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
