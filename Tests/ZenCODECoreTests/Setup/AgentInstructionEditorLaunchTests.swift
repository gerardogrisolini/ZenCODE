//
//  AgentInstructionEditorLaunchTests.swift
//  ZenCODECoreTests
//
//  The instructions of an agent are edited in an external editor that setup
//  launches on a temporary file and waits for. On Linux this launch was never
//  exercised by a test, and it is the step that failed there. A shell script
//  stands in for the editor, so the whole launch-and-read-back path runs on
//  every platform.
//

import Foundation
@testable import ZenCODECore
import Testing

@Suite
struct AgentInstructionEditorLaunchTests {
    /// A directory of this test alone, removed when it ends.
    private static func makeScratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    /// A stand-in editor that runs `body`, with the instructions file as `$1`,
    /// the way an operator's editor is handed the file to edit.
    ///
    /// The script goes through ``ExecutableFixture``: a script this test process
    /// writes itself is sporadically rejected by `execve` with `ETXTBSY` ("Text
    /// file busy") when it is launched, because a child another test spawns in
    /// that window inherits the descriptor the write has not released yet.
    private static func makeEditor(
        in directory: URL,
        script body: String
    ) async throws -> ZenCODEAgentProfileSetupRunner.AgentInstructionEditorCommand {
        let editorURL = directory.appendingPathComponent("fake-editor.sh")
        try await ExecutableFixture.write("#!/bin/sh\n\(body)\n", to: editorURL)
        return ZenCODEAgentProfileSetupRunner.AgentInstructionEditorCommand(
            executable: editorURL.path,
            arguments: []
        )
    }

    @Test
    func editorContentBecomesTheInstructions() async throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try await Self.makeEditor(
            in: directory,
            script: "printf '%s' 'Be brief.' > \"$1\""
        )

        let instructions = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
            defaultValue: "Older instructions",
            write: { _ in },
            editorCommand: editor
        )

        #expect(instructions == "Be brief.")
    }

    @Test
    func existingInstructionsAreShownToTheEditor() async throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // The stand-in appends to the file instead of replacing it, so the
        // instructions the editor was opened on must still be there.
        let editor = try await Self.makeEditor(
            in: directory,
            script: "printf '%s' ' Kept.' >> \"$1\""
        )

        let instructions = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
            defaultValue: "Existing.",
            write: { _ in },
            editorCommand: editor
        )

        #expect(instructions == "Existing. Kept.")
    }

    @Test
    func blankEditorContentLeavesNoInstructions() async throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try await Self.makeEditor(
            in: directory,
            script: "printf '\\n\\n' > \"$1\""
        )

        let instructions = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
            defaultValue: nil,
            write: { _ in },
            editorCommand: editor
        )

        #expect(instructions == nil)
    }

    @Test
    func failingEditorReportsItsExitStatus() async throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try await Self.makeEditor(in: directory, script: "exit 3")

        var error: (any Error)?
        do {
            _ = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
                defaultValue: nil,
                write: { _ in },
                editorCommand: editor
            )
        } catch let thrown {
            error = thrown
        }

        let setupError = try #require(error as? ZenCODEAgentProfileSetupError)
        #expect(setupError.errorDescription?.contains("exited with status 3") == true)
    }

    @Test
    func unavailableEditorIsReportedBeforeLaunchingIt() {
        #expect(throws: ZenCODEAgentProfileSetupError.self) {
            _ = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
                defaultValue: nil,
                write: { _ in },
                editorCommand: .init(executable: "missing-editor", arguments: [])
            )
        }
    }
}
