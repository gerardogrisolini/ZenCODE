//
//  TerminalSessionStoreAutosaveTests.swift
//  ZenCODE
//
//  The marker of a session a channel saved by itself
//  (`TerminalSavedSession.autosaveChannel`), a compatibility surface of the
//  saved-session format, and the lookups by session id and the listing that
//  ACP uses: they read only the header of each file and never rename,
//  migrate, or fail on a file they cannot read. Every test runs in a UUID
//  support directory.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct TerminalSessionStoreAutosaveTests {
    // MARK: - Format

    /// A session saved with a command has no marker: the key is not encoded,
    /// so such files are byte-compatible with the ones written before it.
    @Test
    func aSessionWithoutTheMarkerEncodesNoKey() throws {
        let session = Self.session(name: "manual", sessionID: "manual-id", workingDirectory: Self.workspace("Project"))

        let propertyList = try Self.propertyList(of: session)

        #expect(propertyList["autosaveChannel"] == nil)
        #expect(session.autosaveChannel == nil)
        #expect(TerminalSavedSession.currentVersion == 5)
    }

    /// The marker round-trips through the store under its own key, without a
    /// version change.
    @Test
    func theMarkerRoundTrips() throws {
        try Self.withSupportDirectory { support in
            let session = Self.session(
                name: "acp",
                sessionID: "acp-id",
                workingDirectory: Self.workspace("Project"),
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            )

            let propertyList = try Self.propertyList(of: session)
            #expect(propertyList["autosaveChannel"] as? String == "acp")
            #expect(propertyList["version"] as? Int == TerminalSavedSession.currentVersion)

            let fileURL = try TerminalSessionStore.save(session, supportDirectoryURL: support)
            let loaded = try TerminalSessionStore.load(from: fileURL)
            #expect(loaded == session)
            #expect(loaded.autosaveChannel == TerminalSavedSession.acpAutosaveChannel)
        }
    }

    // MARK: - Lookup in a project

    /// Among the saved sessions of an id, the one ACP saved wins over a more
    /// recent one saved with a command; without it, the most recent wins.
    @Test
    func theProjectLookupPrefersTheMarkedSessionThenTheMostRecent() throws {
        try Self.withSupportDirectory { support in
            let workspace = Self.workspace("Project")
            try Self.save(
                Self.session(name: "older acp", sessionID: "shared-id", workingDirectory: workspace, savedAt: 100,
                             autosaveChannel: TerminalSavedSession.acpAutosaveChannel),
                in: support
            )
            try Self.save(
                Self.session(name: "newer manual", sessionID: "shared-id", workingDirectory: workspace, savedAt: 200),
                in: support
            )
            try Self.save(
                Self.session(name: "other", sessionID: "other-id", workingDirectory: workspace, savedAt: 300,
                             autosaveChannel: TerminalSavedSession.acpAutosaveChannel),
                in: support
            )

            let found = TerminalSessionStore.savedSession(
                sessionID: "shared-id",
                workingDirectory: workspace,
                preferringAutosaveChannel: TerminalSavedSession.acpAutosaveChannel,
                supportDirectoryURL: support
            )
            #expect(found?.name == "older acp")

            try Self.save(
                Self.session(name: "newest manual", sessionID: "manual-only", workingDirectory: workspace, savedAt: 400),
                in: support
            )
            try Self.save(
                Self.session(name: "oldest manual", sessionID: "manual-only", workingDirectory: workspace, savedAt: 50),
                in: support
            )
            let mostRecent = TerminalSessionStore.savedSession(
                sessionID: "manual-only",
                workingDirectory: workspace,
                preferringAutosaveChannel: TerminalSavedSession.acpAutosaveChannel,
                supportDirectoryURL: support
            )
            #expect(mostRecent?.name == "newest manual")
            #expect(TerminalSessionStore.savedSession(
                sessionID: "missing-id",
                workingDirectory: workspace,
                preferringAutosaveChannel: TerminalSavedSession.acpAutosaveChannel,
                supportDirectoryURL: support
            ) == nil)
        }
    }

    /// The listing of what a channel saved: in a project, only the sessions
    /// saved in exactly that working directory, not those of another folder
    /// with the same name in the same project directory; in every project,
    /// each session only in the directory of its own project. Sessions saved
    /// with a command or by another channel are never included.
    @Test
    func theAutosavedListingMatchesTheExactWorkingDirectoryOrEveryProject() throws {
        try Self.withSupportDirectory { support in
            let first = Self.workspace("Same")
            let second = Self.workspace("Same")
            let other = Self.workspace("Other")
            let acp = TerminalSavedSession.acpAutosaveChannel
            try Self.save(Self.session(name: "first", sessionID: "first", workingDirectory: first, autosaveChannel: acp), in: support)
            try Self.save(Self.session(name: "second", sessionID: "second", workingDirectory: second, autosaveChannel: acp), in: support)
            try Self.save(Self.session(name: "other", sessionID: "other", workingDirectory: other, autosaveChannel: acp), in: support)
            try Self.save(Self.session(name: "manual", sessionID: "manual", workingDirectory: first), in: support)
            try Self.save(
                Self.session(name: "telegram", sessionID: "telegram", workingDirectory: first, autosaveChannel: "telegram"),
                in: support
            )
            // A session of `other` copied into the directory of `Same`.
            let otherDirectory = TerminalSessionStore.sessionsDirectoryURL(for: other, supportDirectoryURL: support)
            let sameDirectory = TerminalSessionStore.sessionsDirectoryURL(for: first, supportDirectoryURL: support)
            #expect(sameDirectory == TerminalSessionStore.sessionsDirectoryURL(for: second, supportDirectoryURL: support))
            try FileManager.default.copyItem(
                at: otherDirectory.appendingPathComponent(TerminalSessionStore.filename(for: "other")),
                to: sameDirectory.appendingPathComponent("misplaced.session")
            )

            func names(in workingDirectory: URL?) -> [String] {
                TerminalSessionStore.autosavedSessionFiles(
                    autosaveChannel: acp,
                    workingDirectory: workingDirectory,
                    supportDirectoryURL: support
                ).map(\.header.name).sorted()
            }

            #expect(names(in: first) == ["first"])
            #expect(names(in: second) == ["second"])
            #expect(names(in: URL(fileURLWithPath: second.path + "/./")) == ["second"])
            #expect(names(in: other) == ["other"])
            #expect(names(in: Self.workspace("Same")) == [])
            #expect(names(in: nil) == ["first", "other", "second"])
        }
    }

    /// Deleting a file found by id removes it with its DS4 checkpoint.
    @Test
    func deletingAFoundFileRemovesItsCheckpointToo() throws {
        try Self.withSupportDirectory { support in
            let workspace = Self.workspace("Project")
            let session = Self.session(
                name: "with checkpoint",
                sessionID: "checkpoint-id",
                workingDirectory: workspace,
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            )
            let fileURL = try TerminalSessionStore.save(session, supportDirectoryURL: support)
            let checkpointURL = TerminalSessionStore.engineCheckpointURL(
                name: session.name,
                workingDirectory: workspace,
                supportDirectoryURL: support
            )
            try Data("kv".utf8).write(to: checkpointURL)
            let file = try #require(TerminalSessionStore.autosavedSessionFiles(
                sessionID: "checkpoint-id",
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel,
                supportDirectoryURL: support
            ).first)

            #expect(try TerminalSessionStore.deleteSavedSessionFile(file))

            #expect(!FileManager.default.fileExists(atPath: fileURL.path))
            #expect(!FileManager.default.fileExists(atPath: checkpointURL.path))
            #expect(try TerminalSessionStore.deleteSavedSessionFile(file) == false)
        }
    }

    // MARK: - Fixtures

    private static func withSupportDirectory(_ body: (URL) throws -> Void) throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("terminal-session-autosave-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try AppStorageDirectory.withSupportDirectoryURL(support) {
            try body(support)
        }
    }

    /// A working directory path named `name`; nothing is created there.
    private static func workspace(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("autosave-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    private static func session(
        name: String,
        sessionID: String,
        workingDirectory: URL,
        savedAt: TimeInterval = 20,
        autosaveChannel: String? = nil
    ) -> TerminalSavedSession {
        let history = [
            AgentRuntimeMessage(role: .user, content: "Question of \(name)"),
            AgentRuntimeMessage(role: .assistant, content: "Answer of \(name)"),
        ]
        return TerminalSavedSession(
            name: name,
            sessionID: sessionID,
            cacheKey: nil,
            workingDirectoryPath: workingDirectory.path,
            createdAt: Date(timeIntervalSince1970: 10),
            savedAt: Date(timeIntervalSince1970: savedAt),
            modelID: "model",
            agentID: nil,
            agentName: nil,
            selectedTools: [],
            selectedSkillNames: [],
            thinkingSelection: nil,
            systemPrompt: nil,
            history: history,
            checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: sessionID),
            autosaveChannel: autosaveChannel
        )
    }

    private static func save(_ session: TerminalSavedSession, in support: URL) throws {
        _ = try TerminalSessionStore.save(session, supportDirectoryURL: support)
    }

    private static func propertyList(of session: TerminalSavedSession) throws -> [String: Any] {
        try #require(
            try PropertyListSerialization.propertyList(
                from: PropertyListEncoder().encode(session),
                format: nil
            ) as? [String: Any]
        )
    }
}
