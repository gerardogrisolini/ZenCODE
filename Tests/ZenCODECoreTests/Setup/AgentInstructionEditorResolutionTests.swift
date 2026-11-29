//
//  AgentInstructionEditorResolutionTests.swift
//  ZenCODECoreTests
//
//  The agent instructions are edited with an external editor. On Linux the
//  editor comes from `$VISUAL`/`$EDITOR` and is very often a bare name such as
//  `nano`, which `Process` would look up in the current directory: the editor
//  never started and the whole agent step failed. These tests pin the
//  resolution through `PATH`, with the filesystem replaced by a set of paths.
//

import Foundation
@testable import ZenCODECore
import Testing

@Suite
struct AgentInstructionEditorResolutionTests {
    private static let systemPaths = "/usr/local/bin:/usr/bin:/bin"

    private static func existing(_ paths: [String]) -> (String) -> Bool {
        let existingPaths = Set(paths)
        return { existingPaths.contains($0) }
    }

    private static func resolve(
        _ environment: [String: String],
        existing paths: String...
    ) -> ZenCODEAgentProfileSetupRunner.AgentInstructionEditorCommand {
        ZenCODEAgentProfileSetupRunner.resolvedInstructionEditorCommand(
            environment: environment,
            isExecutableFile: existing(paths)
        )
    }

    @Test
    func visualIsPreferredOverEditor() {
        let command = Self.resolve(
            ["VISUAL": "vim", "EDITOR": "nano", "PATH": Self.systemPaths],
            existing: "/usr/bin/vim", "/usr/bin/nano"
        )
        #expect(command.executable == "/usr/bin/vim")
        #expect(command.arguments.isEmpty)
    }

    @Test
    func bareEditorNameIsResolvedThroughPathVariable() {
        let command = Self.resolve(
            ["EDITOR": "nano", "PATH": "/opt/editors/bin:/usr/bin"],
            existing: "/opt/editors/bin/nano"
        )
        #expect(command.executable == "/opt/editors/bin/nano")
    }

    @Test
    func editorArgumentsAreKeptWithTheCommand() {
        let command = Self.resolve(
            ["EDITOR": "code --wait", "PATH": Self.systemPaths],
            existing: "/usr/bin/code"
        )
        #expect(command.executable == "/usr/bin/code")
        #expect(command.arguments == ["--wait"])
        #expect(command.displayName == "code --wait")
        #expect(command.displayText == "/usr/bin/code --wait")
    }

    @Test
    func editorWithAbsolutePathIsKept() {
        let command = Self.resolve(
            ["EDITOR": "/opt/ed/bin/ed", "PATH": Self.systemPaths],
            existing: "/opt/ed/bin/ed"
        )
        #expect(command.executable == "/opt/ed/bin/ed")
    }

    @Test
    func tildeIsExpanded() {
        let command = Self.resolve(
            ["EDITOR": "~/bin/ed", "PATH": Self.systemPaths],
            existing: ("~/bin/ed" as NSString).expandingTildeInPath
        )
        #expect(command.executable == ("~/bin/ed" as NSString).expandingTildeInPath)
    }

    @Test
    func blankVariablesFallBackToTheDefaultEditor() {
        let command = Self.resolve(
            ["VISUAL": "  ", "EDITOR": "\n", "PATH": Self.systemPaths],
            existing: "/usr/bin/vim"
        )
        #expect(command.executable == "/usr/bin/vim")
    }

    @Test
    func defaultEditorsAreTriedInOrder() {
        let command = Self.resolve(
            ["PATH": Self.systemPaths],
            existing: "/usr/bin/vi", "/usr/bin/nano"
        )
        #expect(command.executable == "/usr/bin/vi")
    }

    @Test
    func defaultEditorSkipsWhatTheSystemDoesNotHave() {
        let command = Self.resolve(
            ["PATH": Self.systemPaths],
            existing: "/usr/bin/nano"
        )
        #expect(command.executable == "/usr/bin/nano")
    }

    @Test
    func defaultSearchPathIsUsedWithoutPathVariable() {
        let command = Self.resolve([:], existing: "/usr/bin/vi")
        #expect(command.executable == "/usr/bin/vi")
    }

    @Test
    func unavailableEditorKeepsTheRequestedName() {
        let command = Self.resolve(
            ["EDITOR": "missing-editor", "PATH": Self.systemPaths],
            existing: "/usr/bin/vi"
        )
        #expect(command.executable == "missing-editor")
    }

    @Test
    func missingDefaultEditorsKeepTheFirstDefaultName() {
        let command = Self.resolve([:])
        #expect(command.executable == "vi")
    }

    @Test
    func notFoundEditorReportsAnActionableError() throws {
        let error = ZenCODEAgentProfileSetupError.instructionEditorNotFound("missing-editor")
        let description = try #require(error.errorDescription)
        #expect(description.contains("missing-editor"))
        #expect(description.contains("$VISUAL or $EDITOR"))
    }
}
