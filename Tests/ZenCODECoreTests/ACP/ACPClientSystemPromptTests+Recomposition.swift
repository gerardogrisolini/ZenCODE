//
//  ACPClientSystemPromptTests+Recomposition.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension ACPCompatibilityTests {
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
