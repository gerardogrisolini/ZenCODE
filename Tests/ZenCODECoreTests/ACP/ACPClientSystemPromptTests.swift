//
//  ACPClientSystemPromptTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The standard ACP `systemPrompt` of `session/new`, `session/load`, and
//  `session/resume`: the text a client appends to the system prompt ZenCODE
//  composes for the live incarnation of a session.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

let orcaRule = "ORCA-RULE-42"

/// A `null`, a string, a number, or an object, as a client writes it.
func jsonValue(_ json: String) -> Any {
    guard let value = try? JSONSerialization.jsonObject(
        with: Data(json.utf8),
        options: [.fragmentsAllowed]
    ) else {
        Issue.record("The test JSON is invalid: \(json)")
        return NSNull()
    }
    return value
}

/// The standard `systemPrompt` of one text block, as JSON.
func appendJSON(_ texts: String...) -> String {
    let blocks = texts.map { #"{"type":"text","text":"\#($0)"}"# }
    return #"{"mode":"append","content":[\#(blocks.joined(separator: ","))]}"#
}

/// The `params` of a `session/new`, `session/load`, or `session/resume`. A new
/// value on every call, so a handler takes it as the client's request.
func requestParameters(
    workspace: URL,
    sessionID: String? = nil,
    systemPrompt: String? = nil,
    withHistory: Bool = false
) -> [String: Any] {
    acpSessionRequest(
        workspace: workspace,
        sessionID: sessionID,
        withHistory: withHistory,
        extra: systemPrompt.map { ["systemPrompt": jsonValue($0)] } ?? [:]
    )
}

extension ACPCompatibilityTests {
    /// Runs `body` with a support directory and a workspace of its own, never
    /// the real `~/.zencode`.
    func withClientSystemPromptWorkspace(
        _ body: (URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-client-system-prompt-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await AppStorageDirectory.withSupportDirectoryURL(root) {
            try await body(workspace)
        }
    }

    /// A bridge whose model is a backend that records nothing and whose writer
    /// discards what it is told to write.
    func makeClientSystemPromptBridge() throws -> ZenCODEACPBridge {
        let backend = CapturingACPBackend()
        return try makeBridge(
            models: [
                AgentSettingsModelManifest(
                    id: "test-model",
                    kind: .remoteAPI,
                    modelID: "local/test-model"
                )
            ],
            backendFactory: { _, _ in backend },
            writer: ACPWriter(sink: { _ in })
        )
    }

    /// Opens a session with `session/new` and returns its configuration.
    func openClientSystemPromptSession(
        _ bridge: ZenCODEACPBridge,
        workspace: URL,
        systemPrompt: String? = nil
    ) async throws -> AgentCoreSessionConfiguration {
        let known = Set(await bridge.sessionConfigurationsForTesting().map(\.sessionID))
        try await bridge.newSession(
            id: nil,
            params: requestParameters(workspace: workspace, systemPrompt: systemPrompt)
        )
        let created = await bridge.sessionConfigurationsForTesting().filter {
            !known.contains($0.sessionID)
        }
        #expect(created.count == 1)
        return try #require(created.first)
    }

    /// The error a handler answers with, `nil` when it succeeds.
    private func acpError(_ body: () async throws -> Void) async -> ACPError? {
        do {
            try await body()
            return nil
        } catch let error as ACPError {
            return error
        } catch {
            Issue.record("Unexpected error: \(error)")
            return nil
        }
    }

    @Test
    func newSessionAppendsTheClientTextToTheComposedSystemPrompt() async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let plain = try await openClientSystemPromptSession(bridge, workspace: workspace)
            let appended = try await openClientSystemPromptSession(
                bridge,
                workspace: workspace,
                systemPrompt: appendJSON(orcaRule)
            )

            let systemPrompt = try #require(appended.systemPrompt)
            #expect(systemPrompt.hasSuffix("\n\n\(orcaRule)"))
            #expect(plain.systemPrompt?.contains(orcaRule) == false)
            // ZenCODE's own sections and the dynamic context are the ones of a
            // session without the text.
            #expect(systemPrompt == (plain.systemPrompt ?? "") + "\n\n" + orcaRule)
            #expect(appended.dynamicContext == plain.dynamicContext)
            #expect(await bridge.clientSystemPromptForTesting(sessionID: appended.sessionID) == orcaRule)
            #expect(await bridge.clientSystemPromptForTesting(sessionID: plain.sessionID) == nil)
            await bridge.shutdown()
        }
    }

    @Test
    func theClientTextBlocksAreJoinedAndBlankOrNullTextAppendsNothing() async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let plain = try await openClientSystemPromptSession(bridge, workspace: workspace)
            let joined = try await openClientSystemPromptSession(
                bridge,
                workspace: workspace,
                systemPrompt: appendJSON("FIRST-RULE", "SECOND-RULE")
            )
            #expect(joined.systemPrompt?.hasSuffix("\n\nFIRST-RULE\n\nSECOND-RULE") == true)

            for appendsNothing in ["null", appendJSON(""), appendJSON("  ", "\\n")] {
                let session = try await openClientSystemPromptSession(
                    bridge,
                    workspace: workspace,
                    systemPrompt: appendsNothing
                )
                #expect(session.systemPrompt == plain.systemPrompt)
                #expect(await bridge.clientSystemPromptForTesting(sessionID: session.sessionID) == nil)
            }
            await bridge.shutdown()
        }
    }

    @Test(arguments: [
        #"{"mode":"override","content":[{"type":"text","text":"x"}]}"#,
        #"{"mode":"_x","content":[{"type":"text","text":"x"}]}"#,
        #"{"mode":"Append","content":[{"type":"text","text":"x"}]}"#,
        #"{"mode":42,"content":[{"type":"text","text":"x"}]}"#,
        #"{"content":[{"type":"text","text":"x"}]}"#,
        #"{"mode":"append"}"#,
        #"{"mode":"append","content":[]}"#,
        #"{"mode":"append","content":"x"}"#,
        #"{"mode":"append","content":{"type":"text","text":"x"}}"#,
        #"{"mode":"append","content":["x"]}"#,
        #"{"mode":"append","content":[{"type":"image","data":"AAAA","mimeType":"image/png"}]}"#,
        #"{"mode":"append","content":[{"type":"text","text":42}]}"#,
        #"{"mode":"append","content":[{"type":"text"}]}"#,
        #"{"mode":"append","content":[{"text":"x"}]}"#,
        #"{"mode":"append","content":[{"type":"text","text":"x"},{"type":"resource_link","uri":"file:///x","name":"x"}]}"#,
        #"{}"#,
        #""x""#,
        #"42"#,
        #"true"#,
        #"[]"#,
    ])
    func aMalformedClientSystemPromptIsInvalidParamsAndCreatesNothing(
        systemPrompt: String
    ) async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let expectedMessage = "systemPrompt must be an object with mode \"append\" and a non-empty content array of text blocks."

            // The ids the restores name are not live and have no history: were
            // the request read after the lookup, the answer would be `-32002`.
            let errors = [
                await acpError {
                    try await bridge.newSession(
                        id: nil,
                        params: requestParameters(workspace: workspace, systemPrompt: systemPrompt)
                    )
                },
                await acpError {
                    try await bridge.loadSession(
                        id: nil,
                        params: requestParameters(
                            workspace: workspace,
                            sessionID: "swift-agent-unknown",
                            systemPrompt: systemPrompt
                        )
                    )
                },
                await acpError {
                    try await bridge.resumeSession(
                        id: nil,
                        params: requestParameters(
                            workspace: workspace,
                            sessionID: "swift-agent-unknown",
                            systemPrompt: systemPrompt,
                            withHistory: true
                        )
                    )
                }
            ]
            for error in errors {
                #expect(error?.code == -32602)
                #expect(error?.message == expectedMessage)
            }
            #expect(await bridge.sessionConfigurationsForTesting().isEmpty)
            await bridge.shutdown()
        }
    }

    @Test
    func aMalformedClientSystemPromptLeavesALiveSessionAsItIs() async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let session = try await openClientSystemPromptSession(
                bridge,
                workspace: workspace,
                systemPrompt: appendJSON(orcaRule)
            )

            let error = await acpError {
                try await bridge.resumeSession(
                    id: nil,
                    params: requestParameters(
                        workspace: workspace,
                        sessionID: session.sessionID,
                        systemPrompt: #"{"mode":"override","content":[{"type":"text","text":"x"}]}"#
                    )
                )
            }

            #expect(error?.code == -32602)
            let kept = await bridge.configurationForTesting(sessionID: session.sessionID)
            #expect(kept?.systemPrompt == session.systemPrompt)
            #expect(kept?.sessionRevision == session.sessionRevision)
            await bridge.shutdown()
        }
    }

    @Test(arguments: [true, false])
    func restoreOfASessionThatIsNotLiveTakesTheClientText(replayHistory: Bool) async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let plain = try await openClientSystemPromptSession(bridge, workspace: workspace)

            // Neither id is live, and the client's history names its session.
            try await bridge.restoreSession(
                id: nil,
                params: requestParameters(
                    workspace: workspace,
                    sessionID: "restored-with-text-\(UUID().uuidString)",
                    systemPrompt: appendJSON(orcaRule),
                    withHistory: true
                ),
                replayHistory: replayHistory
            )
            try await bridge.restoreSession(
                id: nil,
                params: requestParameters(
                    workspace: workspace,
                    sessionID: "restored-without-text-\(UUID().uuidString)",
                    withHistory: true
                ),
                replayHistory: replayHistory
            )

            let restored = await bridge.sessionConfigurationsForTesting()
                .filter { $0.sessionID.hasPrefix("restored-") }
            let withText = try #require(restored.first { $0.sessionID.hasPrefix("restored-with-text") })
            let withoutText = try #require(restored.first { $0.sessionID.hasPrefix("restored-without-text") })
            #expect(withText.systemPrompt?.hasSuffix("\n\n\(orcaRule)") == true)
            #expect(withText.systemPrompt == (plain.systemPrompt ?? "") + "\n\n" + orcaRule)
            #expect(withoutText.systemPrompt?.contains(orcaRule) == false)
            #expect(withoutText.systemPrompt == plain.systemPrompt)
            #expect(await bridge.clientSystemPromptForTesting(sessionID: withText.sessionID) == orcaRule)
            await bridge.shutdown()
        }
    }

    @Test
    func theSavedSessionNeverHoldsTheClientTextAndNoRestoreReadsItBack() async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let first = try makeClientSystemPromptBridge()
            let plain = try await openClientSystemPromptSession(first, workspace: workspace)
            let session = try await openClientSystemPromptSession(
                first,
                workspace: workspace,
                systemPrompt: appendJSON(orcaRule)
            )
            #expect(session.systemPrompt?.hasSuffix("\n\n\(orcaRule)") == true)

            // The end of a turn: the runner's snapshot, which holds the prompt
            // the model ran with, is saved.
            let snapshot = AgentRuntimeSessionSnapshot(
                sessionID: session.sessionID,
                modelID: session.modelID,
                workingDirectoryPath: session.workingDirectoryPath,
                systemPrompt: session.systemPrompt,
                dynamicContext: session.dynamicContext,
                cacheKey: nil,
                history: [
                    AgentRuntimeMessage(role: .user, content: "Hello"),
                    AgentRuntimeMessage(role: .assistant, content: "Hi")
                ],
                allowedToolNames: session.allowedToolNames,
                thinkingSelection: nil,
                preserveThinking: false
            )
            let epoch = await first.sessionEpochForTesting(sessionID: session.sessionID)
            await first.saveSession(
                sessionID: session.sessionID,
                epoch: epoch,
                snapshot: snapshot
            )

            let files = TerminalSessionStore.autosavedSessionFiles(
                sessionID: session.sessionID,
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            )
            let file = try #require(files.first)
            #expect(files.count == 1)
            // The file holds the system prompt ZenCODE composes, and not a
            // trace of the text, anywhere in it (a binary property list keeps
            // an ASCII string as its bytes).
            let saved = try #require(await first.savedACPSession(id: session.sessionID, workingDirectory: workspace))
            #expect(saved.systemPrompt == plain.systemPrompt)
            #expect(saved.history.count == 2)
            let raw = try Data(contentsOf: file.url)
            #expect(raw.range(of: Data("Hello".utf8)) != nil)
            #expect(raw.range(of: Data(orcaRule.utf8)) == nil)
            await first.shutdown()

            // Another process: the id is not live, and the saved session gives
            // the history and nothing else.
            for sentText in [false, true] {
                let restarted = try makeClientSystemPromptBridge()
                try await restarted.resumeSession(
                    id: nil,
                    params: requestParameters(
                        workspace: workspace,
                        sessionID: session.sessionID,
                        systemPrompt: sentText ? appendJSON(orcaRule) : nil
                    )
                )
                let restored = try #require(
                    await restarted.configurationForTesting(sessionID: session.sessionID)
                )
                #expect(restored.history.count == 2)
                if sentText {
                    #expect(restored.systemPrompt == (plain.systemPrompt ?? "") + "\n\n" + orcaRule)
                } else {
                    #expect(restored.systemPrompt == plain.systemPrompt)
                }
                await restarted.shutdown()
            }
        }
    }
}
