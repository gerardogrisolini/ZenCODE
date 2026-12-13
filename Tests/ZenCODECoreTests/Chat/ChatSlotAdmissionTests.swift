//
//  ChatSlotAdmissionTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The lines a dormant channel may run while Telegram drives its slot: the
//  strict rule every channel shares (`/telegram`, `/telegram off`, `/exit`),
//  and the browsing commands `/artifacts` and `/memory`, admitted only for the
//  channels that ask (the terminal and a host app), never for the others (ACP).
//  The rule runs on text alone, with no slot, no Telegram link and no file.
//

import Testing
@testable import ZenCODERuntime

@Suite
struct ChatSlotAdmissionTests {
    private static let takeBackLines = ["/telegram", "/telegram off", "/exit", "  /TELEGRAM OFF  ", "/Exit"]
    private static let browsingLines = [
        "/artifacts", "/memory", "/memory context", "/MEMORY", "  /artifacts  ", "/memory foo",
        "/artifacts foo", "/Memory\tcontext", "\n/artifacts\n",
    ]
    private static let refusedLines = [
        "hello", "/models", "/memoryx", "/artifactsfoo", "/memory-context", "/mem", "memory", "artifacts",
        "", "  ", "/sessions memory", "@coordinator /memory", "/telegram on", "/telegram off now",
    ]

    @Test("The strict rule admits only the Telegram status, the way back and the exit")
    func theStrictRuleKeepsItsLines() {
        for line in Self.takeBackLines {
            #expect(ChatSlotAdmission.isAllowedWhileDormant(line), "\(line.debugDescription)")
        }
        for line in Self.browsingLines + Self.refusedLines where !Self.takeBackLines.contains(line) {
            #expect(!ChatSlotAdmission.isAllowedWhileDormant(line), "\(line.debugDescription)")
        }
    }

    @Test("A browsing command is /artifacts or /memory as the first word, whatever the case and the arguments")
    func browsingCommandsAreRecognizedByTheirToken() {
        for line in Self.browsingLines {
            #expect(ChatSlotAdmission.isBrowsingCommand(line), "\(line.debugDescription)")
        }
        for line in Self.refusedLines + ["/telegram", "/telegram off", "/exit"] {
            #expect(!ChatSlotAdmission.isBrowsingCommand(line), "\(line.debugDescription)")
        }
    }

    @Test("A channel that allows its browsing commands runs them while dormant, and nothing else more")
    func browsingCommandsAreAdmittedWhenAsked() {
        for line in Self.browsingLines {
            #expect(
                ChatSlotAdmission.dormantAdmission(of: line, allowingBrowsingCommands: true) == .admitted,
                "\(line.debugDescription)"
            )
        }
        for line in Self.refusedLines where !Self.takeBackLines.contains(line) {
            #expect(
                ChatSlotAdmission.dormantAdmission(of: line, allowingBrowsingCommands: true)
                    == .refused(ChatSlotAdmission.dormantRefusalText),
                "\(line.debugDescription)"
            )
        }
    }

    @Test("By default a dormant channel refuses /artifacts and /memory, as ACP does")
    func browsingCommandsAreRefusedByDefault() {
        for line in Self.browsingLines {
            #expect(
                ChatSlotAdmission.dormantAdmission(of: line, allowingBrowsingCommands: false)
                    == .refused(ChatSlotAdmission.dormantRefusalText),
                "\(line.debugDescription)"
            )
        }
        for line in Self.refusedLines where !Self.takeBackLines.contains(line) {
            #expect(
                ChatSlotAdmission.dormantAdmission(of: line, allowingBrowsingCommands: false)
                    == .refused(ChatSlotAdmission.dormantRefusalText),
                "\(line.debugDescription)"
            )
        }
    }

    @Test("The lines that take the slot back are admitted with and without the browsing commands")
    func theWayBackIsAlwaysAdmitted() {
        for allowingBrowsingCommands in [false, true] {
            for line in Self.takeBackLines {
                #expect(
                    ChatSlotAdmission.dormantAdmission(
                        of: line, allowingBrowsingCommands: allowingBrowsingCommands
                    ) == .admitted,
                    "\(line.debugDescription) \(allowingBrowsingCommands)"
                )
            }
        }
    }
}
