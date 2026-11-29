//
//  ACPSessionPersistenceTests+XcodeContext.swift
//  ZenCODE
//
//  The context Xcode sends before the operator's text reaches the model and
//  stays in the saved `history`, but the saved session is named after, and
//  presents (`transcriptHistory`), the operator's text alone, also after a
//  restart of `zen --acp`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ACPSessionPersistenceTests {
    // MARK: - Context sent by Xcode

    /// The blocks current Xcode releases send: the `<system-reminder>`, the
    /// project structure, then the operator's text.
    static func xcodeBlocks(operatorText: String) -> [[String: Any]] {
        [
            ["type": "text", "text": "<system-reminder>## Xcode\n\nYou are working in Xcode.</system-reminder>"],
            [
                "type": "text",
                "text": "Project structure (these are Xcode workspace-relative paths):\nA/B.swift\n\n"
                    + "The user has no file currently open.\n",
            ],
            ["type": "text", "text": operatorText],
        ]
    }

    /// `session/prompt` with several content blocks, as Xcode sends it.
    static func promptRequest(id: Int, sessionID: String, blocks: [[String: Any]]) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/prompt",
            "params": [
                "sessionId": sessionID,
                "prompt": blocks,
            ] as [String: Any],
        ]
    }

    /// The saved session is named after the operator's text and presents it
    /// in its transcript, while its history keeps the whole prompt the model
    /// got; everything else is the same in both.
    @Test
    func theXcodeContextIsNeitherTheNameNorTheTranscriptOfTheSavedSession() async throws {
        try await Self.withSupportDirectory { _, workspace in
            let wire = ACPPersistenceWire()
            let backend = ACPPersistenceBackend()
            let bridge = try Self.makeBridge(wire: wire, backend: backend, workspace: workspace)
            await bridge.handleMessage(Self.newSessionRequest(id: 1, workspace: workspace))
            let sessionID = try #require(wire.sessionID(ofResponse: 1))
            await bridge.handleMessage(Self.promptRequest(
                id: 2,
                sessionID: sessionID,
                blocks: Self.xcodeBlocks(operatorText: "Domanda vera")
            ))
            #expect(wire.stopReason(id: 2) == "end_turn")
            await bridge.shutdown()

            // The model still gets the context.
            let prompt = try #require(await backend.observations.last?.prompt)
            #expect(prompt.hasPrefix("<system-reminder>"))
            #expect(prompt.contains("Project structure ("))
            #expect(prompt.hasSuffix("Domanda vera"))

            let saved = try TerminalSessionStore.savedSessions(for: workspace)
            let session = try #require(saved.first)
            #expect(saved.count == 1)
            #expect(session.name == "Domanda vera")
            #expect(session.autosaveChannel == TerminalSavedSession.acpAutosaveChannel)

            let transcript = try #require(session.transcriptHistory)
            #expect(transcript.first?.role == .user)
            #expect(transcript.first?.content == "Domanda vera")
            #expect(transcript.count == session.history.count)
            // The history is what the model saw.
            #expect(session.history.first?.content == prompt)
            #expect(session.history.first?.content.contains("<system-reminder>") == true)
            #expect(session.history.first?.content.contains("Project structure (") == true)
            // Only the user message differs.
            #expect(transcript.filter { $0.role != .user } == session.history.filter { $0.role != .user })
            #expect(session.displayHistory.first?.content == "Domanda vera")
        }
    }
}
