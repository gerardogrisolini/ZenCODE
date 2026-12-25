//
//  ACPUserMessageLedgerTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
@testable import ZenCODECore
import Testing
import ZenCODERuntime

@Suite
struct ACPUserMessageLedgerTests {
    private func user(_ text: String) -> AgentRuntimeMessage {
        AgentRuntimeMessage(role: .user, content: text)
    }

    private func reply(_ text: String) -> AgentRuntimeMessage {
        AgentRuntimeMessage(role: .assistant, content: text)
    }

    /// Inserts a prompt whose text the model receives, without ending its turn.
    private func begin(
        _ ledger: inout ACPUserMessageLedger,
        id: String,
        prompt: String,
        key: String? = nil
    ) {
        ledger.insert(messageID: id, idempotencyKey: key)
        ledger.setModelPrompt(prompt, forMessageID: id)
    }

    /// A whole turn: the prompt is inserted, recorded with its reply, and the
    /// turn ends.
    private func turn(
        _ ledger: inout ACPUserMessageLedger,
        _ history: inout [AgentRuntimeMessage],
        id: String,
        prompt: String,
        reply text: String,
        key: String? = nil
    ) {
        begin(&ledger, id: id, prompt: prompt, key: key)
        history += [user(prompt), reply(text)]
        ledger.dropUnretained(from: history)
    }

    @Test
    func recognizesTheKeyOfAnInsertedMessage() {
        var ledger = ACPUserMessageLedger()
        ledger.insert(messageID: "one", idempotencyKey: "Key")
        ledger.insert(messageID: "two", idempotencyKey: nil)

        #expect(ledger.messageID(forIdempotencyKey: "Key") == "one")
        // The key is case sensitive.
        #expect(ledger.messageID(forIdempotencyKey: "key") == nil)
    }

    @Test
    func repeatedPromptsStayDistinctAndInOrder() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "done", key: "k1")
        turn(&ledger, &history, id: "two", prompt: "continue", reply: "done")
        turn(&ledger, &history, id: "three", prompt: "continue", reply: "done")

        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one", 1: "two", 2: "three"])
        #expect(ledger.savedRecords(for: history) == [
            TerminalSavedUserMessage(position: 0, messageID: "one", idempotencyKey: "k1"),
            TerminalSavedUserMessage(position: 2, messageID: "two"),
            TerminalSavedUserMessage(position: 4, messageID: "three"),
        ])
    }

    @Test
    func pairsByTheTrimmedText() {
        var ledger = ACPUserMessageLedger()
        begin(&ledger, id: "one", prompt: "\n  hello \n")

        #expect(ledger.messageIDsByUserPosition(in: [user("hello")]) == [0: "one"])
    }

    @Test
    func userMessagesNoPromptInsertedGetNoID() {
        var ledger = ACPUserMessageLedger()
        var history = [user("from telegram"), reply("ok")]
        turn(&ledger, &history, id: "one", prompt: "from the editor", reply: "ok")
        history += [user("workflow continuation"), reply("ok")]

        #expect(ledger.messageIDsByUserPosition(in: history) == [1: "one"])
    }

    @Test
    func compactionDropsTheOldestAndKeepsTheirKeysWhileTheSessionIsActive() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "first", reply: "r1", key: "k1")
        turn(&ledger, &history, id: "two", prompt: "second", reply: "r2")
        turn(&ledger, &history, id: "three", prompt: "third", reply: "r3")
        history.removeFirst(4)

        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "three"])

        ledger.dropUnretained(from: history)

        #expect(ledger.entries.map(\.messageID) == ["one", "three"])
        #expect(ledger.messageID(forIdempotencyKey: "k1") == "one")
        #expect(ledger.savedRecords(for: history) == [
            TerminalSavedUserMessage(position: 0, messageID: "three"),
        ])
    }

    @Test
    func identicalPromptsAndRepliesKeepTheirIDsAfterACompaction() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "done")
        turn(&ledger, &history, id: "two", prompt: "continue", reply: "done")
        turn(&ledger, &history, id: "three", prompt: "continue", reply: "done")
        history.removeFirst(2)

        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "two", 1: "three"])
    }

    @Test
    func aPromptNotYetInTheHistoryTakesNoPosition() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "first", reply: "r1")
        begin(&ledger, id: "two", prompt: "second")

        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one"])
    }

    @Test
    func aTwinInFlightNeverTakesTheEarlierMessage() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "r1")
        begin(&ledger, id: "two", prompt: "continue")

        // The runtime has not recorded the second prompt yet.
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one"])
        #expect(ledger.savedRecords(for: history) == [
            TerminalSavedUserMessage(position: 0, messageID: "one"),
        ])

        // Now it has, without a reply so far.
        history.append(user("continue"))
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one", 1: "two"])

        history.append(reply("r2"))
        ledger.dropUnretained(from: history)
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one", 1: "two"])
    }

    @Test
    func aTwinInFlightWaitsAlsoBeforeTheFirstTurnEnded() {
        var ledger = ACPUserMessageLedger()
        begin(&ledger, id: "one", prompt: "continue")
        begin(&ledger, id: "two", prompt: "continue")

        #expect(ledger.messageIDsByUserPosition(in: [user("continue")]) == [0: "one"])
        #expect(ledger.messageIDsByUserPosition(in: [user("continue"), user("continue")]) == [0: "one", 1: "two"])
    }

    @Test
    func aTwinInFlightDoesNotTakeAnEarlierMessageOfAnotherChannel() {
        var ledger = ACPUserMessageLedger()
        var history = [user("continue"), reply("from telegram")]
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "r1")
        begin(&ledger, id: "two", prompt: "continue")

        #expect(ledger.messageIDsByUserPosition(in: history) == [1: "one"])
    }

    @Test
    func aTurnCancelledBeforeItsPromptWasRecordedLeavesOnlyItsKey() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "r1")
        begin(&ledger, id: "two", prompt: "continue", key: "k2")
        ledger.dropUnretained(from: history)

        #expect(ledger.messageID(forIdempotencyKey: "k2") == "two")
        #expect(ledger.savedRecords(for: history) == [
            TerminalSavedUserMessage(position: 0, messageID: "one"),
        ])
        // A later message with that text is not the cancelled prompt's.
        history += [user("continue"), reply("r2")]
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one"])
    }

    @Test
    func aPromptThatNeverEnteredTheHistoryTakesNoMessageOfAnotherChannel() {
        let history = [user("continue"), reply("from telegram")]
        var settled = ACPUserMessageLedger()
        // A turn of another channel ended.
        settled.dropUnretained(from: history)

        for var ledger in [settled, ACPUserMessageLedger(restoring: nil, conversation: history)] {
            begin(&ledger, id: "one", prompt: "continue", key: "k1")
            #expect(ledger.messageIDsByUserPosition(in: history).isEmpty)
            // Once recorded it takes its own message.
            #expect(ledger.messageIDsByUserPosition(in: history + [user("continue")]) == [1: "one"])

            ledger.dropUnretained(from: history)
            #expect(ledger.savedRecords(for: history) == nil)
            #expect(ledger.messageID(forIdempotencyKey: "k1") == "one")
        }
    }

    @Test
    func aPromptWithoutReplyKeepsItsIDAfterTheNextTurn() {
        var ledger = ACPUserMessageLedger()
        var history = [user("continue")]
        begin(&ledger, id: "one", prompt: "continue")
        ledger.dropUnretained(from: history)
        turn(&ledger, &history, id: "two", prompt: "continue", reply: "r2")

        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one", 1: "two"])
    }

    @Test
    func aLaterMessageOfAnotherChannelWithTheSameTextGetsNoID() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "r1", key: "k1")
        history += [user("continue"), reply("from telegram")]

        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one"])
        ledger.dropUnretained(from: history)
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one"])

        // The same after a restart.
        let records = ledger.savedRecords(for: history)
        #expect(records == [TerminalSavedUserMessage(position: 0, messageID: "one", idempotencyKey: "k1")])
        var restored = ACPUserMessageLedger(restoring: records, conversation: history)
        history += [user("continue"), reply("from a workflow")]
        #expect(restored.messageIDsByUserPosition(in: history) == [0: "one"])

        // A compaction drops the prompt: the twin that moves down to its
        // position does not inherit its id, restored or live.
        history.removeFirst(2)
        #expect(restored.messageIDsByUserPosition(in: history).isEmpty)
        #expect(ledger.messageIDsByUserPosition(in: history).isEmpty)
        restored.dropUnretained(from: history)
        #expect(restored.savedRecords(for: history) == nil)
        #expect(restored.messageID(forIdempotencyKey: "k1") == "one")
    }

    @Test
    func aCompactionDuringTheTurnThatRepeatsAPromptMovesNoID() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "r1")
        begin(&ledger, id: "two", prompt: "continue")
        history = [user("continue")]

        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "two"])

        history.append(reply("r2"))
        ledger.dropUnretained(from: history)
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "two"])
    }

    @Test
    func messagesTheHistoryNeverKeepsAreNeitherPairedNorSaved() {
        var ledger = ACPUserMessageLedger()
        ledger.insert(messageID: "command", idempotencyKey: "k1")
        ledger.insert(messageID: "keyless", idempotencyKey: nil)
        let history = [user("/help")]

        #expect(ledger.messageIDsByUserPosition(in: history).isEmpty)
        #expect(ledger.savedRecords(for: history) == nil)

        ledger.dropUnretained(from: history)

        #expect(ledger.entries.map(\.messageID) == ["command"])
        #expect(ledger.messageID(forIdempotencyKey: "k1") == "command")
    }

    /// A message for a sub-agent, inserted while a turn runs, is no turn's: the
    /// message in flight keeps its own, and only the key is remembered.
    @Test
    func aMessageOutsideTheTurnsLeavesTheOneInFlight() {
        var ledger = ACPUserMessageLedger()
        var history: [AgentRuntimeMessage] = []
        turn(&ledger, &history, id: "one", prompt: "continue", reply: "r1")
        begin(&ledger, id: "two", prompt: "continue")
        ledger.insertOutsideTurns(messageID: "mention", idempotencyKey: "k")
        ledger.insertOutsideTurns(messageID: "keyless", idempotencyKey: nil)

        // The turn's message is not in the history yet: it takes no other's.
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one"])
        history += [user("continue"), reply("r2")]
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "one", 1: "two"])
        for _ in 0..<2 {
            ledger.dropUnretained(from: history)
            #expect(ledger.entries.map(\.messageID) == ["one", "two", "mention"])
            #expect(ledger.messageID(forIdempotencyKey: "k") == "mention")
        }
        #expect(ledger.savedRecords(for: history)?.map(\.messageID) == ["one", "two"])
    }

    @Test
    func restoringDropsTheRecordsThatDoNotPointAtOneUserMessage() {
        let history = [
            user("first"), reply("r1"),
            user("second"), reply("r2"),
            user("third"), reply("r3"),
            user("fourth"),
        ]
        let ledger = ACPUserMessageLedger(
            restoring: [
                TerminalSavedUserMessage(position: -1, messageID: "negative"),
                TerminalSavedUserMessage(position: 7, messageID: "beyond"),
                TerminalSavedUserMessage(position: 1, messageID: "reply"),
                TerminalSavedUserMessage(position: 0, messageID: "kept", idempotencyKey: "k1"),
                TerminalSavedUserMessage(position: 2, messageID: "same position"),
                TerminalSavedUserMessage(position: 2, messageID: "same position too"),
                TerminalSavedUserMessage(position: 4, messageID: "same id"),
                TerminalSavedUserMessage(position: 6, messageID: "same id"),
            ],
            conversation: history
        )

        #expect(ledger.entries.map(\.messageID) == ["kept"])
        #expect(ledger.messageID(forIdempotencyKey: "k1") == "kept")
        #expect(ledger.messageIDsByUserPosition(in: history) == [0: "kept"])
    }

    @Test
    func aRestoredLedgerSavesTheSameRecords() {
        let history = [user("continue"), reply("r1"), user("continue"), reply("r2")]
        let records = [
            TerminalSavedUserMessage(position: 0, messageID: "one", idempotencyKey: "k1"),
            TerminalSavedUserMessage(position: 2, messageID: "two"),
        ]
        var ledger = ACPUserMessageLedger(restoring: records.reversed(), conversation: history)

        #expect(ledger.savedRecords(for: history) == records)
        ledger.dropUnretained(from: history)
        #expect(ledger.savedRecords(for: history) == records)
        #expect(ACPUserMessageLedger(restoring: nil, conversation: history).entries.isEmpty)
    }

    @Test
    func positionsAreThoseOfTheConversationWithoutTheDynamicContext() {
        var ledger = ACPUserMessageLedger()
        begin(&ledger, id: "one", prompt: "hello")
        let history = AgentRuntimeDynamicContext.inserting("context", into: [user("hello")])
        let conversation = AgentRuntimeDynamicContext.separating(from: history).history

        #expect(ledger.savedRecords(for: conversation) == [
            TerminalSavedUserMessage(position: 0, messageID: "one"),
        ])
    }
}
