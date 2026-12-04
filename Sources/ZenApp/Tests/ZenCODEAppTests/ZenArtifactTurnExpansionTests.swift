//
//  ZenArtifactTurnExpansionTests.swift
//  ZenApp
//
//  The accordion of the artifacts sidebar as a pure value: it follows the
//  latest turn (the last group), an earlier turn the operator chose stays open
//  while artifacts and turns arrive, selecting the latest turn or closing the
//  chosen one follows again, and a choice never crosses sessions. The groups
//  are built by the sidebar's own ``ZenArtifactTurnGroup/groups(in:readIDs:)``,
//  so the ids are the real ones.
//

import Foundation
import Testing
import ToolCore
import ZenAppSession
import ZenCODECore

@testable import ZenCODEApp

@Suite("Artifact turn accordion")
struct ZenArtifactTurnExpansionTests {
    private static func artifact(_ path: String = "/p/a.swift") -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: path,
            displayPath: (path as NSString).lastPathComponent,
            status: .modified,
            additions: 1,
            deletions: 1,
            oldText: "x\n",
            newText: "y\n",
            explanation: nil
        )
    }

    /// The `.fileArtifacts` row `id` of artifact turn `number`; a turn that
    /// has no artifact yet is `artifacts: []`, which adds no group.
    private static func row(
        _ id: String,
        turn number: UInt64,
        artifacts: [FileChangeArtifact]? = nil
    ) -> ZenTranscriptItem {
        ZenTranscriptItem(
            id: id,
            turnID: 1,
            content: .fileArtifacts(
                SessionFileArtifactHistory.Turn(number: number, artifacts: artifacts ?? [artifact()]),
                agentID: nil,
                isSealed: false
            )
        )
    }

    /// The ids of the groups of `rows`, oldest first, as the sidebar sees them.
    private static func ids(_ rows: [ZenTranscriptItem]) -> [String] {
        ZenArtifactTurnGroup.groups(in: rows).map(\.id)
    }

    /// The groups whose header shows the files.
    private static func open(_ expansion: ZenArtifactTurnExpansion, in ids: [String]) -> [String] {
        let openID = expansion.openID(in: ids)
        return ids.filter {
            ZenArtifactTurnExpansion.disclosure(of: $0, latestID: ids.last, openID: openID).isExpanded
        }
    }

    private static func disclosure(
        of id: String, _ expansion: ZenArtifactTurnExpansion, in ids: [String]
    ) -> ZenArtifactTurnExpansion.Disclosure {
        ZenArtifactTurnExpansion.disclosure(of: id, latestID: ids.last, openID: expansion.openID(in: ids))
    }

    @Test("Without a choice the latest turn is the open one, and follows the arrival of new turns")
    func followsLatest() {
        let expansion = ZenArtifactTurnExpansion()
        #expect(expansion.openID(in: []) == nil)
        #expect(Self.open(expansion, in: []).isEmpty)

        var rows = [Self.row("1-log-3", turn: 1)]
        var ids = Self.ids(rows)
        #expect(expansion.openID(in: ids) == ids.last)
        #expect(Self.disclosure(of: ids[0], expansion, in: ids) == .following)

        // A second artifact of the same turn is the same group.
        rows.append(Self.row("1-log-5", turn: 1))
        #expect(Self.ids(rows) == ids)

        // A new turn with no artifact yet adds no group: the previous latest
        // one stays open.
        rows.append(Self.row("1-log-8", turn: 2, artifacts: []))
        #expect(Self.ids(rows) == ids)
        #expect(expansion.openID(in: Self.ids(rows)) == ids[0])

        // Its first artifact takes the follow over; the turn ending changes
        // nothing: the sidebar stays on the last group.
        rows.append(Self.row("1-log-9", turn: 2))
        ids = Self.ids(rows)
        #expect(ids.count == 2)
        #expect(expansion.openID(in: ids) == ids[1])
        #expect(Self.disclosure(of: ids[0], expansion, in: ids) == .collapsed)
        #expect(Self.disclosure(of: ids[1], expansion, in: ids) == .following)
        #expect(Self.open(expansion, in: ids) == [ids[1]])
    }

    @Test("An earlier turn the operator chose stays open while artifacts and new turns arrive")
    func choiceSurvivesArrivals() {
        var rows = [
            Self.row("1-log-3", turn: 1),
            Self.row("1-log-7", turn: 2),
            Self.row("1-log-11", turn: 3),
        ]
        var ids = Self.ids(rows)
        var expansion = ZenArtifactTurnExpansion()
        expansion.select(ids[0], in: ids)
        #expect(expansion.openID(in: ids) == ids[0])
        #expect(Self.disclosure(of: ids[0], expansion, in: ids) == .pinned)
        #expect(Self.disclosure(of: ids[1], expansion, in: ids) == .collapsed)
        #expect(Self.disclosure(of: ids[2], expansion, in: ids) == .latest)

        // More artifacts of the latest turn, then a new turn with no artifact
        // and one with: the chosen turn does not move.
        rows.append(Self.row("1-log-13", turn: 3))
        rows.append(Self.row("1-log-16", turn: 4, artifacts: []))
        #expect(expansion.openID(in: Self.ids(rows)) == ids[0])
        rows.append(Self.row("1-log-17", turn: 4))
        ids = Self.ids(rows)
        #expect(ids.count == 4)
        expansion.retain(in: ids)
        #expect(expansion.openID(in: ids) == ids[0])
        #expect(Self.open(expansion, in: ids) == [ids[0]])
        #expect(Self.disclosure(of: ids[3], expansion, in: ids) == .latest)
    }

    @Test("Choosing another earlier turn replaces the open one: at most one is open")
    func oneOpenAtATime() {
        let ids = Self.ids([
            Self.row("1-log-3", turn: 1),
            Self.row("1-log-7", turn: 2),
            Self.row("1-log-11", turn: 3),
        ])
        var expansion = ZenArtifactTurnExpansion()
        #expect(Self.open(expansion, in: ids) == [ids[2]])

        expansion.select(ids[0], in: ids)
        #expect(Self.open(expansion, in: ids) == [ids[0]])
        expansion.select(ids[1], in: ids)
        #expect(Self.open(expansion, in: ids) == [ids[1]])
        #expect(Self.disclosure(of: ids[0], expansion, in: ids) == .collapsed)
        #expect(Self.disclosure(of: ids[2], expansion, in: ids) == .latest)
    }

    @Test("Selecting the latest turn, or closing the chosen one, follows again")
    func returnsToFollowing() {
        var rows = [
            Self.row("1-log-3", turn: 1),
            Self.row("1-log-7", turn: 2),
            Self.row("1-log-11", turn: 3),
        ]
        var ids = Self.ids(rows)
        var expansion = ZenArtifactTurnExpansion()

        // The followed latest turn is not closed by selecting it.
        expansion.select(ids[2], in: ids)
        #expect(expansion.pinnedID == nil)
        #expect(Self.disclosure(of: ids[2], expansion, in: ids) == .following)
        #expect(Self.open(expansion, in: ids) == [ids[2]])

        // From a choice, the latest turn follows again...
        expansion.select(ids[0], in: ids)
        expansion.select(ids[2], in: ids)
        #expect(expansion.pinnedID == nil)
        #expect(Self.open(expansion, in: ids) == [ids[2]])
        rows.append(Self.row("1-log-20", turn: 4))
        ids = Self.ids(rows)
        #expect(Self.open(expansion, in: ids) == [ids[3]])

        // ...and so does closing the chosen one: the open turn is the latest.
        expansion.select(ids[1], in: ids)
        #expect(Self.open(expansion, in: ids) == [ids[1]])
        expansion.select(ids[1], in: ids)
        #expect(expansion.pinnedID == nil)
        #expect(Self.open(expansion, in: ids) == [ids[3]])
        rows.append(Self.row("1-log-24", turn: 5))
        ids = Self.ids(rows)
        #expect(Self.open(expansion, in: ids) == [ids[4]])
    }

    @Test("A choice never crosses sessions: ids carry the epoch and the log sequence")
    func sessionIsolation() {
        // Two sessions with the same artifact turn numbers: another epoch.
        let first = Self.ids([Self.row("7-log-3", turn: 1), Self.row("7-log-9", turn: 2)])
        let second = Self.ids([Self.row("8-log-3", turn: 1), Self.row("8-log-9", turn: 2)])
        // A session that started over in place keeps its epoch, and the log
        // sequence goes on.
        let restarted = Self.ids([Self.row("7-log-21", turn: 1), Self.row("7-log-25", turn: 2)])
        #expect(Set(first).isDisjoint(with: second))
        #expect(Set(first).isDisjoint(with: restarted))

        var expansion = ZenArtifactTurnExpansion()
        expansion.select(first[0], in: first)
        #expect(expansion.openID(in: first) == first[0])

        // Even before the view prunes it, another session shows its latest turn.
        for other in [second, restarted] {
            #expect(expansion.openID(in: other) == other.last)
            #expect(Self.open(expansion, in: other) == [other[1]])
            #expect(Self.disclosure(of: other[0], expansion, in: other) == .collapsed)
            #expect(Self.disclosure(of: other[1], expansion, in: other) == .following)
        }

        // The pin is forgotten once the groups change, and does not come back.
        expansion.retain(in: second)
        #expect(expansion.pinnedID == nil)
        #expect(expansion.openID(in: first) == first[1])

        // A session without artifacts forgets it too, and has no open turn.
        expansion.select(first[0], in: first)
        expansion.retain(in: [])
        #expect(expansion.pinnedID == nil)
        #expect(expansion.openID(in: []) == nil)

        // Selecting a group of another list changes nothing.
        expansion.select(first[0], in: second)
        #expect(expansion.pinnedID == nil)
    }

    @Test("Only the followed turn has no header action; the others say what selecting them does")
    func headerActions() {
        let ids = ["a", "b", "c"]
        var expansion = ZenArtifactTurnExpansion()
        let following = Self.disclosure(of: "c", expansion, in: ids)
        #expect(following == .following)
        #expect(following.isExpanded)
        #expect(!following.isActionable)
        #expect(following.actionHint.isEmpty)

        expansion.select("a", in: ids)
        let states = ids.map { Self.disclosure(of: $0, expansion, in: ids) }
        #expect(states == [.pinned, .collapsed, .latest])
        #expect(states.map(\.isExpanded) == [true, false, false])
        #expect(states.map(\.isActionable) == [true, true, true])
        #expect(states.allSatisfy { !$0.actionHint.isEmpty })
        #expect(states[0].actionHint.contains("follows") && states[2].actionHint.contains("follows"))
        #expect(!states[1].actionHint.contains("follows"))
    }
}
