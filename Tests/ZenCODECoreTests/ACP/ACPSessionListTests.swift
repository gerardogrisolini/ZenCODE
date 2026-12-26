//
//  ACPSessionListTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  session/list: the entries, their order, the pages and their cursors, and the
//  request as a client of either version of ACP sends it.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPSessionListTests {
    // MARK: - Entries, pages, and cursors

    private static func file(
        _ sessionID: String,
        savedAt: TimeInterval,
        name: String = "Session",
        path: String = "/sessions/a"
    ) -> TerminalSavedSessionFile {
        let date = Date(timeIntervalSinceReferenceDate: savedAt)
        return TerminalSavedSessionFile(
            url: URL(fileURLWithPath: path),
            header: TerminalSavedSessionHeader(
                version: TerminalSavedSession.currentVersion,
                name: name,
                sessionID: sessionID,
                workingDirectoryPath: "/work",
                createdAt: date,
                savedAt: date,
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            )
        )
    }

    @Test
    func theMostRecentlySavedComesFirstThenTheIDDecides() {
        let files = [("b", 1), ("c", 3), ("d", 1), ("a", 1)].map { Self.file($0.0, savedAt: $0.1) }
        #expect(ACPSessionList(files: files).entries.map(\.sessionID) == ["c", "a", "b", "d"])
    }

    /// One entry per session, of the file saved last: then of the first name, as
    /// `session/load` chooses, then of the first path. The order the files are
    /// listed in never matters.
    @Test
    func aSessionWithMoreFilesIsListedOnce() {
        let cases: [(files: [TerminalSavedSessionFile], title: String)] = [
            ([Self.file("s", savedAt: 1, name: "Old"), Self.file("s", savedAt: 2, name: "New")], "New"),
            ([Self.file("s", savedAt: 1, name: "Name 10"), Self.file("s", savedAt: 1, name: "Name 9")], "Name 9"),
        ]
        for (files, title) in cases {
            for files in [files, files.reversed()] {
                #expect(ACPSessionList(files: files).entries.map(\.title) == [title])
            }
        }
    }

    @Test(arguments: [(0, [0]), (1, [1]), (50, [50]), (51, [50, 1]), (120, [50, 50, 20])])
    func thePagesHoldEveryEntryOnce(count: Int, sizes: [Int]) {
        // Many sessions saved at the same moment: a page can end among them.
        let list = ACPSessionList(files: (0..<count).map {
            Self.file("session-\($0)", savedAt: Double($0 / 40) + 0.1)
        })
        var pages: [[ACPSessionList.Entry]] = []
        var cursor: ACPSessionList.Cursor?
        repeat {
            let page = list.page(after: cursor)
            pages.append(page.entries)
            // The client sends the token back.
            cursor = page.nextCursor.flatMap { ACPSessionList.Cursor(token: $0.token) }
        } while cursor != nil && pages.count < 5
        #expect(pages.map(\.count) == sizes)
        #expect(pages.flatMap(\.self) == list.entries)
    }

    @Test(arguments: [0, 0.1 + 0.2, 820_000_000.123_456_7, -1.5], ["s", "a/b+c?d", "sessione-è-🙂"])
    func theTokenKeepsTheKeyExactly(savedAt: Double, sessionID: String) throws {
        let cursor = ACPSessionList.Cursor(after: ACPSessionList.Entry(
            sessionID: sessionID,
            workingDirectoryPath: "/work",
            title: "Session",
            savedAt: Date(timeIntervalSinceReferenceDate: savedAt)
        ))
        #expect(!cursor.token.contains { "+/=".contains($0) })
        #expect(ACPSessionList.Cursor(token: cursor.token) == cursor)
    }

    /// Texts that are no token, and tokens of payloads no page gives.
    @Test
    func otherTokensAreRefused() {
        func token(_ payload: String) -> String {
            Data(payload.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        #expect(ACPSessionList.Cursor(token: token(#"{"savedAt":"0000000000000000","sessionId":"s"}"#)) != nil)
        let refused = ["", "x", "not a token", "e30=", "abcd+/"] + [
            "{}", "[]", "text",
            #"{"savedAt":"0000000000000000"}"#,
            #"{"savedAt":"0000000000000000","sessionId":""}"#,
            #"{"savedAt":"0","sessionId":"s"}"#,
            #"{"savedAt":"+000000000000000","sessionId":"s"}"#,
            // Not a number, and infinity.
            #"{"savedAt":"7ff8000000000000","sessionId":"s"}"#,
            #"{"savedAt":"7ff0000000000000","sessionId":"s"}"#,
        ].map(token)
        for text in refused {
            #expect(ACPSessionList.Cursor(token: text) == nil, "\(text)")
        }
    }

    // MARK: - The request

    private static func save(
        _ sessionID: String,
        in directory: URL,
        savedAt: TimeInterval = 0,
        channel: String? = TerminalSavedSession.acpAutosaveChannel
    ) throws {
        let date = Date(timeIntervalSince1970: savedAt)
        _ = try TerminalSessionStore.save(TerminalSavedSession(
            name: "Title of \(sessionID)", sessionID: sessionID, cacheKey: nil, workingDirectoryPath: directory.path,
            createdAt: date, savedAt: date, modelID: nil, agentID: nil, agentName: nil,
            selectedTools: [], selectedSkillNames: [], thinkingSelection: nil, systemPrompt: nil, history: [],
            checkpointTree: SessionCheckpointTree.fromLinearHistory([], sessionID: sessionID),
            autosaveChannel: channel
        ))
    }

    /// Runs `body` with a client of `version` and the directory its sessions
    /// are saved in.
    private static func run(
        _ version: ACPProtocolVersion,
        _ body: (_ client: ACPV2SetupConnection, _ workspace: URL) async throws -> Void
    ) async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let client = try await ACPV2SetupConnection(workspace: workspace, version: version)
            try await body(client, workspace)
            await client.bridge.shutdown()
        }
    }

    private static func list(
        _ params: [String: Any],
        _ client: ACPV2SetupConnection
    ) async throws -> (sessions: [[String: Any]], ids: [String], nextCursor: String?) {
        let result = try client.result(await client.request("session/list", params))
        let sessions = try #require(result["sessions"] as? [[String: Any]])
        return (sessions, sessions.compactMap { $0["sessionId"] as? String }, result["nextCursor"] as? String)
    }

    @Test(arguments: ACPProtocolVersion.allCases)
    func theClientReadsPageAfterPage(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            for index in 1...51 {
                try Self.save("s\(index)", in: workspace, savedAt: Double(index))
            }
            let first = try await Self.list([:], client)
            #expect(first.ids == (2...51).reversed().map { "s\($0)" })
            let entry = try #require(first.sessions.first)
            #expect(entry["title"] as? String == "Title of s51")
            #expect(entry["cwd"] as? String == workspace.standardizedFileURL.path)
            #expect(entry["updatedAt"] as? String == "1970-01-01T00:00:51Z")

            // A session saved meanwhile moves nothing.
            try Self.save("later", in: workspace, savedAt: 100)
            let next = try await Self.list(["cursor": try #require(first.nextCursor)], client)
            #expect(next.ids == ["s1"])
            #expect(next.nextCursor == nil)
        }
    }

    @Test(arguments: ACPProtocolVersion.allCases)
    func onlyAnAbsoluteDirectoryAndAGivenCursorAreAccepted(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            try Self.save("s", in: workspace)
            let invalid: [[String: Any]] = [
                ["cwd": "relative"], ["cwd": "~/project"], ["cwd": ""], ["cwd": 7],
                ["cursor": "nope"], ["cursor": ""], ["cursor": 7],
            ]
            for params in invalid {
                let id = await client.request("session/list", params)
                #expect(client.transport.errorCode(id: id) == -32602, "\(params)")
            }
            #expect(try await Self.list(["cwd": NSNull(), "cursor": NSNull()], client).ids == ["s"])
        }
    }

    /// The sessions of exactly that directory, whatever path leads there; not
    /// the ones of another directory with the same name, nor the ones the user
    /// saved.
    @Test(arguments: ACPProtocolVersion.allCases)
    func aDirectoryListsItsOwnSessions(version: ACPProtocolVersion) async throws {
        try await Self.run(version) { client, workspace in
            let namesake = workspace.appendingPathComponent("other/\(workspace.lastPathComponent)", isDirectory: true)
            try FileManager.default.createDirectory(at: namesake, withIntermediateDirectories: true)
            let link = workspace.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: workspace)
            try Self.save("here", in: workspace, savedAt: 2)
            try Self.save("there", in: namesake, savedAt: 1)
            try Self.save("mine", in: workspace, savedAt: 3, channel: nil)

            #expect(try await Self.list([:], client).ids == ["here", "there"])
            #expect(try await Self.list(["cwd": namesake.path], client).ids == ["there"])
            #expect(try await Self.list(["cwd": workspace.appendingPathComponent("other").path], client).ids.isEmpty)
            let linked = try await Self.list(["cwd": link.path], client)
            #expect(linked.ids == ["here"])
            // The client finds the session again with the path it knows.
            #expect(linked.sessions.first?["cwd"] as? String == link.path)
        }
    }

    /// v1 reads `cwd` by other names too; in v2 they mean nothing.
    @Test(arguments: [(ACPProtocolVersion.v1, ["there"]), (.v2, ["here", "there"])])
    func onlyV1ReadsTheOtherNamesOfTheDirectory(version: ACPProtocolVersion, ids: [String]) async throws {
        try await Self.run(version) { client, workspace in
            let other = workspace.appendingPathComponent("other", isDirectory: true)
            try Self.save("here", in: workspace, savedAt: 2)
            try Self.save("there", in: other, savedAt: 1)
            #expect(try await Self.list(["workspacePath": other.path], client).ids == ids)
        }
    }
}
