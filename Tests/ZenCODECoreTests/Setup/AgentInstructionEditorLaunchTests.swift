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

    /// A stand-in editor that replaces the file it is given with `content`, the
    /// way an operator saves the instructions and closes the editor.
    private static func makeEditor(
        in directory: URL,
        writing content: String
    ) throws -> ZenCODEAgentProfileSetupRunner.AgentInstructionEditorCommand {
        let editorURL = directory.appendingPathComponent("fake-editor.sh")
        try """
        #!/bin/sh
        printf '%s' '\(content)' > "$1"
        """.write(to: editorURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: editorURL.path
        )
        return ZenCODEAgentProfileSetupRunner.AgentInstructionEditorCommand(
            executable: editorURL.path,
            arguments: []
        )
    }

    @Test
    func editorContentBecomesTheInstructions() throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try Self.makeEditor(in: directory, writing: "Be brief.")

        let instructions = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
            defaultValue: "Older instructions",
            write: { _ in },
            editorCommand: editor
        )

        #expect(instructions == "Be brief.")
    }

    @Test
    func existingInstructionsAreShownToTheEditor() throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // The stand-in appends to the file instead of replacing it, so the
        // instructions the editor was opened on must still be there.
        let editorURL = directory.appendingPathComponent("appending-editor.sh")
        try """
        #!/bin/sh
        printf '%s' ' Kept.' >> "$1"
        """.write(to: editorURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: editorURL.path
        )

        let instructions = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
            defaultValue: "Existing.",
            write: { _ in },
            editorCommand: .init(executable: editorURL.path, arguments: [])
        )

        #expect(instructions == "Existing. Kept.")
    }

    @Test
    func blankEditorContentLeavesNoInstructions() throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try Self.makeEditor(in: directory, writing: "\n\n")

        let instructions = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
            defaultValue: nil,
            write: { _ in },
            editorCommand: editor
        )

        #expect(instructions == nil)
    }

    @Test
    func failingEditorReportsItsExitStatus() throws {
        let directory = try Self.makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editorURL = directory.appendingPathComponent("failing-editor.sh")
        try """
        #!/bin/sh
        exit 3
        """.write(to: editorURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: editorURL.path
        )

        var error: (any Error)?
        do {
            _ = try ZenCODEAgentProfileSetupRunner.editInstructionsInEditor(
                defaultValue: nil,
                write: { _ in },
                editorCommand: .init(executable: editorURL.path, arguments: [])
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
