//
//  AgentInstructionEditorTerminalOwnershipTests.swift
//  ZenCODECoreTests
//
//  A terminal editor only works when it is in the terminal's foreground process
//  group, and `Process` starts it in a group of its own. These tests pin the
//  handover setup makes around the editor without needing a real terminal.
//

import Testing
@testable import ZenCODECore

@Suite
struct AgentInstructionEditorTerminalOwnershipTests {
    private static let terminal = Int32(0)
    private static let editorProcessGroup = Int32(4242)

    @Test
    func redirectedInputHasNothingToHandOver() {
        var handovers: [(Int32, Int32)] = []
        let ownership = ZenCODEAgentProfileSetupRunner.takeTerminalOwnership(
            forEditorProcessGroup: Self.editorProcessGroup,
            terminalFileDescriptor: Self.terminal,
            isTerminal: { _ in false },
            foregroundProcessGroup: { _ in 1 },
            setForegroundProcessGroup: { group, fileDescriptor in
                handovers.append((group, fileDescriptor))
                return true
            },
            resumeProcessGroup: { _ in
                Issue.record("resumed a group it never handed the terminal to")
            }
        )

        #expect(ownership == nil)
        #expect(handovers.isEmpty)
    }

    @Test
    func anEditorThatKeptSetupProcessGroupNeedsNoHandover() {
        var handovers: [(Int32, Int32)] = []
        let ownership = ZenCODEAgentProfileSetupRunner.takeTerminalOwnership(
            forEditorProcessGroup: Self.editorProcessGroup,
            terminalFileDescriptor: Self.terminal,
            isTerminal: { _ in true },
            foregroundProcessGroup: { _ in Self.editorProcessGroup },
            setForegroundProcessGroup: { group, fileDescriptor in
                handovers.append((group, fileDescriptor))
                return true
            },
            resumeProcessGroup: { _ in
                Issue.record("resumed a group that already owned the terminal")
            }
        )

        #expect(ownership == nil)
        #expect(handovers.isEmpty)
    }

    @Test
    func theEditorGetsTheTerminalAndIsResumed() {
        var handovers: [(Int32, Int32)] = []
        var resumed: [Int32] = []
        let ownership = ZenCODEAgentProfileSetupRunner.takeTerminalOwnership(
            forEditorProcessGroup: Self.editorProcessGroup,
            terminalFileDescriptor: Self.terminal,
            isTerminal: { _ in true },
            foregroundProcessGroup: { _ in 7 },
            setForegroundProcessGroup: { group, fileDescriptor in
                handovers.append((group, fileDescriptor))
                return true
            },
            resumeProcessGroup: { resumed.append($0) }
        )

        #expect(ownership == ZenCODEAgentProfileSetupRunner.InstructionEditorTerminalOwnership(
            terminalFileDescriptor: Self.terminal,
            editorProcessGroup: Self.editorProcessGroup
        ))
        #expect(handovers.map(\.0) == [Self.editorProcessGroup])
        #expect(handovers.map(\.1) == [Self.terminal])
        // The kernel may have stopped the editor just before the handover.
        #expect(resumed == [Self.editorProcessGroup])
    }

    @Test
    func aFailedHandoverLeavesTheTerminalAlone() {
        var resumed: [Int32] = []
        let ownership = ZenCODEAgentProfileSetupRunner.takeTerminalOwnership(
            forEditorProcessGroup: Self.editorProcessGroup,
            terminalFileDescriptor: Self.terminal,
            isTerminal: { _ in true },
            foregroundProcessGroup: { _ in 7 },
            setForegroundProcessGroup: { _, _ in false },
            resumeProcessGroup: { resumed.append($0) }
        )

        #expect(ownership == nil)
        #expect(resumed.isEmpty)
    }

    @Test
    func setupTakesTheTerminalBackAfterTheEditorExits() {
        var handovers: [(Int32, Int32)] = []
        ZenCODEAgentProfileSetupRunner.releaseTerminalOwnership(
            .init(
                terminalFileDescriptor: Self.terminal,
                editorProcessGroup: Self.editorProcessGroup
            ),
            currentProcessGroup: { 7 },
            setForegroundProcessGroup: { group, fileDescriptor in
                handovers.append((group, fileDescriptor))
                return true
            }
        )

        #expect(handovers.map(\.0) == [7])
        #expect(handovers.map(\.1) == [Self.terminal])
    }

    @Test
    func releasingWithoutOwnershipTouchesNoTerminal() {
        ZenCODEAgentProfileSetupRunner.releaseTerminalOwnership(
            nil,
            currentProcessGroup: { 7 },
            setForegroundProcessGroup: { _, _ in
                Issue.record("changed the foreground group without an ownership")
                return true
            }
        )
    }

    @Test
    func onlyATerminalEditorTakesTheTerminal() {
        #if os(macOS)
        // TextEdit is opened through `open -W -t`, which never reads the
        // terminal: macOS keeps its terminal and job control untouched.
        #expect(ZenCODEAgentProfileSetupRunner.instructionEditorTakesTerminal == false)
        #else
        #expect(ZenCODEAgentProfileSetupRunner.instructionEditorTakesTerminal == true)
        #endif
    }
}
