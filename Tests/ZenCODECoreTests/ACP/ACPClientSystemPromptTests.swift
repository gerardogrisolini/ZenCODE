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

private let orcaRule = "ORCA-RULE-42"

/// A `null`, a string, a number, or an object, as a client writes it.
private func jsonValue(_ json: String) -> Any {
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
private func appendJSON(_ texts: String...) -> String {
    let blocks = texts.map { #"{"type":"text","text":"\#($0)"}"# }
    return #"{"mode":"append","content":[\#(blocks.joined(separator: ","))]}"#
}

/// The `params` of a `session/new`, `session/load`, or `session/resume`. A new
/// value on every call, so a handler takes it as the client's request.
private func requestParameters(
    workspace: URL,
    sessionID: String? = nil,
    systemPrompt: String? = nil,
    withHistory: Bool = false
) -> [String: Any] {
    var params: [String: Any] = [
        "cwd": workspace.path,
        "mcpServers": [] as [Any]
    ]
    if let sessionID {
        params["sessionId"] = sessionID
    }
    if let systemPrompt {
        params["systemPrompt"] = jsonValue(systemPrompt)
    }
    if withHistory {
        params["history"] = [
            ["role": "user", "content": "Hello"],
            ["role": "assistant", "content": "Hi"]
        ] as [[String: Any]]
    }
    return params
}

private extension ZenCODEACPBridge {
    func configurationForTesting(sessionID: String) -> AgentCoreSessionConfiguration? {
        sessions[sessionID]?.configuration
    }

    func clientSystemPromptForTesting(sessionID: String) -> String? {
        sessions[sessionID]?.clientSystemPrompt
    }

    /// Routes the live session to `agent`, as a mention does, and returns what
    /// the session holds afterwards.
    func mentionForTesting(
        _ agent: AgentProfile,
        sessionID: String
    ) -> (configuration: AgentCoreSessionConfiguration, clientSystemPrompt: String?)? {
        guard let epoch = sessions[sessionID]?.epoch,
              let session = applyACPAgentMention(agent, sessionID: sessionID, epoch: epoch) else {
            return nil
        }
        return (session.configuration, session.clientSystemPrompt)
    }

    /// The configuration a reconfiguration of the MCP servers writes: the prompt
    /// sections composed again for the grant the session has.
    func recomposedConfigurationForTesting(
        sessionID: String
    ) -> AgentCoreSessionConfiguration? {
        guard let session = sessions[sessionID] else {
            return nil
        }
        return reconfiguredLiveSessionConfiguration(
            of: session,
            allowedToolNames: session.configuration.allowedToolNames,
            history: session.configuration.history
        )
    }
}

extension ACPCompatibilityTests {
    /// Runs `body` with a support directory and a workspace of its own, never
    /// the real `~/.zencode`.
    private func withClientSystemPromptWorkspace(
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
    private func makeClientSystemPromptBridge() throws -> ZenCODEACPBridge {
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
    private func openClientSystemPromptSession(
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

    @Test
    func restoreOfALiveSessionReplacesKeepsOrRemovesTheText() async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let plain = try await openClientSystemPromptSession(bridge, workspace: workspace)
            let session = try await openClientSystemPromptSession(
                bridge,
                workspace: workspace,
                systemPrompt: appendJSON("FIRST-RULE")
            )
            let sessionID = session.sessionID

            // The same text, or none, changes nothing and reconfigures nothing.
            try await bridge.resumeSession(
                id: nil,
                params: requestParameters(
                    workspace: workspace,
                    sessionID: sessionID,
                    systemPrompt: appendJSON("FIRST-RULE")
                )
            )
            try await bridge.resumeSession(
                id: nil,
                params: requestParameters(workspace: workspace, sessionID: sessionID)
            )
            try await bridge.resumeSession(
                id: nil,
                params: requestParameters(workspace: workspace, sessionID: sessionID, systemPrompt: "null")
            )
            var current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.systemPrompt == session.systemPrompt)
            #expect(current.sessionRevision == session.sessionRevision)

            // Another text replaces it, as a new revision of the same session.
            try await bridge.resumeSession(
                id: nil,
                params: requestParameters(
                    workspace: workspace,
                    sessionID: sessionID,
                    systemPrompt: appendJSON("SECOND-RULE")
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.systemPrompt == (plain.systemPrompt ?? "") + "\n\nSECOND-RULE")
            #expect(current.sessionRevision == session.sessionRevision + 1)
            #expect(await bridge.clientSystemPromptForTesting(sessionID: sessionID) == "SECOND-RULE")

            // An empty text removes it.
            try await bridge.loadSession(
                id: nil,
                params: requestParameters(
                    workspace: workspace,
                    sessionID: sessionID,
                    systemPrompt: appendJSON("")
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.systemPrompt == plain.systemPrompt)
            #expect(current.sessionRevision == session.sessionRevision + 2)
            #expect(await bridge.clientSystemPromptForTesting(sessionID: sessionID) == nil)
            await bridge.shutdown()
        }
    }

    @Test
    func everyRecompositionOfALiveSessionKeepsTheText() async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let session = try await openClientSystemPromptSession(
                bridge,
                workspace: workspace,
                systemPrompt: appendJSON(orcaRule)
            )
            let sessionID = session.sessionID

            // A reconfiguration of the MCP servers.
            let recomposed = try #require(
                await bridge.recomposedConfigurationForTesting(sessionID: sessionID)
            )
            #expect(recomposed.systemPrompt == session.systemPrompt)
            #expect(recomposed.sessionRevision == session.sessionRevision + 1)

            // The mention of an agent: its sections, then the text.
            let agent = try #require(AgentProfileStore.defaultProfiles().last)
            let mentioned = try #require(await bridge.mentionForTesting(agent, sessionID: sessionID))
            #expect(mentioned.configuration.systemPrompt?.hasSuffix("\n\n\(orcaRule)") == true)
            #expect(mentioned.clientSystemPrompt == orcaRule)
            #expect(
                await bridge.configurationForTesting(sessionID: sessionID)?.systemPrompt?
                    .hasSuffix("\n\n\(orcaRule)") == true
            )

            // The adoption of the runner's snapshot at the end of a turn.
            await bridge.refreshSessionStateIfAvailable(sessionID: sessionID)
            #expect(await bridge.clientSystemPromptForTesting(sessionID: sessionID) == orcaRule)
            #expect(
                await bridge.configurationForTesting(sessionID: sessionID)?.systemPrompt?
                    .hasSuffix("\n\n\(orcaRule)") == true
            )
            await bridge.shutdown()
        }
    }

    @Test
    func composedPromptSectionsWithoutTextAreTheResolvedOnes() async throws {
        try await withClientSystemPromptWorkspace { workspace in
            let bridge = try makeClientSystemPromptBridge()
            let resolved = await bridge.resolvedPromptSections(
                providedSystemPrompt: nil,
                cwd: workspace.path,
                allowedToolNames: nil
            )

            for withoutText in [nil, "", "  \n"] {
                let composed = await bridge.composedPromptSections(
                    cwd: workspace.path,
                    allowedToolNames: nil,
                    selectedAgent: nil,
                    clientSystemPrompt: withoutText
                )
                #expect(composed == resolved)
            }

            let appended = await bridge.composedPromptSections(
                cwd: workspace.path,
                allowedToolNames: nil,
                selectedAgent: nil,
                clientSystemPrompt: orcaRule
            )
            #expect(appended.systemPrompt == resolved.systemPrompt + "\n\n" + orcaRule)
            #expect(appended.dynamicContext == resolved.dynamicContext)
            await bridge.shutdown()
        }
    }

    @Test
    func theClientTextIsReadFromTheStandardShapeOnly() throws {
        func text(_ json: String?) throws -> String? {
            var params: [String: Any] = [:]
            if let json {
                params["systemPrompt"] = jsonValue(json)
            }
            return try ZenCODEACPBridge.clientSystemPrompt(from: params)
        }

        // Nothing asked: absent and `null` are the same, and `_meta` is not read.
        #expect(try text(nil) == nil)
        #expect(try text("null") == nil)
        let underMeta: [String: Any] = [
            "_meta": ["com.zencode/systemPrompt": ["append": orcaRule]] as [String: Any]
        ]
        #expect(try ZenCODEACPBridge.clientSystemPrompt(from: underMeta) == nil)

        #expect(try text(appendJSON(orcaRule)) == orcaRule)
        #expect(try text(appendJSON("A", "B", "C")) == "A\n\nB\n\nC")
        // A blank block adds nothing; blank blocks only are an empty text, which a
        // restore of a live session takes as the removal of its text.
        #expect(try text(appendJSON("A", " ", "B")) == "A\n\nB")
        #expect(try text(appendJSON("", " ")) == "")
        // The text is the client's, whitespace included, and a block may carry
        // fields the agent does not read.
        #expect(try text(#"{"mode":"append","content":[{"type":"text","text":"  A\n  B ","annotations":{}}]}"#) == "  A\n  B ")

        #expect(throws: ACPError.self) { try text(#"{"mode":"override","content":[]}"#) }
        #expect(ZenCODEACPBridge.normalizedClientSystemPrompt("") == nil)
        #expect(ZenCODEACPBridge.normalizedClientSystemPrompt(" \n") == nil)
        #expect(ZenCODEACPBridge.normalizedClientSystemPrompt(" A ") == " A ")
    }

    @Test
    func theSavedSystemPromptLosesTheClientTextOnlyWhenItIsItsSuffix() {
        let persisted = ZenCODEACPBridge.persistedSystemPrompt
        #expect(persisted("Sections\n\n\(orcaRule)", orcaRule) == "Sections")
        // The configuration trims the end of the prompt it holds.
        #expect(persisted("Sections\n\n\(orcaRule)", "\(orcaRule)\n\n") == "Sections")
        #expect(persisted("\(orcaRule)", orcaRule) == nil)
        // Without text, or with a prompt that does not end with it, nothing changes.
        #expect(persisted("Sections", orcaRule) == "Sections")
        #expect(persisted("Sections\n\n\(orcaRule)", nil) == "Sections\n\n\(orcaRule)")
        #expect(persisted("Sections\n\n\(orcaRule)", " \n") == "Sections\n\n\(orcaRule)")
        #expect(persisted("Sections\n\(orcaRule)", orcaRule) == "Sections\n\(orcaRule)")
        #expect(persisted(nil, orcaRule) == nil)
    }
}
