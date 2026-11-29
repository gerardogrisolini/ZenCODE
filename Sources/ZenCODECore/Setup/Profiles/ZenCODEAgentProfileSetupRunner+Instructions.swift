//
//  ZenCODEAgentProfileSetupRunner+Instructions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Dispatch
import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEAgentProfileSetupRunner {
    /// The instructions of the agent being added or edited. With existing
    /// instructions it first asks whether to keep or edit them; Esc there
    /// throws `ZenCODESetupError.cancelled`, so the agent is left as it was.
    /// `selectChoice` and `write` replace the terminal in tests.
    static func promptInstructions(
        defaultValue: String?,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        selectChoice: (
            String,
            [TerminalCheckboxMenuItem<AgentInstructionsEditChoice>],
            AgentInstructionsEditChoice
        ) -> AgentInstructionsEditChoice? = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        }
    ) throws -> String? {
        if let currentInstructions = defaultValue?.nilIfBlank {
            write(
                """

                Current agent instructions:
                ---
                \(currentInstructions)
                ---

                """
            )

            guard let choice = selectChoice(
                "Agent instructions",
                instructionEditChoiceItems(hasExistingInstructions: true),
                AgentInstructionsEditChoice.keep
            ) else {
                throw ZenCODESetupError.cancelled
            }

            switch choice {
            case .keep:
                return defaultValue
            case .editInEditor:
                return try editInstructionsInEditor(defaultValue: defaultValue)
            }
        }

        return try editInstructionsInEditor(defaultValue: defaultValue)
    }

    static func instructionEditChoiceItems(
        hasExistingInstructions: Bool
    ) -> [TerminalCheckboxMenuItem<AgentInstructionsEditChoice>] {
        let editorName = instructionEditorDisplayName()
        let editorCommand = instructionEditorCommand()
        let editItem = TerminalCheckboxMenuItem(
            value: AgentInstructionsEditChoice.editInEditor,
            title: hasExistingInstructions ? "Edit in \(editorName)" : "Enter in \(editorName)",
            detail: "opens a temporary text file with \(editorCommand.displayText)"
        )
        guard hasExistingInstructions else {
            return [editItem]
        }
        return [
            TerminalCheckboxMenuItem(
                value: .keep,
                title: "Keep current instructions",
                detail: "leave the existing instructions unchanged"
            ),
            editItem
        ]
    }

    /// Editors tried, in order, when neither `$VISUAL` nor `$EDITOR` names one.
    /// `vi` is the POSIX default; `vim` and `nano` cover the systems that ship
    /// one of them without `vi`.
    static let defaultInstructionEditors = ["vi", "vim", "nano"]

    /// Search path used when the environment carries no `PATH`: the standard
    /// system directories of a Linux installation.
    static let instructionEditorFallbackSearchPath = "/usr/local/bin:/usr/bin:/bin"

    static func instructionEditorCommand() -> AgentInstructionEditorCommand {
        #if os(macOS)
        // `open -W -t` waits for TextEdit to quit and reuses the default text
        // editor, which is the macOS-native way to edit a temp file.
        return AgentInstructionEditorCommand(
            executable: "/usr/bin/open",
            arguments: ["-W", "-t"]
        )
        #else
        // Linux has no `open -t`. Resolve the editor from the environment, the
        // way other CLI tools do: $VISUAL first, then $EDITOR, then the first
        // available default editor.
        return resolvedInstructionEditorCommand(environment: ProcessInfo.processInfo.environment)
        #endif
    }

    /// The editor named by `$VISUAL`, then by `$EDITOR`, then the first entry
    /// of ``defaultInstructionEditors`` that the system has.
    ///
    /// The name is resolved to an absolute path through `PATH`: `Process`
    /// launches `executableURL` as it is given, so a bare name such as `nano`
    /// would be looked up in the current directory and the editor would never
    /// start (on Linux this made the agent instructions unusable, because the
    /// `vi` fallback failed and took the whole agent step down with it). A
    /// value may carry arguments (`code --wait`), which stay with the command.
    /// A name that no directory of `PATH` provides is returned as requested, so
    /// the caller can name it in its error. `isExecutableFile` replaces the
    /// filesystem in tests.
    static func resolvedInstructionEditorCommand(
        environment: [String: String],
        isExecutableFile: (String) -> Bool = {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    ) -> AgentInstructionEditorCommand {
        let searchPathValue = environment["PATH"]
        let requestedEditor = environment["VISUAL"]?.nilIfBlank
            ?? environment["EDITOR"]?.nilIfBlank

        if let requestedEditor {
            let parts = requestedEditor
                .split(separator: " ", omittingEmptySubsequences: true)
                .map(String.init)
            let name = parts.first ?? requestedEditor
            return AgentInstructionEditorCommand(
                executable: existingExecutable(
                    named: name,
                    searchPathValue: searchPathValue,
                    isExecutableFile: isExecutableFile
                ) ?? name,
                arguments: Array(parts.dropFirst())
            )
        }

        for candidate in defaultInstructionEditors {
            if let resolved = existingExecutable(
                named: candidate,
                searchPathValue: searchPathValue,
                isExecutableFile: isExecutableFile
            ) {
                return AgentInstructionEditorCommand(executable: resolved, arguments: [])
            }
        }

        return AgentInstructionEditorCommand(
            executable: defaultInstructionEditors[0],
            arguments: []
        )
    }

    /// The absolute path of `name` when the system provides that executable:
    /// `name` itself for a path that already carries a directory (with `~`
    /// expanded), otherwise the first match among the directories of
    /// `searchPathValue`. `nil` when nothing matches.
    static func existingExecutable(
        named name: String,
        searchPathValue: String?,
        isExecutableFile: (String) -> Bool
    ) -> String? {
        let expanded = (name as NSString).expandingTildeInPath
        guard !expanded.contains("/") else {
            return isExecutableFile(expanded) ? expanded : nil
        }

        for directory in instructionEditorSearchDirectories(searchPathValue) {
            let candidate = directory.hasSuffix("/")
                ? "\(directory)\(expanded)"
                : "\(directory)/\(expanded)"
            if isExecutableFile(candidate) {
                return candidate
            }
        }
        return nil
    }

    static func instructionEditorSearchDirectories(_ searchPathValue: String?) -> [String] {
        let rawValue = searchPathValue?.nilIfBlank ?? instructionEditorFallbackSearchPath
        return rawValue
            .split(separator: ":", omittingEmptySubsequences: true)
            .map(String.init)
    }

    /// User-facing label for the editor that ``instructionEditorCommand`` will
    /// launch ("TextEdit" on macOS, the resolved $VISUAL/$EDITOR on Linux).
    static func instructionEditorDisplayName() -> String {
        #if os(macOS)
        return "TextEdit"
        #else
        return instructionEditorCommand().displayName
        #endif
    }

    static func editInstructionsInEditor(
        defaultValue: String?,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        editorCommand: AgentInstructionEditorCommand = instructionEditorCommand()
    ) throws -> String? {
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: editorCommand.executable) else {
            throw ZenCODEAgentProfileSetupError.instructionEditorNotFound(
                editorCommand.displayText
            )
        }
        let fileURL = fileManager.temporaryDirectory
            .appendingPathComponent("ZenCODE-agent-instructions-\(UUID().uuidString).md")
        try (defaultValue ?? "").write(to: fileURL, atomically: true, encoding: .utf8)
        defer {
            try? fileManager.removeItem(at: fileURL)
        }

        write(
            "Opening \(editorCommand.displayText). Save and close the editor to continue.\n"
        )

        let exitSignal = DispatchSemaphore(value: 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: editorCommand.executable)
        process.arguments = editorCommand.arguments + [fileURL.path]
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        // Assign the termination handler before run() so a process that exits
        // immediately (or that was already terminated) is still observed.
        process.terminationHandler = { _ in
            exitSignal.signal()
        }
        do {
            try process.run()
        } catch {
            throw ZenCODEAgentProfileSetupError.instructionEditorLaunchFailed(
                editorCommand.displayText,
                error.localizedDescription
            )
        }
        try awaitEditorExit(process, exitSignal: exitSignal)
        guard process.terminationStatus == 0 else {
            throw ZenCODEAgentProfileSetupError.instructionEditorFailed(
                editorCommand.displayText,
                process.terminationStatus
            )
        }

        let editedInstructions = try String(contentsOf: fileURL, encoding: .utf8)
        return editedInstructions.nilIfBlank
    }

    /// Blocks until `process` exits, but polls cooperative cancellation so an
    /// editor left open cannot hold the setup run forever.
    ///
    /// `Process.waitUntilExit()` would block the cooperative worker that runs
    /// the (otherwise synchronous) agent setup flow indefinitely. Instead the
    /// termination handler (assigned by the caller before `run()`) signals
    /// `exitSignal`; if the surrounding task is cancelled, the editor is
    /// terminated and the wait unwinds with `CancellationError`. The synchronous
    /// public setup entry points are preserved, so this stays a blocking call
    /// that is at least interruptible.
    static func awaitEditorExit(
        _ process: Process,
        exitSignal: DispatchSemaphore
    ) throws {
        while exitSignal.wait(timeout: .now() + .milliseconds(100)) != .success {
            if Task.isCancelled {
                process.terminate()
                // Drain the signal once the termination handler fires so the
                // semaphore is not left counting against a later caller.
                _ = exitSignal.wait(timeout: .now() + .seconds(2))
                throw CancellationError()
            }
        }
    }

}
