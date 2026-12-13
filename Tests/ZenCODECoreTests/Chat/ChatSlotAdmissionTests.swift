//
//  ChatSlotAdmissionTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The lines a dormant channel may run while Telegram drives its slot: the
//  lines that take the slot back (`/telegram`, `/telegram off`), which every
//  channel runs, and the commands of its own a channel asks to keep
//  (`ChatSlotAdmission.DormantCommands`): `/exit` (`.exit`, the default of
//  `admitLine`) and `/artifacts` and `/memory` (`.browsing`). The terminal and
//  a host app keep both, ACP keeps none, so `/exit` is not sent to the model as
//  a prompt on a slot Telegram drives. The rule runs on text alone, with no
//  slot, no Telegram link and no file.
//

import Testing
@testable import ZenCODERuntime

@Suite
struct ChatSlotAdmissionTests {
    private static let takeBackLines = ["/telegram", "/telegram off", "  /TELEGRAM OFF  ", "/Telegram"]
    private static let exitLines = ["/exit", "/Exit", "  /EXIT  ", "\n/exit\n"]
    private static let browsingLines = [
        "/artifacts", "/memory", "/memory context", "/MEMORY", "  /artifacts  ", "/memory foo",
        "/artifacts foo", "/Memory\tcontext", "\n/artifacts\n",
    ]
    private static let neverAdmittedLines = [
        "hello", "/models", "/memoryx", "/artifactsfoo", "/memory-context", "/mem", "memory", "artifacts",
        "", "  ", "/sessions memory", "@coordinator /memory", "/telegram on", "/telegram off now", "/exit now",
        "/exitx", "exit",
    ]
    /// Every combination of the dormant commands a channel may keep.
    private static let everyCombination: [ChatSlotAdmission.DormantCommands] = [
        [], .exit, .browsing, [.exit, .browsing],
    ]

    private static let refused = ChatSlotAdmission.refused(ChatSlotAdmission.dormantRefusalText)

    private func expectAdmitted(
        _ lines: [String],
        with dormantCommands: ChatSlotAdmission.DormantCommands,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for line in lines {
            #expect(
                ChatSlotAdmission.dormantAdmission(of: line, dormantCommands: dormantCommands) == .admitted,
                "\(line.debugDescription) with \(dormantCommands.rawValue)",
                sourceLocation: sourceLocation
            )
        }
    }

    private func expectRefused(
        _ lines: [String],
        with dormantCommands: ChatSlotAdmission.DormantCommands,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for line in lines {
            #expect(
                ChatSlotAdmission.dormantAdmission(of: line, dormantCommands: dormantCommands) == Self.refused,
                "\(line.debugDescription) with \(dormantCommands.rawValue)",
                sourceLocation: sourceLocation
            )
        }
    }

    @Test("The dormant commands are distinct flags of an option set")
    func theDormantCommandsAreDistinctFlags() {
        #expect(ChatSlotAdmission.DormantCommands.exit != .browsing)
        #expect(ChatSlotAdmission.DormantCommands.exit.isDisjoint(with: .browsing))
        let both: ChatSlotAdmission.DormantCommands = [.exit, .browsing]
        #expect(both.contains(.exit) && both.contains(.browsing))
        #expect(Set(Self.everyCombination).count == 4)
        let none: ChatSlotAdmission.DormantCommands = []
        #expect(none.isEmpty)
    }

    @Test("A browsing command is /artifacts or /memory as the first word, whatever the case and the arguments")
    func browsingCommandsAreRecognizedByTheirToken() {
        for line in Self.browsingLines {
            #expect(ChatSlotAdmission.isBrowsingCommand(line), "\(line.debugDescription)")
        }
        for line in Self.neverAdmittedLines + Self.takeBackLines + Self.exitLines {
            #expect(!ChatSlotAdmission.isBrowsingCommand(line), "\(line.debugDescription)")
        }
    }

    @Test("With no dormant command only the lines that take the slot back are admitted, as ACP does")
    func noDormantCommandAdmitsOnlyTheWayBack() {
        expectAdmitted(Self.takeBackLines, with: [])
        expectAdmitted(["/telegram", "/telegram off"], with: [])
        expectRefused(Self.exitLines, with: [])
        expectRefused(Self.browsingLines, with: [])
        expectRefused(Self.neverAdmittedLines, with: [])
        expectRefused(["/exit", "/memory", "/artifacts", "hello"], with: [])
    }

    @Test("By default, and with .exit, /exit is admitted and the browsing commands are not")
    func exitIsTheDefaultDormantCommand() {
        expectAdmitted(Self.takeBackLines + Self.exitLines, with: .exit)
        expectRefused(Self.browsingLines, with: .exit)
        expectRefused(Self.neverAdmittedLines, with: .exit)
        expectRefused(["/memory", "/artifacts"], with: .exit)
        expectAdmitted(["/telegram", "/telegram off", "/exit"], with: .exit)
    }

    @Test("With .browsing, /artifacts and /memory are admitted whatever follows, and /exit is not")
    func browsingCommandsAreAdmittedWhenAsked() {
        expectAdmitted(Self.takeBackLines + Self.browsingLines, with: .browsing)
        expectRefused(Self.exitLines, with: .browsing)
        expectRefused(Self.neverAdmittedLines, with: .browsing)
    }

    @Test("The terminal and a host app keep /exit and the browsing commands, and nothing else more")
    func exitAndBrowsingAreAdmittedTogether() {
        let dormantCommands: ChatSlotAdmission.DormantCommands = [.exit, .browsing]
        expectAdmitted(Self.takeBackLines + Self.exitLines + Self.browsingLines, with: dormantCommands)
        expectAdmitted(
            ["/exit", "/memory", "/memory context", "/artifacts", "/MEMORY", "  /artifacts  "],
            with: dormantCommands
        )
        expectRefused(Self.neverAdmittedLines, with: dormantCommands)
        expectRefused(["hello", "/models", "/memoryx", "/artifactsfoo"], with: dormantCommands)
    }

    @Test("The lines that take the slot back are admitted whatever the channel keeps")
    func theWayBackIsAlwaysAdmitted() {
        for dormantCommands in Self.everyCombination {
            expectAdmitted(Self.takeBackLines, with: dormantCommands)
        }
    }

    @Test("The rule is in one place: the boolean and the admission agree for every line and every set")
    func theBooleanAndTheAdmissionAgree() {
        let lines = Self.takeBackLines + Self.exitLines + Self.browsingLines + Self.neverAdmittedLines
        for dormantCommands in Self.everyCombination {
            for line in lines {
                let isAllowed = ChatSlotAdmission.isAllowedWhileDormant(line, dormantCommands: dormantCommands)
                let admission = ChatSlotAdmission.dormantAdmission(of: line, dormantCommands: dormantCommands)
                #expect(
                    admission == (isAllowed ? .admitted : Self.refused),
                    "\(line.debugDescription) with \(dormantCommands.rawValue)"
                )
            }
        }
    }
}
