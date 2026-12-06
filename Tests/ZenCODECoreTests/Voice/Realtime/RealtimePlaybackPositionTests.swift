//
//  RealtimePlaybackPositionTests.swift
//  ZenCODECoreTests
//
//  How much of the live voice audio counts as heard when an answer is cut
//  short: chunks play in real time one after the other, dropped audio is never
//  heard, and what is still queued is not. Every instant is given by the test.
//

import Testing
import ZenCODERuntime

@Suite("Realtime playback position")
struct RealtimePlaybackPositionTests {
    /// 100 ms of mono PCM16 at 24 kHz.
    private static let tenthOfASecond = 4_800

    @Test("Queued chunks play one after the other in real time")
    func queuedChunksPlayInRealTime() {
        let start = ContinuousClock.now
        var position = RealtimePlaybackPosition()

        position.received(Self.tenthOfASecond, queued: true, at: start)
        position.received(Self.tenthOfASecond, queued: true, at: start)

        #expect(position.receivedBytes == 9_600)
        #expect(position.heardThrough(at: start) == 0)
        #expect(position.heardThrough(at: start + .milliseconds(50)) == 2_400)
        #expect(position.heardThrough(at: start + .milliseconds(150)) == 7_200)
        #expect(position.heardThrough(at: start + .milliseconds(200)) == 9_600)
        #expect(position.heardThrough(at: start + .seconds(5)) == 9_600)
    }

    @Test("A chunk queued after the playback ended starts when it is queued")
    func aLateChunkStartsWhenQueued() {
        let start = ContinuousClock.now
        var position = RealtimePlaybackPosition()

        position.received(Self.tenthOfASecond, queued: true, at: start)
        position.received(Self.tenthOfASecond, queued: true, at: start + .seconds(1))

        #expect(position.heardThrough(at: start + .seconds(1)) == 4_800)
        #expect(position.heardThrough(at: start + .milliseconds(1_050)) == 7_200)
    }

    @Test("Dropped audio moves the position without being heard")
    func droppedAudioIsNotHeard() {
        let start = ContinuousClock.now
        var position = RealtimePlaybackPosition()

        position.received(Self.tenthOfASecond, queued: false, at: start)
        #expect(position.heardThrough(at: start + .seconds(1)) == 0)

        position.received(Self.tenthOfASecond, queued: true, at: start + .seconds(1))
        #expect(position.receivedBytes == 9_600)
        // The playback starts after the dropped audio.
        #expect(position.heardThrough(at: start + .seconds(1)) == 4_800)
        #expect(position.heardThrough(at: start + .milliseconds(1_100)) == 9_600)
    }

    @Test("An interruption freezes what was heard, and the next chunk starts at once")
    func anInterruptionFreezesTheHeardPart() {
        let start = ContinuousClock.now
        var position = RealtimePlaybackPosition()

        position.received(Self.tenthOfASecond * 10, queued: true, at: start)
        position.interrupted(at: start + .milliseconds(250))
        #expect(position.heardThrough(at: start + .seconds(10)) == 12_000)

        // The rest of the second was dropped: the next chunk starts after it.
        position.received(Self.tenthOfASecond, queued: true, at: start + .milliseconds(300))
        #expect(position.heardThrough(at: start + .milliseconds(300)) == 48_000)
        #expect(position.heardThrough(at: start + .milliseconds(400)) == 52_800)
    }

    @Test("What was heard ends on a whole sample, rounded down")
    func theHeardPartEndsOnASample() {
        let start = ContinuousClock.now
        var position = RealtimePlaybackPosition()

        position.received(Self.tenthOfASecond, queued: true, at: start)
        // 50.01 ms left to play are 2,400.48 bytes: 2,401 count as unheard,
        // and the 2,399 heard end on the sample before.
        #expect(position.heardThrough(at: start + .nanoseconds(49_990_000)) == 2_398)
    }
}
