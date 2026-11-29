//
//  ACPSessionPersistenceTests+List.swift
//  ZenCODE
//
//  Tests of `session/list` for saved ACP sessions, with the fixture helpers
//  only these tests use.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore

extension ACPSessionPersistenceTests {

    /// The sessions the user saved with `/sessions` are not listed, even
    /// under the id of an ACP session, and the files ACP saved for one id
    /// give one entry: the most recently saved.
    @Test
    func explicitSavesAreNotListedAndAnIdIsListedOnceWithItsNewestSave() async throws {
        try await Self.withSupportDirectory { _, workspace in
            _ = try TerminalSessionStore.save(Self.manualSession(name: "Kept by the user", sessionID: "manual-only", workspace: workspace))
            _ = try TerminalSessionStore.save(Self.autosavedSession(name: "Older save", sessionID: "shared", workspace: workspace, savedAt: 100))
            _ = try TerminalSessionStore.save(Self.autosavedSession(name: "Newer save", sessionID: "shared", workspace: workspace, savedAt: 200))
            _ = try TerminalSessionStore.save(Self.manualSession(name: "Newest by hand", sessionID: "shared", workspace: workspace, savedAt: 300))

            let wire = ACPPersistenceWire()
            let bridge = try Self.makeBridge(wire: wire, backend: ACPPersistenceBackend(), workspace: workspace)
            await bridge.handleMessage(Self.listRequest(id: 1))
            await bridge.handleMessage(Self.listRequest(id: 2, params: ["cwd": workspace.path]))

            for id in 1...2 {
                let sessions = try #require(Self.listedSessions(wire, id: id))
                #expect(sessions.map { $0["sessionId"]?.acpStringValue } == ["shared"])
                #expect(sessions.first?["title"] == .string("Newer save"))
                #expect(sessions.first?["updatedAt"] == .string(
                    ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 200))
                ))
            }
            await bridge.shutdown()
        }
    }

    /// More than a page of sessions: pages of 50 with `nextCursor`, the last
    /// one without it, and walking them gives every session once, in order,
    /// also where sessions saved at the same moment, distinct only below the
    /// second, straddle the end of a page.
    @Test
    func pagesOfFiftyWalkEverySessionOnceInOrder() async throws {
        try await Self.withSupportDirectory { _, workspace in
            let count = 120
            var expected: [(id: String, savedAt: Date)] = []
            for index in 0..<count {
                let sessionID = String(format: "paged-%03d", (index * 37) % count)
                // Three sessions per moment, the moments a microsecond apart.
                let savedAt = Date(timeIntervalSince1970: 1_700_000_000.25 + Double(index / 3) * 0.000_001)
                _ = try TerminalSessionStore.save(Self.autosavedSession(
                    name: "Paged \(sessionID)",
                    sessionID: sessionID,
                    workspace: workspace,
                    savedAt: savedAt.timeIntervalSince1970
                ))
                expected.append((sessionID, savedAt))
            }
            _ = try TerminalSessionStore.save(Self.manualSession(name: "Not listed", sessionID: "manual", workspace: workspace))
            let savedAtByID = Dictionary(uniqueKeysWithValues: try TerminalSessionStore.savedSessions(for: workspace).map {
                ($0.sessionID, $0.savedAt)
            })
            let expectedOrder = expected
                .map { (id: $0.id, savedAt: savedAtByID[$0.id] ?? $0.savedAt) }
                .sorted { $0.savedAt != $1.savedAt ? $0.savedAt > $1.savedAt : $0.id < $1.id }
                .map(\.id)

            let wire = ACPPersistenceWire()
            let bridge = try Self.makeBridge(wire: wire, backend: ACPPersistenceBackend(), workspace: workspace)
            var walked: [String] = []
            var pageSizes: [Int] = []
            var cursor: String?
            var requestID = 0
            repeat {
                requestID += 1
                await bridge.handleMessage(Self.listRequest(
                    id: requestID,
                    params: cursor.map { ["cwd": workspace.path, "cursor": $0] } ?? ["cwd": workspace.path]
                ))
                let ids = try #require(Self.listedIDs(wire, id: requestID))
                walked += ids
                pageSizes.append(ids.count)
                cursor = wire.result(id: requestID)?["nextCursor"]?.acpStringValue
            } while cursor != nil && requestID < 10

            #expect(pageSizes == [50, 50, 20])
            #expect(walked == expectedOrder)
            #expect(Set(walked).count == count)

            // Without `cwd` the same walk.
            await bridge.handleMessage(Self.listRequest(id: 100))
            let firstPage = try #require(Self.listedIDs(wire, id: 100))
            #expect(firstPage == Array(expectedOrder.prefix(50)))
            let nextCursor = try #require(wire.result(id: 100)?["nextCursor"]?.acpStringValue)
            await bridge.handleMessage(Self.listRequest(id: 101, params: ["cursor": nextCursor]))
            #expect(Self.listedIDs(wire, id: 101) == Array(expectedOrder.dropFirst(50).prefix(50)))
            await bridge.shutdown()
        }
    }

    /// After a restart, the client lists the sessions and reopens one with
    /// the `sessionId` and `cwd` of its entry: `session/load` replays the
    /// conversation and the next prompt has it.
    @Test
    func aRestartedAgentListsTheSessionAndLoadsItFromItsEntry() async throws {
        try await Self.withSupportDirectory { _, workspace in
            let sessionID = try await Self.runFirstProcess(workspace: workspace, prompt: "Remember the number 42.")

            let wire = ACPPersistenceWire()
            let backend = ACPPersistenceBackend()
            let bridge = try Self.makeBridge(wire: wire, backend: backend, workspace: workspace)
            await bridge.handleMessage(Self.listRequest(id: 1))
            let entry = try #require(Self.listedSessions(wire, id: 1)?.first)
            let listedID = try #require(entry["sessionId"]?.acpStringValue)
            let listedCwd = try #require(entry["cwd"]?.acpStringValue)
            #expect(listedID == sessionID)

            await bridge.handleMessage(Self.restoreRequest(
                "session/load",
                id: 2,
                sessionID: listedID,
                workspace: URL(fileURLWithPath: listedCwd)
            ))
            let responseIndex = try #require(wire.index(ofResponse: 2))
            #expect(wire.message(at: responseIndex)?["error"] == nil)
            #expect(wire.chunks(before: responseIndex) == [
                .init(kind: "user_message_chunk", text: "Remember the number 42."),
                .init(kind: "agent_message_chunk", text: "reply to: Remember the number 42."),
            ])
            await bridge.handleMessage(Self.promptRequest(id: 3, sessionID: listedID, text: "Which number?"))
            #expect(wire.stopReason(id: 3) == "end_turn")
            let observation = try #require(await backend.observations.last)
            #expect(Self.conversation(observation.history) == [
                "user: Remember the number 42.",
                "assistant: reply to: Remember the number 42.",
            ])
            await bridge.shutdown()
        }
    }

    /// A saved session ACP saved by itself, as the bridge writes it: marked,
    /// in the working directory `workspace` resolves to.
    private static func autosavedSession(
        name: String,
        sessionID: String,
        workspace: URL,
        savedAt: TimeInterval = 1_000
    ) -> TerminalSavedSession {
        let history = [
            AgentRuntimeMessage(role: .user, content: "Question of \(name)"),
            AgentRuntimeMessage(role: .assistant, content: "Answer of \(name)"),
        ]
        return TerminalSavedSession(
            name: name,
            sessionID: sessionID,
            cacheKey: nil,
            workingDirectoryPath: resolvedPath(workspace),
            createdAt: Date(timeIntervalSince1970: 500),
            savedAt: Date(timeIntervalSince1970: savedAt),
            modelID: plainModel.id,
            agentID: nil,
            agentName: nil,
            selectedTools: [],
            selectedSkillNames: [],
            thinkingSelection: nil,
            systemPrompt: nil,
            history: history,
            checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: sessionID),
            autosaveChannel: TerminalSavedSession.acpAutosaveChannel
        )
    }

    /// The working directory a session of `workspace` is saved in, resolved
    /// as `session/new` and `session/load` resolve the `cwd`.
    private static func resolvedPath(_ workspace: URL) -> String {
        AgentConfiguration.resolvedWorkingDirectory(rawValue: workspace.path, applyLaunchDirectoryFallback: false).path
    }

    /// `session/list` with `params`.
    private static func listRequest(id: Int, params: [String: Any] = [:]) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/list",
            "params": params,
        ]
    }

    /// The `sessions` of the reply to the `session/list` request `id`.
    private static func listedSessions(_ wire: ACPPersistenceWire, id: Int) -> [[String: JSONValue]]? {
        wire.result(id: id)?["sessions"]?.arrayValue?.compactMap(\.objectValue)
    }

    /// The `sessionId` of every session of the reply to the `session/list`
    /// request `id`, in order.
    private static func listedIDs(_ wire: ACPPersistenceWire, id: Int) -> [String]? {
        listedSessions(wire, id: id)?.compactMap { $0["sessionId"]?.acpStringValue }
    }
}
