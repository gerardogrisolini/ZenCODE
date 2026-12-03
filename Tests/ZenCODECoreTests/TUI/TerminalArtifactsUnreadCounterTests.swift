//
//  TerminalArtifactsUnreadCounterTests.swift
//  ZenCODE
//
//  The `Artifacts N` badge of the composer: the rows the `/artifacts` panel
//  would list unread, counted from the finished turns of the session history
//  and from the live paths of the turn in progress, with the panel's own
//  entries and ids.
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime
@testable import ZenCODECore

@Suite("Terminal artifacts unread counter")
struct TerminalArtifactsUnreadCounterTests {
    // MARK: Fixtures

    private static func artifact(_ path: String) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: "/work/\(path)",
            displayPath: path,
            status: .modified,
            additions: 1,
            deletions: 1
        )
    }

    private static func turn(
        _ number: UInt64,
        _ paths: String...
    ) -> SessionFileArtifactHistory.Turn {
        SessionFileArtifactHistory.Turn(number: number, artifacts: paths.map(artifact))
    }

    // MARK: Finished turns

    @Test("the finished turns are counted exactly")
    func finishedTurnsAreCountedExactly() {
        let counter = TerminalArtifactsUnreadCounter()
        let turns = [
            Self.turn(1, "a.swift", "b.swift"),
            Self.turn(2, "c.swift")
        ]
        #expect(counter.unreadCount(epoch: 1, finishedTurns: turns) == 3)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 0)
    }

    @Test("the ids the operator read leave the count")
    func readIDsReduceTheCount() {
        let counter = TerminalArtifactsUnreadCounter()
        let turns = [Self.turn(1, "a.swift", "b.swift"), Self.turn(2, "c.swift")]
        let ids = TerminalArtifactsPanelController.entries(snapshot(turns: turns)).map(\.id)

        #expect(counter.unreadCount(epoch: 1, finishedTurns: turns, readEntryIDs: []) == 3)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: turns, readEntryIDs: [ids[0]]) == 2)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: turns, readEntryIDs: Set(ids)) == 0)
    }

    @Test("a new turn of the same file is unread again")
    func aNewTurnOfTheSameFileIsUnread() {
        let counter = TerminalArtifactsUnreadCounter()
        let turns = [Self.turn(1, "a.swift")]
        let readOfTheFirstTurn = TerminalArtifactsPanelController
            .entries(snapshot(turns: turns))
            .map(\.id)

        var live = counter
        live.recordLiveTurn(Self.turn(2, "a.swift"), epoch: 1)
        #expect(
            live.unreadCount(epoch: 1, finishedTurns: turns, readEntryIDs: Set(readOfTheFirstTurn)) == 1
        )
    }

    // MARK: The turn in progress

    @Test("the turn in progress is counted from its live paths")
    func theTurnInProgressIsCounted() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift", "b.swift"), epoch: 1)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 2)
        // A repeated path of the same turn is one row in the accumulation.
        counter.recordLiveTurn(Self.turn(1, "b.swift", "c.swift"), epoch: 1)
        #expect(counter.activePaths == ["/work/a.swift", "/work/b.swift", "/work/c.swift"])
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 3)
    }

    @Test("a new turn replaces the accumulation of the previous one")
    func aNewTurnStartsItsOwnAccumulation() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift"), epoch: 1)
        counter.recordLiveTurn(Self.turn(2, "b.swift"), epoch: 1)
        #expect(counter.activeTurnNumber == 2)
        #expect(counter.activePaths == ["/work/b.swift"])
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 1)
    }

    @Test("the end of the turn drops the accumulation and the history takes over")
    func theEndOfTheTurnDropsTheAccumulation() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift", "b.swift"), epoch: 1)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 2)

        // A turn cancelled at a zero net balance is never saved: its paths go
        // with the accumulation.
        counter.endTurn(epoch: 1)
        #expect(counter.activePaths.isEmpty)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 0)

        // A turn that ended with changes is listed by the history, exactly.
        counter.recordLiveTurn(Self.turn(2, "c.swift"), epoch: 1)
        counter.endTurn(epoch: 1)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: [Self.turn(2, "c.swift")]) == 1)
    }

    @Test("a finished turn wins over the live view of the same number")
    func aFinishedTurnIsCountedOnce() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(2, "a.swift", "b.swift"), epoch: 1)
        // The history already holds the turn (it finished while the read was
        // in flight), with one file less.
        #expect(counter.unreadCount(epoch: 1, finishedTurns: [Self.turn(2, "a.swift")]) == 1)
    }

    @Test("the accumulation ignores the paths of another epoch")
    func anotherEpochStartsAtZero() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift", "b.swift"), epoch: 1)
        #expect(counter.unreadCount(epoch: 2, finishedTurns: []) == 0)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 2)
    }

    @Test("a report of an older epoch changes nothing")
    func aLateReportOfAnOlderEpochIsIgnored() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(3, "c.swift"), epoch: 5)
        counter.recordLiveTurn(Self.turn(1, "a.swift"), epoch: 4)
        #expect(counter.epoch == 5)
        #expect(counter.activeTurnNumber == 3)
        #expect(counter.activePaths == ["/work/c.swift"])
        #expect(counter.unreadCount(epoch: 5, finishedTurns: []) == 1)
    }

    @Test("a newer epoch drops the accumulation of the previous one")
    func aNewerEpochDropsTheOldAccumulation() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift"), epoch: 1)
        counter.recordLiveTurn(Self.turn(1, "b.swift"), epoch: 2)
        #expect(counter.epoch == 2)
        #expect(counter.activePaths == ["/work/b.swift"])
        #expect(counter.unreadCount(epoch: 2, finishedTurns: []) == 1)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 0)
    }

    @Test("the end of a turn of another epoch changes nothing")
    func theEndOfAnotherEpochsTurnIsIgnored() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift"), epoch: 2)
        counter.endTurn(epoch: 1)
        #expect(counter.activePaths == ["/work/a.swift"])
        counter.endTurn(epoch: 2)
        #expect(counter.activePaths.isEmpty)
    }

    @Test("a reset leaves nothing to count")
    func aResetLeavesNothing() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift"), epoch: 1)
        counter.reset()
        #expect(counter.epoch == nil)
        #expect(counter.activePaths.isEmpty)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 0)
    }

    // MARK: The panel's ids

    @Test("the ids of the live turn are the ones the panel builds")
    func theLiveIDsAreThePanels() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(2, "a.swift", "b.swift"), epoch: 1)

        // The snapshot the panel would read while the turn runs: the finished
        // turns, then the turn in progress.
        let finished = [Self.turn(1, "z.swift")]
        let live = snapshot(
            turns: finished + [Self.turn(2, "a.swift", "b.swift")],
            activeTurnNumber: 2
        )
        let ids = TerminalArtifactsPanelController.entries(live).map(\.id)
        #expect(ids.contains("2:/work/a.swift"))
        #expect(ids.contains("2:/work/b.swift"))

        #expect(counter.unreadCount(epoch: 1, finishedTurns: finished, readEntryIDs: ["2:/work/a.swift"]) == 2)
        #expect(
            counter.unreadCount(
                epoch: 1,
                finishedTurns: finished,
                readEntryIDs: Set(ids)
            ) == 0
        )
    }

    @Test("a path listed twice in one live turn counts once, as documented")
    func aRepeatedPathOfALiveTurnCountsOnce() {
        var counter = TerminalArtifactsUnreadCounter()
        counter.recordLiveTurn(Self.turn(1, "a.swift", "a.swift"), epoch: 1)
        let panel = TerminalArtifactsPanelController.entries(
            snapshot(turns: [Self.turn(1, "a.swift", "a.swift")])
        )
        // The panel lists two rows (`…a.swift` and `…a.swift#2`); the badge of
        // the turn in progress counts the file once, since it accumulates the
        // paths its live artifacts reported.
        #expect(panel.count == 2)
        #expect(counter.unreadCount(epoch: 1, finishedTurns: []) == 1)
    }

    private func snapshot(
        turns: [SessionFileArtifactHistory.Turn],
        activeTurnNumber: UInt64? = nil
    ) -> ChatFileArtifactSnapshot {
        ChatFileArtifactSnapshot(turns: turns, activeTurnNumber: activeTurnNumber)
    }
}
