//
//  ACPAdditionalDirectoriesTests+Restore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension ACPCompatibilityTests {
    // MARK: Session/load and session/resume

    @Test(arguments: [true, false])
    func restoreOfASessionThatIsNotLiveTakesTheRequestsRootsOnly(replayHistory: Bool) async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)

            // Neither id is live, and the client's history names its session.
            try await bridge.restoreSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: "restored-with-roots-\(UUID().uuidString)",
                    additionalDirectories: extras.map(\.path),
                    withHistory: true
                ),
                replayHistory: replayHistory
            )
            for omitted in [nil, [] as [String]] {
                try await bridge.restoreSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: "restored-without-roots-\(UUID().uuidString)",
                        additionalDirectories: omitted,
                        withHistory: true
                    ),
                    replayHistory: replayHistory
                )
            }

            let restored = await bridge.sessionConfigurationsForTesting()
                .filter { $0.sessionID.hasPrefix("restored-") }
            let withRoots = try #require(restored.first { $0.sessionID.hasPrefix("restored-with-roots") })
            let withoutRoots = restored.filter { $0.sessionID.hasPrefix("restored-without-roots") }
            #expect(withoutRoots.count == 2)

            let roots = try #require(await bridge.additionalDirectoriesForTesting(sessionID: withRoots.sessionID))
            #expect(roots.map(\.path) == extras.map(recordedPath))
            for extra in extras {
                #expect(withRoots.dynamicContext?.contains("- \(recordedPath(extra))") == true)
            }
            #expect(withRoots.systemPrompt == plain.systemPrompt)

            for session in withoutRoots {
                #expect(await bridge.additionalDirectoriesForTesting(sessionID: session.sessionID)?.isEmpty == true)
                #expect(session.dynamicContext == plain.dynamicContext)
            }
            await bridge.shutdown()
        }
    }

    @Test
    func restoreOfALiveSessionReplacesKeepsOrRemovesTheRoots() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)
            let session = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: [extras[0]]
            )
            let sessionID = session.sessionID

            // The same list changes nothing and reconfigures nothing.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [extras[0].path]
                )
            )
            var current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.dynamicContext == session.dynamicContext)
            #expect(current.sessionRevision == session.sessionRevision)

            // Another list is the complete list: it replaces the session's, as
            // a new revision of the same session.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [extras[1].path]
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.dynamicContext?.contains("- \(recordedPath(extras[1]))") == true)
            #expect(current.dynamicContext?.contains(recordedPath(extras[0])) != true)
            #expect(current.sessionRevision == session.sessionRevision + 1)
            #expect(current.history == session.history)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path) == [recordedPath(extras[1])])

            // The list may grow, and load works as resume does.
            try await bridge.loadSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: extras.map(\.path)
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.sessionRevision == session.sessionRevision + 2)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.count == 2)

            // The omission is the complete list too: no root. An empty list
            // does the same, with nothing left to change.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(workspace: workspace, sessionID: sessionID)
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.dynamicContext == plain.dynamicContext)
            #expect(current.sessionRevision == session.sessionRevision + 3)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.isEmpty == true)

            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [] as [String]
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.sessionRevision == session.sessionRevision + 3)

            // `null` is the omission as well.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: NSNull()
                )
            )
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.isEmpty == true)
            await bridge.shutdown()
        }
    }

    @Test
    func restoreOfALiveSessionRefusesAChangeOfTheRootsWhileAPromptRuns() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let session = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: [extras[0]]
            )
            let sessionID = session.sessionID
            let slotID = try #require(await bridge.slotIDForTesting(sessionID: sessionID))
            let reservation = try await bridge.host.reservePrompt(in: slotID)

            // A different list is refused, and the session is as it was.
            let error = await additionalDirectoriesError {
                try await bridge.resumeSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: sessionID,
                        additionalDirectories: [extras[1].path]
                    )
                )
            }
            #expect(error?.code == -32602)
            #expect(error?.message == "Cannot change the additional directories of the session while a prompt is running.")
            #expect(
                await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path)
                    == [recordedPath(extras[0])]
            )
            #expect(await bridge.configurationForTesting(sessionID: sessionID)?.sessionRevision == session.sessionRevision)

            // The same list changes nothing, so it is never refused.
            let unchanged = await additionalDirectoriesError {
                try await bridge.resumeSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: sessionID,
                        additionalDirectories: [extras[0].path]
                    )
                )
            }
            #expect(unchanged == nil)

            #expect(await bridge.host.releasePrompt(reservation))
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [extras[1].path]
                )
            )
            #expect(
                await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path)
                    == [recordedPath(extras[1])]
            )
            await bridge.shutdown()
        }
    }

    @Test
    func everyRecompositionOfALiveSessionKeepsTheRoots() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let session = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )
            let sessionID = session.sessionID
            let expected = extras.map(recordedPath)

            // A reconfiguration of the MCP servers.
            let recomposed = try #require(
                await bridge.recomposedConfigurationForTesting(sessionID: sessionID)
            )
            #expect(recomposed.dynamicContext == session.dynamicContext)
            #expect(recomposed.sessionRevision == session.sessionRevision + 1)

            // The mention of an agent: its sections, then the roots.
            let agent = try #require(AgentProfileStore.defaultProfiles().last)
            let mentioned = try #require(await bridge.mentionForTesting(agent, sessionID: sessionID))
            #expect(mentioned.additionalDirectories.map(\.path) == expected)
            for path in expected {
                #expect(mentioned.configuration.dynamicContext?.contains("- \(path)") == true)
            }

            // The adoption of the runner's snapshot at the end of a turn.
            await bridge.refreshSessionStateIfAvailable(sessionID: sessionID)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path) == expected)
            for path in expected {
                #expect(
                    await bridge.configurationForTesting(sessionID: sessionID)?
                        .dynamicContext?.contains("- \(path)") == true
                )
            }
            await bridge.shutdown()
        }
    }

    // MARK: Persistence

    @Test
    func theSavedSessionNeverHoldsTheRootsAndNoRestoreReadsThemBack() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let first = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(first, workspace: workspace)
            let session = try await openAdditionalDirectoriesSession(
                first,
                workspace: workspace,
                additionalDirectories: extras
            )
            #expect(session.dynamicContext?.contains(additionalDirectoriesSectionHeading) == true)

            // The end of a turn: the runner's snapshot, which holds the context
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
            await first.saveSession(sessionID: session.sessionID, epoch: epoch, snapshot: snapshot)

            let files = TerminalSessionStore.autosavedSessionFiles(
                sessionID: session.sessionID,
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            )
            let file = try #require(files.first)
            #expect(files.count == 1)
            // The file holds the context ZenCODE composes, and not a trace of
            // the roots, anywhere in it (a binary property list keeps an ASCII
            // string as its bytes).
            let saved = try #require(await first.savedACPSession(id: session.sessionID, workingDirectory: workspace))
            #expect(saved.dynamicContext == plain.dynamicContext)
            #expect(saved.history.count == 2)
            let raw = try Data(contentsOf: file.url)
            #expect(raw.range(of: Data("Hello".utf8)) != nil)
            #expect(raw.range(of: Data("zen-extra-root".utf8)) == nil)
            #expect(raw.range(of: Data(additionalDirectoriesSectionHeading.utf8)) == nil)
            await first.shutdown()

            // Another process: the id is not live, and the saved session gives
            // the history and nothing else; the roots are the request's.
            for sentRoots in [false, true] {
                let restarted = try makeAdditionalDirectoriesBridge()
                try await restarted.resumeSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: session.sessionID,
                        additionalDirectories: sentRoots ? extras.map(\.path) : nil
                    )
                )
                let restored = try #require(
                    await restarted.configurationForTesting(sessionID: session.sessionID)
                )
                #expect(restored.history.count == 2)
                let roots = await restarted.additionalDirectoriesForTesting(sessionID: session.sessionID)
                if sentRoots {
                    #expect(roots?.map(\.path) == extras.map(recordedPath))
                    #expect(restored.dynamicContext == session.dynamicContext)
                } else {
                    #expect(roots?.isEmpty == true)
                    #expect(restored.dynamicContext == plain.dynamicContext)
                }
                await restarted.shutdown()
            }
        }
    }

    @Test
    func theSavedDynamicContextLosesTheSectionOnlyWhenItIsItsSuffix() throws {
        let roots = [
            URL(fileURLWithPath: "/tmp/zen-a-\(UUID().uuidString)"),
            URL(fileURLWithPath: "/tmp/zen-b-\(UUID().uuidString)")
        ]
        let section = try #require(ZenCODEACPBridge.additionalDirectoriesSection(roots))
        #expect(section.hasPrefix(additionalDirectoriesSectionHeading))
        #expect(section.hasSuffix("- \(roots[1].path)"))
        let persisted = ZenCODEACPBridge.persistedDynamicContext

        #expect(persisted("Context\n\n\(section)", roots) == "Context")
        #expect(persisted(section, roots) == nil)
        // The composition and the persistence are one inverse of the other.
        let composed = ZenCODEACPBridge.appending(additionalDirectories: roots, toDynamicContext: "Context")
        #expect(composed == "Context\n\n\(section)")
        #expect(persisted(composed, roots) == "Context")
        #expect(ZenCODEACPBridge.appending(additionalDirectories: roots, toDynamicContext: " \n") == section)
        #expect(ZenCODEACPBridge.appending(additionalDirectories: [], toDynamicContext: "Context") == "Context")
        // Without roots, or with a context that does not end with the section,
        // nothing changes.
        #expect(persisted("Context\n\n\(section)", []) == "Context\n\n\(section)")
        #expect(persisted("Context", roots) == "Context")
        #expect(persisted("Context\n\(section)", roots) == "Context\n\(section)")
        #expect(persisted("\(section)\n\nMemory", roots) == "\(section)\n\nMemory")
        #expect(persisted(nil, roots) == nil)
        // A path the configuration would trim keeps the two comparable.
        let trailing = [URL(fileURLWithPath: "/tmp/zen-trailing-\(UUID().uuidString) ")]
        let trailingSection = try #require(ZenCODEACPBridge.additionalDirectoriesSection(trailing))
        #expect(persisted(trailingSection, trailing) == nil)
        #expect(ZenCODEACPBridge.additionalDirectoriesSection([]) == nil)
    }

    @Test
    func composedPromptSectionsWithoutRootsAreTheResolvedOnes() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let resolved = await bridge.resolvedPromptSections(
                providedSystemPrompt: nil,
                cwd: workspace.path,
                allowedToolNames: nil
            )
            let withoutRoots = await bridge.composedPromptSections(
                cwd: workspace.path,
                allowedToolNames: nil,
                selectedAgent: nil,
                clientSystemPrompt: nil,
                additionalDirectories: []
            )
            #expect(withoutRoots == resolved)

            // The roots go to the dynamic context only, after a blank line, and
            // do not touch the text the client appended to the system prompt.
            let composed = await bridge.composedPromptSections(
                cwd: workspace.path,
                allowedToolNames: nil,
                selectedAgent: nil,
                clientSystemPrompt: "CLIENT-RULE",
                additionalDirectories: extras
            )
            #expect(composed.systemPrompt == resolved.systemPrompt + "\n\nCLIENT-RULE")
            #expect(
                composed.dynamicContext
                    == ZenCODEACPBridge.appending(additionalDirectories: extras, toDynamicContext: resolved.dynamicContext)
            )
            await bridge.shutdown()
        }
    }

    // MARK: Tool layer

    @Test
    func aPromptTurnBindsTheRootsOfItsSessionToTheToolLayer() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let backend = RootsCapturingACPBackend()
            let bridge = try makeAdditionalDirectoriesBridge(backend: backend)
            let withRoots = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )
            let withoutRoots = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)

            for sessionID in [withRoots.sessionID, withoutRoots.sessionID] {
                await bridge.handleMessage([
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "session/prompt",
                    "params": [
                        "sessionId": sessionID,
                        "prompt": [["type": "text", "text": "Hello"]] as [[String: Any]]
                    ] as [String: Any]
                ])
            }

            // Bound to the task of the turn, for the session that runs it only.
            let captured = await backend.capturedTurnRoots()
            #expect(captured.count == 2)
            let bound = try #require(captured.first ?? nil)
            #expect(bound.sessionID == withRoots.sessionID)
            #expect(bound.additionalDirectories.map(\.path) == extras.map(recordedPath))
            #expect(captured.last == .some(nil))
            // And only for it: nothing stays bound once the turn ended.
            #expect(SessionWorkspaceRoots.current == nil)
            await bridge.shutdown()
        }
    }

    @Test
    func aTurnFromAnotherChannelRunsWithTheSameRoots() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let withRoots = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )
            let withoutRoots = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)

            // The environment the slot's Telegram channel runs a turn in.
            let controller = try #require(await bridge.chatSessionControllerForTesting(sessionID: withRoots.sessionID))
            let environment = try #require(await bridge.turnEnvironment(of: controller))
            let roots = try #require(environment.workspaceRoots)
            #expect(roots.sessionID == withRoots.sessionID)
            #expect(roots.additionalDirectories.map(\.path) == extras.map(recordedPath))
            let plainController = try #require(
                await bridge.chatSessionControllerForTesting(sessionID: withoutRoots.sessionID)
            )
            #expect(await bridge.turnEnvironment(of: plainController)?.workspaceRoots == nil)

            // The one scope both channels run their turn in binds the roots and
            // the client's files to the turn, and to nothing else.
            let seen = try await ZenCODEACPBridge.withTurnScope(clientFiles: nil, workspaceRoots: roots) {
                // The tasks the turn creates inherit them.
                await Task { SessionWorkspaceRoots.current }.value
            }
            #expect(seen == roots)
            #expect(SessionWorkspaceRoots.current == nil)
            await bridge.shutdown()
        }
    }
}
