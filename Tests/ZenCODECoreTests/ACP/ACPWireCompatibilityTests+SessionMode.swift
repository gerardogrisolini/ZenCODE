//
//  ACPWireCompatibilityTests+SessionMode.swift
//  ZenCODE
//
//  Wire compatibility tests of `session/set_mode`: a successful call answers
//  the `SetSessionModeResponse` of the schema, an empty object, with no
//  `sessionId` or `modeId` at the root of the result. The accepted modes
//  (`default` and its `chat` alias) and the error of an unknown mode are
//  unchanged.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

/// Keeps the bytes the bridge writes, so a test can read one response by id.
private final class ACPSetModeWireRecorder: Sendable {
    private let messages = Mutex<[Data]>([])

    var sink: ACPWriter.Sink {
        { [self] data in
            messages.withLock { $0.append(data) }
        }
    }

    func response(id: Int) -> [String: Any]? {
        let objects = messages.withLock { rawMessages in
            rawMessages.compactMap { data in
                try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        return objects.first { message in
            (message["id"] as? NSNumber)?.intValue == id
        }
    }
}

extension ACPCompatibilityTests {
    /// A bridge with one live session, `session-mode`, and the recorder of
    /// what it writes.
    private func makeSetModeBridge(
        recorder: ACPSetModeWireRecorder
    ) async throws -> ZenCODEACPBridge {
        let bridge = try makeBridge(
            models: [
                AgentSettingsModelManifest(
                    id: "test-model", kind: .remoteAPI, modelID: "local/test-model"
                )
            ],
            writer: ACPWriter(sink: recorder.sink)
        )
        await bridge.installTestSession(AgentCoreSessionConfiguration(
            sessionID: "session-mode",
            modelID: "test-model",
            workingDirectory: FileManager.default.temporaryDirectory,
            systemPrompt: nil,
            cacheKey: nil,
            history: []
        ))
        return bridge
    }

    @Test
    func setModeAnswersAnEmptyResultForDefaultAndChatModes() async throws {
        let recorder = ACPSetModeWireRecorder()
        let bridge = try await makeSetModeBridge(recorder: recorder)

        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "session/set_mode",
            "params": ["sessionId": "session-mode", "modeId": "default"] as [String: Any]
        ])
        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "session/set_mode",
            "params": ["sessionId": "session-mode", "modeId": "chat"] as [String: Any]
        ])

        for id in [1, 2] {
            let response = try #require(recorder.response(id: id))
            #expect(response["error"] == nil)
            // `SetSessionModeResponse` is the empty object: `sessionId` and
            // `modeId` are not repeated at the root of the result.
            let result = try #require(response["result"] as? [String: Any])
            #expect(result.isEmpty)
        }
    }

    @Test
    func setModeRejectsAnUnknownModeWithInvalidParams() async throws {
        let recorder = ACPSetModeWireRecorder()
        let bridge = try await makeSetModeBridge(recorder: recorder)

        await bridge.handleMessage([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "session/set_mode",
            "params": ["sessionId": "session-mode", "modeId": "plan"] as [String: Any]
        ])

        let response = try #require(recorder.response(id: 1))
        #expect(response["result"] == nil)
        let error = try #require(response["error"] as? [String: Any])
        #expect((error["code"] as? NSNumber)?.intValue == -32602)
    }
}
