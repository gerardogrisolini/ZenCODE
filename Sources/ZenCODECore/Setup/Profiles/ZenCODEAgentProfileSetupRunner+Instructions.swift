//
//  ZenCODEAgentProfileSetupRunner+Instructions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEAgentProfileSetupRunner {
    /// The instructions of the agent being added or edited. With existing
    /// instructions it first asks whether to keep or edit them; Esc there
    /// throws `ZenCODESetupError.cancelled`, so the agent is left as it was.
    ///
    /// `recommendedInstructions` are those of the recommended profile the agent
    /// was created from. When they differ from the current ones (compared after
    /// trimming) the menu also offers `Use recommended instructions`: it shows
    /// the recommended text and asks for confirmation, with No as the default.
    /// Yes returns the recommended instructions, No keeps the current ones, Esc
    /// throws `ZenCODESetupError.cancelled`. Nothing is replaced without the
    /// confirmation.
    ///
    /// `selectChoice`, `confirmReplacement` and `write` replace the terminal in
    /// tests.
    static func promptInstructions(
        defaultValue: String?,
        recommendedInstructions: String? = nil,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        selectChoice: (
            String,
            [TerminalCheckboxMenuItem<AgentInstructionsEditChoice>],
            AgentInstructionsEditChoice
        ) -> AgentInstructionsEditChoice? = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        },
        confirmReplacement: (String, [TerminalCheckboxMenuItem<Bool>], Bool) -> Bool? = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        }
    ) throws -> String? {
        if let currentInstructions = defaultValue?.nilIfBlank {
            let recommended = differingRecommendedInstructions(
                current: currentInstructions,
                recommended: recommendedInstructions
            )
            write(
                """

                Current agent instructions:
                ---
                \(currentInstructions)
                ---

                """
            )

            let choices = instructionEditChoiceItems(
                hasExistingInstructions: true,
                offersRecommendedInstructions: recommended != nil
            )
            guard let choice = selectChoice(
                "Agent instructions",
                choices,
                AgentInstructionsEditChoice.keep
            ) else {
                throw ZenCODESetupError.cancelled
            }

            // What the chosen entry opens shows it in its top border.
            return try ZenCODESetupRunner.inSetupFrame(for: choice, in: choices) { () throws -> String? in
                switch choice {
                case .keep:
                    return defaultValue
                case .editInEditor:
                    return try editInstructionsInEditor(defaultValue: defaultValue)
                case .useRecommended:
                    guard let recommended else {
                        return defaultValue
                    }
                    write(
                        """

                        Recommended agent instructions:
                        ---
                        \(recommended)
                        ---

                        """
                    )
                    let replace = try promptYesNo(
                        "Replace the current instructions with the recommended ones?",
                        defaultValue: false,
                        selectOne: confirmReplacement
                    )
                    return replace ? recommended : defaultValue
                }
            }
        }

        return try editInstructionsInEditor(defaultValue: defaultValue)
    }

    static func instructionEditChoiceItems(
        hasExistingInstructions: Bool,
        offersRecommendedInstructions: Bool = false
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
        var items = [
            TerminalCheckboxMenuItem(
                value: AgentInstructionsEditChoice.keep,
                title: "Keep current instructions",
                detail: "leave the existing instructions unchanged"
            ),
            editItem
        ]
        if offersRecommendedInstructions {
            items.append(TerminalCheckboxMenuItem(
                value: .useRecommended,
                title: "Use recommended instructions",
                detail: "replace the current instructions with the recommended ones, after confirmation"
            ))
        }
        return items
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

    /// The terminal's foreground process group while an external editor owns
    /// it, so setup knows which terminal to take back afterwards.
    struct InstructionEditorTerminalOwnership: Equatable {
        let terminalFileDescriptor: Int32
        let editorProcessGroup: Int32
    }

    /// Whether launching the editor has to take the terminal from setup.
    ///
    /// Only a terminal editor needs it. macOS opens the file in TextEdit
    /// through `open -W -t`, which never reads the terminal, so that path keeps
    /// the terminal, and its job control, exactly as it was.
    static var instructionEditorTakesTerminal: Bool {
        #if os(macOS)
        return false
        #else
        return true
        #endif
    }

    /// Hands the terminal's foreground process group to the editor, so a
    /// terminal editor can set its modes and read keys while it runs.
    ///
    /// `Process` launches the child in a process group of its own
    /// (`POSIX_SPAWN_SETPGROUP`), which leaves the editor in a *background*
    /// group of the terminal: the kernel answers its first `tcsetattr`/`read`
    /// with `SIGTTOU`/`SIGTTIN`, and an editor that ignores those signals fails
    /// the read with `EIO` and exits (`Vim: Error reading input, exiting…`) as
    /// soon as it is interacted with, which setup then reports as a failed
    /// editor. A shell hands the foreground group to an interactive child for
    /// exactly this reason; setup does the same and takes it back in
    /// ``releaseTerminalOwnership(_:currentProcessGroup:setForegroundProcessGroup:)``.
    /// `SIGCONT` resumes an editor the kernel already stopped before the
    /// handover. `nil` means there was nothing to hand over.
    static func takeTerminalOwnership(
        forEditorProcessGroup editorProcessGroup: Int32,
        terminalFileDescriptor: Int32 = STDIN_FILENO,
        isTerminal: (Int32) -> Bool = {
            TerminalRawInput.isTerminalDevice(fileDescriptor: $0)
        },
        foregroundProcessGroup: (Int32) -> Int32 = { tcgetpgrp($0) },
        setForegroundProcessGroup: (Int32, Int32) -> Bool = {
            setTerminalForegroundProcessGroup($0, $1)
        },
        resumeProcessGroup: (Int32) -> Void = { _ = kill(-$0, SIGCONT) }
    ) -> InstructionEditorTerminalOwnership? {
        guard isTerminal(terminalFileDescriptor) else {
            return nil
        }
        // An editor that kept setup's process group already owns the terminal.
        guard foregroundProcessGroup(terminalFileDescriptor) != editorProcessGroup else {
            return nil
        }
        guard setForegroundProcessGroup(editorProcessGroup, terminalFileDescriptor) else {
            return nil
        }
        resumeProcessGroup(editorProcessGroup)
        return InstructionEditorTerminalOwnership(
            terminalFileDescriptor: terminalFileDescriptor,
            editorProcessGroup: editorProcessGroup
        )
    }

    /// Gives the terminal back to setup once the editor has exited.
    static func releaseTerminalOwnership(
        _ ownership: InstructionEditorTerminalOwnership?,
        currentProcessGroup: () -> Int32 = { getpgrp() },
        setForegroundProcessGroup: (Int32, Int32) -> Bool = {
            setTerminalForegroundProcessGroup($0, $1)
        }
    ) {
        guard let ownership else {
            return
        }
        _ = setForegroundProcessGroup(
            currentProcessGroup(),
            ownership.terminalFileDescriptor
        )
    }

    /// `tcsetpgrp` with `SIGTTOU` blocked: while the editor owns the terminal,
    /// setup itself is a background process group and the job-control signal of
    /// this call would stop it.
    static func setTerminalForegroundProcessGroup(
        _ processGroup: Int32,
        _ terminalFileDescriptor: Int32
    ) -> Bool {
        TerminalRawInput.withSIGTTOUBlocked {
            tcsetpgrp(terminalFileDescriptor, processGroup) == 0
        } ?? false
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
        // The editor runs in a process group of its own, so the terminal has to
        // be handed to it for as long as it runs; taking it back is what lets
        // setup read its own keys again. Both calls are no-ops without a
        // terminal (tests, `zen --setup` with redirected input).
        let terminalOwnership = instructionEditorTakesTerminal
            ? takeTerminalOwnership(forEditorProcessGroup: process.processIdentifier)
            : nil
        defer { releaseTerminalOwnership(terminalOwnership) }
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
