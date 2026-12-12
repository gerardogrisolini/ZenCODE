//
//  ZenCODESetupRunner+Prompting.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/06/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    // MARK: - Frame title

    /// Runs `body` with `title` in the top border of every menu and prompt it
    /// opens (see ``TerminalMenuFrame``): the screen the operator came from. A
    /// nested call replaces it for its own scope, and the outer title comes
    /// back when the scope ends.
    @discardableResult
    static func inSetupFrame<Value>(
        _ title: String,
        _ body: () throws -> Value
    ) rethrows -> Value {
        try TerminalMenuFrame.$title.withValue(title, operation: body)
    }

    /// The asynchronous form of the overload above.
    @discardableResult
    static func inSetupFrame<Value>(
        _ title: String,
        _ body: () async throws -> Value
    ) async rethrows -> Value {
        try await TerminalMenuFrame.$title.withValue(title) {
            try await body()
        }
    }

    /// Runs `body`, the code of the entry `choice` of a navigation menu, in a
    /// frame titled like that entry in `items`, so what it opens shows the
    /// entry that was chosen in its top border. The title comes from `items`,
    /// the very entries the menu showed. `body` keeps the inherited title when
    /// `items` has no entry for `choice`.
    @discardableResult
    static func inSetupFrame<Value: Hashable, Result>(
        for choice: Value,
        in items: [TerminalCheckboxMenuItem<Value>],
        _ body: () throws -> Result
    ) rethrows -> Result {
        guard let title = items.first(where: { $0.value == choice })?.title else {
            return try body()
        }
        return try inSetupFrame(title, body)
    }

    /// The asynchronous form of the overload above.
    @discardableResult
    static func inSetupFrame<Value: Hashable, Result>(
        for choice: Value,
        in items: [TerminalCheckboxMenuItem<Value>],
        _ body: () async throws -> Result
    ) async rethrows -> Result {
        guard let title = items.first(where: { $0.value == choice })?.title else {
            return try await body()
        }
        return try await inSetupFrame(title, body)
    }

    static func promptString(
        _ label: String,
        defaultValue: String?,
        allowEmpty: Bool,
        help: String? = nil
    ) throws -> String {
        while true {
            guard let value = TerminalCheckboxMenu.promptLine(
                // The frame title already says where the prompt comes from.
                title: "",
                prompt: label,
                defaultValue: defaultValue,
                allowEmpty: allowEmpty,
                help: help
            ) else {
                throw ZenCODESetupError.cancelled
            }
            if value.isEmpty, !allowEmpty {
                AgentOutput.standardError.writeString("\(label) is required. Enter ? for help.\n")
                continue
            }
            return value
        }
    }

    /// Prompts for a sensitive value (API key, token, authorization code) whose
    /// typed text must never be echoed to the terminal.
    ///
    /// Unlike ``promptString``, which uses the full TUI line editor and reflects
    /// every keystroke, this disables terminal echo via termios while a single
    /// line is read, so the secret stays hidden. Esc/EOF is treated as a cancel.
    static func promptSecret(
        _ label: String,
        allowEmpty: Bool,
        help: String? = nil
    ) throws -> String {
        while true {
            let helpHint = help != nil ? " (enter ? for help)" : ""
            AgentOutput.standardError.writeString("\(label)\(helpHint): ")
            guard let rawValue = SecretLineReader.read() else {
                AgentOutput.standardError.writeString("\n")
                throw ZenCODESetupError.cancelled
            }
            AgentOutput.standardError.writeString("\n")

            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value == "?", let help {
                AgentOutput.standardError.writeString("\(help)\n")
                continue
            }
            if value.isEmpty, !allowEmpty {
                AgentOutput.standardError.writeString("\(label) is required. Enter ? for help.\n")
                continue
            }
            return value
        }
    }

    static func promptYesNo(
        _ label: String,
        defaultValue: Bool,
        help: String? = nil,
        writeHelp: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        selectOne: (String, [TerminalCheckboxMenuItem<Bool>], Bool) -> Bool? = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        }
    ) throws -> Bool {
        if let help {
            writeHelp("\(help)\n")
        }
        let items = [
            TerminalCheckboxMenuItem(value: true, title: "Yes", detail: nil),
            TerminalCheckboxMenuItem(value: false, title: "No", detail: nil)
        ]
        guard let value = selectOne(label, items, defaultValue) else {
            throw ZenCODESetupError.cancelled
        }
        return value
    }

    static func promptMenuChoice<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected defaultValue: Value
    ) throws -> Value {
        guard let value = TerminalCheckboxMenu.selectOne(
            title: title,
            items: items,
            selected: defaultValue
        ) else {
            throw ZenCODESetupError.cancelled
        }
        return value
    }

    static func promptMenuSelection<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected defaultValues: Set<Value>,
        select: (String, [TerminalCheckboxMenuItem<Value>], Set<Value>) -> Set<Value>? = {
            TerminalCheckboxMenu.select(title: $0, items: $1, selected: $2)
        }
    ) throws -> Set<Value> {
        guard let values = select(title, items, defaultValues) else {
            throw ZenCODESetupError.cancelled
        }
        return values
    }

    // MARK: - Esc returns to the parent menu

    /// Runs the prompts of one step opened from a setup menu. Esc on one of
    /// them (`ZenCODESetupError.cancelled`) writes `cancellationMessage`, when
    /// there is one, and returns `nil`, so the caller opens its menu again
    /// with the step discarded. Every other error propagates.
    ///
    /// The caller must go back to a menu whose own Esc leads further up, never
    /// to the prompt that was cancelled: the terminal menus report Esc, Ctrl-C,
    /// `q` and the end of input alike, so repeating that prompt would loop
    /// forever on a closed input.
    @discardableResult
    static func returningToMenuOnCancel<Value>(
        _ cancellationMessage: String?,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        _ body: () throws -> Value
    ) throws -> Value? {
        do {
            return try body()
        } catch ZenCODESetupError.cancelled {
            if let cancellationMessage {
                write("\(cancellationMessage)\n\n")
            }
            return nil
        }
    }

    /// The asynchronous form of the overload above, for steps that await.
    @discardableResult
    static func returningToMenuOnCancel<Value>(
        _ cancellationMessage: String?,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        _ body: () async throws -> Value
    ) async throws -> Value? {
        do {
            return try await body()
        } catch ZenCODESetupError.cancelled {
            if let cancellationMessage {
                write("\(cancellationMessage)\n\n")
            }
            return nil
        }
    }

    /// Reports a setup section, or a quick setup step, that ended before
    /// completing, so setup can go back to the menu above with the changes of
    /// that pass discarded. Esc (`ZenCODESetupError.cancelled`) prints
    /// "<title> cancelled; changes not saved."; any other error prints
    /// "<title> failed: <description>" and "Changes not saved.", or, when the
    /// section acts immediately instead of staging its settings
    /// (`stagesSettings` is `false`), "Changes already applied are kept.". A
    /// `CancellationError`, or any error once the task is cancelled, is
    /// rethrown: the surrounding task is being torn down and setup must not
    /// go on.
    static func reportInterruptedSetupStep(
        _ error: any Error,
        title: String,
        stagesSettings: Bool = true,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) throws {
        if error is CancellationError || Task.isCancelled {
            throw error
        }
        if case ZenCODESetupError.cancelled? = error as? ZenCODESetupError {
            write("\n\(title) cancelled; changes not saved.\n\n")
        } else {
            let outcome = stagesSettings
                ? "Changes not saved."
                : "Changes already applied are kept."
            write("\n\(title) failed: \(error.localizedDescription)\n\(outcome)\n\n")
        }
    }


    static func printSetupSummary(
        manifest: AgentSettingsManifest,
        settingsWillBeWritten: Bool
    ) {
        // Linux transcribes Telegram voice messages with the files of
        // Telegram remote control; macOS needs none.
        #if os(Linux)
        let voiceMessageFilesInstalled = voiceMessageFilesAreInstalled(installation: .standard())
        #else
        let voiceMessageFilesInstalled = true
        #endif
        AgentOutput.standardError.writeString(
            setupSummaryText(
                manifest: manifest,
                settingsWillBeWritten: settingsWillBeWritten,
                agentsDetail: agentsSetupDetail(),
                voiceMessageFilesInstalled: voiceMessageFilesInstalled
            )
        )
    }

    /// The final setup summary, starting with a blank line and ending with a
    /// newline. Pure: `agentsDetail` and `voiceMessageFilesInstalled` are
    /// parameters so tests do not read the real support directory.
    /// `voiceMessageFilesInstalled` is `false` on Linux while the files that
    /// transcribe Telegram voice messages are not installed.
    static func setupSummaryText(
        manifest: AgentSettingsManifest,
        settingsWillBeWritten: Bool,
        agentsDetail: String,
        voiceMessageFilesInstalled: Bool = true
    ) -> String {
        let telegramStatus = manifest.telegram?.isEnabled == true ? "enabled" : "disabled"
        let voiceStatus: String
        if manifest.voice?.isConfigured != true {
            voiceStatus = "disabled"
        } else if voiceMessageFilesInstalled {
            voiceStatus = "enabled"
        } else {
            voiceStatus = "enabled, files not installed"
        }
        let voiceSummary = "\n  Voice-message transcription: \(voiceStatus)"
        let responseLanguageDetail = responseLanguageSetupDetail(manifest)
        let memoryEmbeddingDetail = memoryEmbeddingSetupDetail(manifest)

        return """

            Setup summary:
              Providers: \(manifest.providers.count)
              Models: \(manifest.models.count)
              Agents: \(agentsDetail)
              Response language: \(responseLanguageDetail)
              Memory embeddings: \(memoryEmbeddingDetail)
              Telegram remote control: \(telegramStatus)\(voiceSummary)
              Usage statistics: \(usageStatisticsSetupDetail(manifest))
              Diagnostic logging: \(diagnosticLoggingSetupDetail(manifest))

            Note: usage statistics and diagnostic logging apply to zen processes started from now on.

            Files:
              settings.json: \(settingsWillBeWritten ? "will be updated" : "unchanged")
              base support files: will be created if missing

            """
    }

    static func printResult(
        _ result: ZenFileResult,
        settingsWasWritten: Bool
    ) {
        if !result.createdFilenames.isEmpty {
            AgentOutput.standardError.writeString(
                "Created: \(result.createdFilenames.joined(separator: ", "))\n"
            )
        }
        if !result.preservedFilenames.isEmpty {
            AgentOutput.standardError.writeString(
                "Preserved: \(result.preservedFilenames.joined(separator: ", "))\n"
            )
        }
        if settingsWasWritten && !result.createdFilenames.contains(AgentSettingsManifestStore.settingsFilename) {
            AgentOutput.standardError.writeString("Updated: settings.json\n")
        }
    }
}

/// Reads a single line from stdin with terminal echo disabled, so typed secrets
/// are not reflected. When stdin is not an interactive terminal (piped input,
/// tests), masking is moot and a plain line read is used instead.
private enum SecretLineReader {
    static func read() -> String? {
        var settings = termios()
        guard tcgetattr(STDIN_FILENO, &settings) == 0 else {
            return Swift.readLine()
        }

        let original = settings
        settings.c_lflag &= ~tcflag_t(ECHO)
        settings.c_lflag |= tcflag_t(ECHONL)
        let didApply = tcsetattr(STDIN_FILENO, TCSANOW, &settings) == 0
        defer {
            if didApply {
                var restored = original
                tcsetattr(STDIN_FILENO, TCSANOW, &restored)
            }
        }
        return Swift.readLine()
    }
}
