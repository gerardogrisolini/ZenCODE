//
//  ACPDelegatedToolCallLedgerTests.swift
//  ZenCODE
//
//  The delegated tool calls a session incarnation presented: the calls the
//  client received and still waits for, and the calls already final.
//

import Testing
@testable import ZenCODECore

@Suite
struct ACPDelegatedToolCallLedgerTests {
    @Test
    func aCallIsOpenedOnceAndStaysOpenUntilItIsFinished() {
        var ledger = ACPDelegatedToolCallLedger()
        #expect(!ledger.isOpen("acp:tool:a:1"))

        let first = ledger.open("acp:tool:a:1")
        // The client already has the call: nothing is written for it again.
        let second = ledger.open("acp:tool:a:1")

        #expect(first)
        #expect(!second)
        #expect(ledger.isOpen("acp:tool:a:1"))
        #expect(ledger.openCalls == ["acp:tool:a:1"])
    }

    @Test
    func finishingAnOpenCallClosesItAndTellsTheClientKnewIt() {
        var ledger = ACPDelegatedToolCallLedger()
        _ = ledger.open("acp:tool:a:1")

        let completion = ledger.finish("acp:tool:a:1")

        #expect(completion == .open)
        #expect(!ledger.isOpen("acp:tool:a:1"))
        #expect(ledger.openCalls.isEmpty)
    }

    /// A completion for a call the client never received tells the bridge to
    /// write the call's creation first.
    @Test
    func finishingACallTheClientNeverReceivedSaysItIsUnknown() {
        var ledger = ACPDelegatedToolCallLedger()

        let completion = ledger.finish("acp:tool:a:1")

        #expect(completion == .unknown)
        #expect(!ledger.isOpen("acp:tool:a:1"))
    }

    @Test
    func aFinalCallIsNeitherOpenedNorFinishedAgain() {
        var ledger = ACPDelegatedToolCallLedger()
        _ = ledger.open("acp:tool:a:1")
        _ = ledger.finish("acp:tool:a:1")
        _ = ledger.finish("acp:tool:a:2")

        let againFirst = ledger.finish("acp:tool:a:1")
        let againSecond = ledger.finish("acp:tool:a:2")
        let reopenedFirst = ledger.open("acp:tool:a:1")
        let reopenedSecond = ledger.open("acp:tool:a:2")

        #expect(againFirst == .finished)
        #expect(againSecond == .finished)
        #expect(!reopenedFirst)
        #expect(!reopenedSecond)
        #expect(ledger.openCalls.isEmpty)
    }

    @Test
    func callsOfDifferentAgentsAreIndependent() {
        var ledger = ACPDelegatedToolCallLedger()

        let openedA = ledger.open("acp:tool:a:1")
        let openedB = ledger.open("acp:tool:b:1")
        let finishedA = ledger.finish("acp:tool:a:1")

        #expect(openedA)
        #expect(openedB)
        #expect(finishedA == .open)
        #expect(ledger.isOpen("acp:tool:b:1"))
    }

    /// A long incarnation does not keep the id of every call it ever
    /// presented: the oldest final calls are forgotten first, the newest stay.
    @Test
    func theLedgerRemembersOnlyTheNewestFinalCalls() {
        var ledger = ACPDelegatedToolCallLedger()
        let count = ACPDelegatedToolCallLedger.maximumFinishedCalls + 1
        for index in 0..<count {
            _ = ledger.finish("acp:tool:a:\(index)")
        }

        // The newest ones are still final; the oldest one was forgotten.
        let newest = ledger.finish("acp:tool:a:\(count - 1)")
        let second = ledger.finish("acp:tool:a:1")
        let oldest = ledger.finish("acp:tool:a:0")

        #expect(newest == .finished)
        #expect(second == .finished)
        #expect(oldest == .unknown)
    }
}
