//
//  DS4HintsStateTests.swift
//  ZenCODECoreTests
//
//  The hints notes of a DS4 context once `/ds4 hints` is gone: only a
//  context restored from a checkpoint that carries notes is told, once, that
//  hints are disabled, and again after a compaction.
//

import Testing
@testable import ZenCODERuntime

@Suite("DS4 hints notes of a restored context")
struct DS4HintsStateTests {
    @Test("A context never restored with notes never gets a note, even after a compaction")
    func aFreshContextGetsNoNote() {
        var state = DS4HintsState()
        #expect(state.nextNote() == nil)
        state.contextCompacted()
        #expect(state.nextNote() == nil)
        #expect(state.applied == .unset)
    }

    @Test("A context restored with notes is told once that hints are disabled")
    func aRestoredContextIsToldOnce() {
        var state = DS4HintsState()
        state.contextRestoredWithNotes()

        #expect(state.nextNote() == DS4HintsNotes.disabled)
        #expect(state.applied == .off)
        #expect(state.nextNote() == nil)
    }

    @Test("A compaction after the note states it again at the next boundary")
    func aCompactionStatesItAgain() {
        var state = DS4HintsState()
        state.contextRestoredWithNotes()
        _ = state.nextNote()

        state.contextCompacted()

        #expect(state.applied == .unknown)
        #expect(state.nextNote() == DS4HintsNotes.disabled)
        #expect(state.nextNote() == nil)
    }
}
