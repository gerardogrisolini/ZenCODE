//
//  TerminalStopConfirmationTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// What `Esc` asks and what each key answers, without a terminal, and who
/// reads the terminal while two cards want it.
@Suite(.timeLimit(.minutes(1)))
struct TerminalStopConfirmationTests {
    private static func confirmation(_ count: Int) -> TerminalStopConfirmation {
        TerminalStopConfirmation(
            snapshots: (0..<count).map {
                StopRequestSession.snapshot("agent-\($0)", rootSessionID: "root", status: .running)
            },
            rootSessionID: "root"
        )
    }

    // MARK: - Who counts

    @Test
    func onlyTheSubAgentsOfTheSessionAtWorkCount() {
        func snapshot(
            _ status: DirectSubAgentRuntime.Status, root: String = "root", coordinates: Bool = false
        ) -> DirectSubAgentRuntime.AgentSnapshot {
            StopRequestSession.snapshot(
                "agent", rootSessionID: root, status: status, isDelegatedCoordinator: coordinates
            )
        }
        let idle = [snapshot(.idle), snapshot(.standby), snapshot(.failed), snapshot(.closed)]
        #expect(TerminalStopConfirmation(snapshots: [], rootSessionID: "root").workingSubAgentCount == 0)
        #expect(TerminalStopConfirmation(
            snapshots: idle + [snapshot(.running, root: "another")], rootSessionID: "root"
        ).workingSubAgentCount == 0)

        let working = [snapshot(.running), snapshot(.queued), snapshot(.running, coordinates: true)]
        let confirmation = TerminalStopConfirmation(snapshots: idle + working, rootSessionID: "root")
        #expect(confirmation.workingSubAgentCount == 3)
    }

    // MARK: - What a key answers

    @Test
    func everyChoiceHasItsKey() {
        let answers: [(String, TerminalStopDecision?)] = [
            ("o", .coordinatorOnly), ("O", .coordinatorOnly),
            ("s", .includingSubAgents), ("S", .includingSubAgents),
            ("c", .continueTurn), ("C", .continueTurn), ("\u{1B}", .continueTurn),
            // Neither Enter nor the other keys of the consent card stop anything.
            ("", nil), (" ", nil), ("a", nil), ("r", nil), ("x", nil)
        ]
        for (key, decision) in answers {
            #expect(Self.confirmation(1).decision(forTerminalAnswer: key) == decision, "\(key.debugDescription)")
        }
    }

    @Test
    func withoutASubAgentAtWorkOnlyStopAndCancelHaveKeys() {
        let answers: [(String, TerminalStopDecision?)] = [
            ("s", .turn), ("S", .turn),
            ("c", .continueTurn), ("C", .continueTurn), ("\u{1B}", .continueTurn),
            ("o", nil), ("", nil), ("x", nil)
        ]
        for (key, decision) in answers {
            #expect(Self.confirmation(0).decision(forTerminalAnswer: key) == decision, "\(key.debugDescription)")
        }
    }

    @Test
    func aKeyThatAnswersNothingAsksAgainAndTheEndOfTheInputContinues() async {
        let confirmation = Self.confirmation(1)
        for (keys, decision) in [
            (["x", "", "s"], TerminalStopDecision.includingSubAgents),
            (["\u{1B}"], .continueTurn),
            (["x", nil], .continueTurn),
            ([nil], .continueTurn)
        ] as [([String?], TerminalStopDecision)] {
            let typed = Mutex(keys)
            let prompts = Mutex<[String]>([])
            let answer = await confirmation.ask(cardPrompt: "card") { prompt in
                prompts.withLock { $0.append(prompt) }
                return typed.withLock { $0.removeFirst() }
            }
            #expect(answer == decision)
            let retries = Array(repeating: confirmation.terminalRetryPrompt(), count: keys.count - 1)
            #expect(prompts.withLock { $0 } == ["card"] + retries)
        }
    }

    // MARK: - The card

    @Test
    func theCardSaysHowManyWorkAndNamesTheThreeKeys() {
        #expect(Self.confirmation(1).card(columns: 64, colored: false) == """
        ╭─ Stop ───────────────────────────────────────────────────────╮
        │ ❯ 1 sub-agent is working                                     │
        │ The turn goes on until you choose · Esc cancels              │
        ├──────────────────────────────────────────────────────────────┤
        │ [O]nly the coordinator / [S]ub-agents too / [C]ancel         │
        ╰──────────────────────────────────────────────────────────────╯
        """)

        for columns in [30, 64, 200] {
            let card = Self.confirmation(12).card(columns: columns, colored: true)
            let rows = card.split(separator: "\n").map(String.init)
            #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) == columns })
            #expect(rows.count >= 6)
        }
        #expect(Self.confirmation(12).card(columns: 64, colored: false).contains("❯ 12 sub-agents are working"))
    }

    @Test
    func withoutASubAgentAtWorkTheCardOffersToStopOrNot() {
        #expect(Self.confirmation(0).card(columns: 64, colored: false) == """
        ╭─ Stop ───────────────────────────────────────────────────────╮
        │ ❯ Stop the turn?                                             │
        │ The turn goes on until you choose · Esc cancels              │
        ├──────────────────────────────────────────────────────────────┤
        │ [S]top / [C]ancel                                            │
        ╰──────────────────────────────────────────────────────────────╯
        """)
    }

    // MARK: - One card at a time

    /// The terminal passes from one card to the next in order, and no
    /// background reader gets a key in between.
    @Test
    func theCardsTakeTheTerminalInOrder() async {
        let ownership = TerminalConsentInputOwnership()
        #expect(await ownership.beginConsent())
        let order = Mutex<[Int]>([])
        await withTaskGroup { group in
            for index in 1...2 {
                group.addTask {
                    #expect(await ownership.beginConsent())
                    order.withLock { $0.append(index) }
                    #expect(ownership.withBackgroundRead {} == nil)
                    ownership.endConsent()
                }
                while ownership.waitingConsentCount < index { await Task.yield() }
            }
            #expect(order.withLock { $0 }.isEmpty)
            #expect(ownership.withBackgroundRead {} == nil)
            ownership.endConsent()
        }
        #expect(order.withLock { $0 } == [1, 2])
        #expect(!ownership.isConsentActive)
        #expect(ownership.withBackgroundRead { true } == true)
    }

    @Test
    func aCardCancelledWhileItWaitsNeverTakesTheTerminal() async {
        let ownership = TerminalConsentInputOwnership()
        #expect(await ownership.beginConsent())
        let cancelled = Task { await ownership.beginConsent() }
        while ownership.waitingConsentCount == 0 { await Task.yield() }
        cancelled.cancel()
        #expect(await !cancelled.value)
        #expect(ownership.waitingConsentCount == 0)
        #expect(ownership.isConsentActive)
        ownership.endConsent()
        #expect(!ownership.isConsentActive)
    }
}
