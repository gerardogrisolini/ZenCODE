//
//  ZenArtifactReadStateTests.swift
//  ZenAppSessionTests
//
//  The read state of the artifact entries as a pure value: an entry starts
//  unread, opening it reads it for good, a new row (even for the same file)
//  starts unread and keeps what was read before, and an updated row (the
//  same id) keeps its state.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore

@testable import ZenAppSession

@Suite("Artifact read state")
struct ZenArtifactReadStateTests {
    private static func artifact(_ path: String = "/p/a.swift", explanation: String? = nil) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: path,
            displayPath: (path as NSString).lastPathComponent,
            status: .modified,
            additions: 1,
            deletions: 1,
            oldText: "x\n",
            newText: "y\n",
            explanation: explanation
        )
    }

    /// The row of `id` with the artifacts of turn `number`.
    private static func row(
        _ id: String,
        turn number: UInt64 = 1,
        _ artifacts: [FileChangeArtifact]
    ) -> ZenTranscriptItem {
        ZenTranscriptItem(
            id: id,
            turnID: 1,
            content: .fileArtifacts(
                SessionFileArtifactHistory.Turn(number: number, artifacts: artifacts),
                agentID: nil,
                isSealed: false
            )
        )
    }

    private static func entries(_ groups: [ZenArtifactTurnGroup]) -> [ZenArtifactEntry] {
        groups.flatMap(\.entries)
    }

    /// What `ZenWindowSession/markArtifactRead(id:)` does to the groups.
    private static func open(_ id: String, in groups: [ZenArtifactTurnGroup]) -> [ZenArtifactTurnGroup] {
        groups.map { $0.markingRead([id]) }
    }

    @Test("An entry starts unread, and the read state takes part in equality")
    func entryStartsUnread() {
        let fresh = ZenArtifactEntry(id: "e-0", artifact: Self.artifact(), agentID: nil)
        #expect(!fresh.readed)
        #expect(fresh == ZenArtifactEntry(id: "e-0", artifact: Self.artifact(), agentID: nil, readed: false))
        #expect(fresh != ZenArtifactEntry(id: "e-0", artifact: Self.artifact(), agentID: nil, readed: true))

        let groups = ZenArtifactTurnGroup.groups(in: [Self.row("r1", [Self.artifact(), Self.artifact("/p/b.swift")])])
        #expect(Self.entries(groups).map(\.readed) == [false, false])
        #expect(ZenArtifactTurnGroup.unreadCount(in: groups) == 2)
        #expect(ZenArtifactTurnGroup.unreadCount(in: []) == 0)
    }

    @Test("Two entries of the same file: opening one takes the count from 2 to 1, reopening it does not lower it, the other takes it to 0")
    func twoEntriesOfTheSameFile() throws {
        let transcript = [
            Self.row("r1", [Self.artifact()]),
            Self.row("r2", [Self.artifact()]),
        ]
        var groups = ZenArtifactTurnGroup.groups(in: transcript)
        #expect(groups.count == 1)
        let ids = Self.entries(groups).map(\.id)
        #expect(ids == ["r1-0", "r2-0"])
        #expect(ZenArtifactTurnGroup.unreadCount(in: groups) == 2)

        groups = Self.open("r1-0", in: groups)
        #expect(ZenArtifactTurnGroup.unreadCount(in: groups) == 1)
        #expect(Self.entries(groups).map(\.readed) == [true, false])

        let reopened = Self.open("r1-0", in: groups)
        #expect(reopened == groups)
        #expect(ZenArtifactTurnGroup.unreadCount(in: reopened) == 1)

        groups = Self.open("r2-0", in: reopened)
        #expect(ZenArtifactTurnGroup.unreadCount(in: groups) == 0)
        #expect(Self.entries(groups).allSatisfy { $0.readed })
    }

    @Test("An id that is no entry's changes nothing")
    func unknownIDChangesNothing() {
        let groups = ZenArtifactTurnGroup.groups(in: [Self.row("r1", [Self.artifact()])])
        #expect(Self.open("nope-0", in: groups) == groups)
        #expect(groups[0].markingRead([]) == groups[0])
    }

    @Test("A new row, even for the same file, starts unread and keeps what was read before")
    func aNewRowStartsUnread() {
        let first = [Self.row("r1", [Self.artifact()])]
        var groups = ZenArtifactTurnGroup.groups(in: first)
        groups = Self.open("r1-0", in: groups)
        #expect(ZenArtifactTurnGroup.unreadCount(in: groups) == 0)
        let read: Set<String> = ["r1-0"]

        // The same file again, in a new row of the same turn.
        let second = first + [Self.row("r2", [Self.artifact()])]
        let rebuilt = ZenArtifactTurnGroup.groups(in: second, readIDs: read)
        #expect(Self.entries(rebuilt).map(\.id) == ["r1-0", "r2-0"])
        #expect(Self.entries(rebuilt).map(\.readed) == [true, false])
        #expect(ZenArtifactTurnGroup.unreadCount(in: rebuilt) == 1)

        // Another turn adds a group of unread entries.
        let third = second + [Self.row("r3", turn: 2, [Self.artifact("/p/c.swift")])]
        let more = ZenArtifactTurnGroup.groups(in: third, readIDs: read)
        #expect(more.map(\.number) == [1, 2])
        #expect(more.map(\.unreadCount) == [1, 1])
        #expect(ZenArtifactTurnGroup.unreadCount(in: more) == 2)
    }

    @Test("An updated row keeps its ids, so the entries keep their read state")
    func anUpdatedRowKeepsItsState() {
        let before = [Self.row("r1", [Self.artifact(), Self.artifact("/p/b.swift")])]
        let read: Set<String> = ["r1-1"]
        let groupsBefore = ZenArtifactTurnGroup.groups(in: before, readIDs: read)
        #expect(Self.entries(groupsBefore).map(\.readed) == [false, true])

        // The same row with new content: an explanation, and one more file.
        let after = [Self.row("r1", [
            Self.artifact(explanation: "Raised the default."),
            Self.artifact("/p/b.swift"),
            Self.artifact("/p/c.swift"),
        ])]
        let groupsAfter = ZenArtifactTurnGroup.groups(in: after, readIDs: read)
        #expect(Self.entries(groupsAfter).map(\.id) == ["r1-0", "r1-1", "r1-2"])
        #expect(Self.entries(groupsAfter).map(\.readed) == [false, true, false])
    }

    @Test("Rows without artifacts and other rows add no entry")
    func rowsWithoutArtifactsAddNothing() {
        let transcript = [
            Self.row("r1", []),
            ZenTranscriptItem(id: "a1", turnID: 1, content: .assistantText("done", isStreaming: false)),
        ]
        let groups = ZenArtifactTurnGroup.groups(in: transcript, readIDs: ["r1-0"])
        #expect(groups.isEmpty)
        #expect(ZenArtifactTurnGroup.unreadCount(in: groups) == 0)
    }
}
