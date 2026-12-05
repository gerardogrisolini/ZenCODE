//
//  RealtimePlaybackTrackerTests.swift
//  ZenCODECoreTests
//
//  When the playback of live voice counts as drained: at the end of a turn
//  once its chunks were played, at once without chunks, and after an
//  interruption, ignoring the completions of the chunks it dropped.
//

import Testing
import ZenCODERuntime

@Suite("Realtime playback tracker")
struct RealtimePlaybackTrackerTests {
    @Test("Playback drains when the last chunk of an ended turn is played")
    func playbackDrainsWhenTheLastChunkOfAnEndedTurnIsPlayed() {
        var tracker = RealtimePlaybackTracker()
        let generation = tracker.chunkQueued()
        let second = tracker.chunkQueued()
        let third = tracker.chunkQueued()
        #expect(second == generation)
        #expect(third == generation)
        #expect(tracker.queuedChunks == 3)

        let afterFirst = tracker.chunkPlayed(generation: generation)
        // The turn ends while two chunks are still playing: not drained yet.
        let atEnd = tracker.turnEnded()
        let afterSecond = tracker.chunkPlayed(generation: generation)
        #expect(tracker.hasPendingPlayback)
        let afterThird = tracker.chunkPlayed(generation: generation)
        #expect(!afterFirst)
        #expect(!atEnd)
        #expect(!afterSecond)
        #expect(afterThird)
        #expect(!tracker.hasPendingPlayback)
    }

    @Test("Playback does not drain before the turn ends")
    func playbackDoesNotDrainBeforeTheTurnEnds() {
        var tracker = RealtimePlaybackTracker()
        let generation = tracker.chunkQueued()
        let afterFirst = tracker.chunkPlayed(generation: generation)
        #expect(!afterFirst)
        #expect(tracker.queuedChunks == 0)
        // Every chunk was played, but more may still come.
        let next = tracker.chunkQueued()
        let afterNext = tracker.chunkPlayed(generation: next)
        let atEnd = tracker.turnEnded()
        #expect(!afterNext)
        #expect(atEnd)
    }

    @Test("A turn without chunks drains at once")
    func aTurnWithoutChunksDrainsAtOnce() {
        var tracker = RealtimePlaybackTracker()
        let atEnd = tracker.turnEnded()
        #expect(atEnd)
        #expect(!tracker.hasPendingPlayback)
    }

    @Test("An interruption empties the queue and drains")
    func anInterruptionEmptiesTheQueueAndDrains() {
        var tracker = RealtimePlaybackTracker()
        let generation = tracker.chunkQueued()
        _ = tracker.chunkQueued()
        let interrupted = tracker.interrupted()
        #expect(interrupted)
        #expect(tracker.queuedChunks == 0)
        #expect(!tracker.hasPendingPlayback)
        #expect(tracker.generation != generation)
        // Also with nothing playing.
        let again = tracker.interrupted()
        #expect(again)
    }

    @Test("Late completions of an interrupted turn are ignored")
    func lateCompletionsOfAnInterruptedTurnAreIgnored() {
        var tracker = RealtimePlaybackTracker()
        let old = tracker.chunkQueued()
        _ = tracker.chunkQueued()
        let interrupted = tracker.interrupted()
        #expect(interrupted)

        let current = tracker.chunkQueued()
        #expect(current != old)
        let atEnd = tracker.turnEnded()
        #expect(!atEnd)
        // The dropped chunks report late: they neither drain nor consume the
        // chunk of the new turn.
        let firstLate = tracker.chunkPlayed(generation: old)
        let secondLate = tracker.chunkPlayed(generation: old)
        #expect(!firstLate)
        #expect(!secondLate)
        #expect(tracker.queuedChunks == 1)
        let played = tracker.chunkPlayed(generation: current)
        #expect(played)
    }

    @Test("Draining is reported once per turn")
    func drainingIsReportedOncePerTurn() {
        var tracker = RealtimePlaybackTracker()
        var drains = 0
        let generation = tracker.chunkQueued()
        _ = tracker.chunkQueued()

        drains += tracker.turnEnded() ? 1 : 0
        drains += tracker.chunkPlayed(generation: generation) ? 1 : 0
        drains += tracker.chunkPlayed(generation: generation) ? 1 : 0
        // Further completions of the same turn report nothing.
        drains += tracker.chunkPlayed(generation: generation) ? 1 : 0
        drains += tracker.chunkPlayed(generation: generation) ? 1 : 0
        #expect(drains == 1)

        // Interrupting an ended turn drains once; its late completions do not.
        drains = 0
        let next = tracker.chunkQueued()
        _ = tracker.chunkQueued()
        drains += tracker.turnEnded() ? 1 : 0
        drains += tracker.interrupted() ? 1 : 0
        drains += tracker.chunkPlayed(generation: next) ? 1 : 0
        drains += tracker.chunkPlayed(generation: next) ? 1 : 0
        #expect(drains == 1)
    }

    @Test("A chunk queued while the turn ends starts a new turn")
    func aChunkQueuedWhileTheTurnEndsStartsANewTurn() {
        var tracker = RealtimePlaybackTracker()
        let generation = tracker.chunkQueued()
        let firstEnd = tracker.turnEnded()
        #expect(!firstEnd)
        _ = tracker.chunkQueued()
        // The first turn's end no longer drains: the second turn reports its own.
        let afterFirst = tracker.chunkPlayed(generation: generation)
        let afterSecond = tracker.chunkPlayed(generation: generation)
        let secondEnd = tracker.turnEnded()
        #expect(!afterFirst)
        #expect(!afterSecond)
        #expect(secondEnd)
    }
}
