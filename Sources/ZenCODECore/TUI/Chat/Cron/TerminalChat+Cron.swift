//
//  TerminalChat+Cron.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ZenCODERuntime

/// `/cron`: schedules headless prompts in the user's crontab.
///
/// ZenCODE owns one marked block of the crontab (see `ZenCrontabDocument`);
/// every other line is preserved verbatim. Results are never collected by
/// ZenCODE: cron mails each job's output, so the only delivery setting is the
/// block's `MAILTO`.
///
/// A line written by `/cron add` runs `zen`, which cron finds on the block's
/// `PATH=`. On macOS that `zen` moves the run into the login session of the user
/// (`ZenCronSession`).
extension TerminalChat {
    nonisolated static let cronUsageMessage =
        "Usage: /cron [list] | add [-json] [-agent <name>] <schedule> [-f <path>] <prompt> | remove <n> | run <n> | mailto [address|none|default]\n"

    /// `/cron`, run by the ``ChannelCronCommand`` the other channels share. The
    /// report of a `/cron run` arrives later, on the path every transcript
    /// message takes: it interrupts a live tool block and is held back while a
    /// consent card is open. Known limit: a report arriving while another slash
    /// command reads interactive input is printed among that command's prompts.
    func handleCronCommand(_ command: String) async {
        await cronCommand.run(
            command,
            controller: chatSession,
            writer: ChannelCommandWriter(terminal: renderCoordinator)
        )
    }

    // MARK: - Parsing and validation

    /// Splits `text` into its first whitespace-delimited token and the rest
    /// (without its leading whitespace). The rest keeps its inner line breaks.
    nonisolated static func cronSplitLeadingToken(
        _ text: String
    ) -> (token: String, remainder: String) {
        let trimmed = text.drop(while: \.isWhitespace)
        let token = trimmed.prefix(while: { !$0.isWhitespace })
        let remainder = trimmed.dropFirst(token.count).drop(while: \.isWhitespace)
        return (String(token), String(remainder))
    }

    /// Splits the arguments of `add` into output format, agent, schedule
    /// text, optional prompt file and prompt text.
    ///
    /// A leading `-json` token (exact and case-sensitive) selects JSONL
    /// output; only the token right after `add` is the option, so
    /// `@daily -json report` is a text job whose prompt is `-json report`.
    /// `json`, `JSON` and `-JSON` are not the option: they are schedule or
    /// prompt text like any other token.
    ///
    /// `-agent <name>` (exact and case-sensitive) is the option only as the
    /// token right after `add`, or after `-json` when present; anywhere else it
    /// is schedule or prompt text. `--agent` is the CLI flag of `zen`, not an
    /// option of `/cron add`. The name is quoted like the path of `-f`.
    /// The schedule is then the first token when it starts with `@`, otherwise
    /// the first five tokens.
    ///
    /// `-f <path>` (exact and case-sensitive) is the option only as the first
    /// token right after the schedule; anywhere else it is prompt text. The
    /// path is one whitespace-delimited token, or text wrapped in `'…'` or
    /// `"…"` (which may contain spaces; there are no escape sequences, and the
    /// closing quote must be followed by whitespace or the end). The prompt is
    /// the rest, possibly empty: whether that is acceptable is up to the caller.
    ///
    /// Returns `nil` when there are too few tokens for a schedule, when the
    /// value after `-agent` or `-f` is missing, or when its quote is
    /// unterminated or is followed by other characters.
    nonisolated static func parseCronAddArguments(
        _ arguments: String
    ) -> (
        schedule: String,
        prompt: String,
        outputFormat: ZenCronJobCommand.OutputFormat,
        promptFile: String?,
        agentName: String?
    )? {
        var outputFormat = ZenCronJobCommand.OutputFormat.text
        var scheduleArguments = arguments
        let leading = cronSplitLeadingToken(arguments)
        if leading.token == cronJSONOption {
            outputFormat = .jsonl
            scheduleArguments = leading.remainder
        }

        var agentName: String?
        let agentOption = cronSplitLeadingToken(scheduleArguments)
        if agentOption.token == cronAgentOption {
            guard let agent = cronSplitQuotableValue(agentOption.remainder) else { return nil }
            agentName = agent.value
            scheduleArguments = agent.remainder
        }

        let first = cronSplitLeadingToken(scheduleArguments)
        guard !first.token.isEmpty else { return nil }
        let schedule: String
        var remainder: String
        if first.token.hasPrefix("@") {
            schedule = first.token
            remainder = first.remainder
        } else {
            var fields: [String] = []
            remainder = scheduleArguments
            while fields.count < 5 {
                let next = cronSplitLeadingToken(remainder)
                guard !next.token.isEmpty else { return nil }
                fields.append(next.token)
                remainder = next.remainder
            }
            schedule = fields.joined(separator: " ")
        }

        let option = cronSplitLeadingToken(remainder)
        guard option.token == cronPromptFileOption else {
            return (schedule, remainder, outputFormat, nil, agentName)
        }
        guard let file = cronSplitQuotableValue(option.remainder) else { return nil }
        return (schedule, file.remainder, outputFormat, file.value, agentName)
    }

    /// Splits the text after `-agent` or `-f` into the value and the rest
    /// (without its leading whitespace). `nil` when the value is missing, or
    /// when a quote is unterminated or is followed by a character other than
    /// whitespace.
    ///
    /// Scanned on Unicode scalars, like the stored command: a combining mark
    /// after a closing quote must not merge with it.
    private nonisolated static func cronSplitQuotableValue(
        _ text: String
    ) -> (value: String, remainder: String)? {
        let scalars = text.unicodeScalars
        guard let opening = scalars.first else { return nil }
        guard opening == "'" || opening == "\"" else {
            let token = cronSplitLeadingToken(text)
            return (token.token, token.remainder)
        }

        let body = scalars.dropFirst()
        guard let closing = body.firstIndex(of: opening) else { return nil }
        let after = body[body.index(after: closing)...]
        if let next = after.first, !next.properties.isWhitespace {
            return nil
        }
        return (
            String(body[..<closing]),
            String(after.drop(while: { $0.properties.isWhitespace }))
        )
    }

    /// The option right after `add` that schedules a JSONL job.
    nonisolated static let cronJSONOption = "-json"

    /// The option right after the schedule that reads the prompt from a file.
    nonisolated static let cronPromptFileOption = "-f"

    /// The option before the schedule that names the agent profile of the job.
    nonisolated static let cronAgentOption = "-agent"

    /// The `-agent` value as it will be stored: trimmed, on a single line,
    /// and naming an existing profile by ID or name with the same case- and
    /// diacritic-insensitive match as `zen --agent`, so a job that would fail
    /// at every run is refused. The name is kept as typed, not replaced by the
    /// profile's name.
    nonisolated static func validatedCronAgentName(
        _ name: String,
        availableAgents: [AgentProfile]
    ) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = TextUtilities.normalizedLookupValue(trimmed)
        // A line break would split the crontab line.
        let exists = !normalized.isEmpty
            && !trimmed.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" })
            && availableAgents.contains { agent in
                TextUtilities.normalizedLookupValue(agent.id) == normalized
                    || TextUtilities.normalizedLookupValue(agent.name) == normalized
            }
        guard exists else {
            throw AgentConfigurationError.unknownAgent(trimmed, availableAgents.map(\.displayName))
        }
        return trimmed
    }

    /// The prompt as it will be stored: trimmed, non-empty, on a single line.
    nonisolated static func validatedCronPrompt(_ prompt: String) throws -> String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ZenCrontabError.invalidPrompt(reason: "the prompt is empty")
        }
        // Scalars, not Characters: "\r\n" is a single Character that equals
        // neither "\r" nor "\n".
        guard !trimmed.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) else {
            throw ZenCrontabError.invalidPrompt(reason: "it contains a line break")
        }
        return trimmed
    }

    /// The prompt file path as it will be stored: on a single line. Line
    /// breaks would split the crontab line. That the file exists and is
    /// readable is checked separately, with `ZenCODEPromptFile.read(path:)`.
    nonisolated static func validatedCronPromptFile(_ path: String) throws -> String {
        guard !path.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) else {
            throw ZenCrontabError.invalidPromptFile(reason: "its path contains a line break")
        }
        return path
    }

    /// A directory of the job as it will be stored: on a single line. Nobody
    /// types it in the command, but a folder name can hold a line break, which
    /// would add lines to the crontab.
    nonisolated static func validatedCronDirectory(_ path: String) throws -> String {
        guard !path.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) else {
            throw ZenCrontabError.invalidDirectory(reason: "its path contains a line break")
        }
        return path
    }

    // MARK: - Rendering

    /// Lines of standard error quoted at the end of a `/cron run` report.
    nonisolated static let cronRunStderrLineLimit = 20

    nonisolated static func renderCronRunReport(
        number: Int,
        outcome: ZenCronRunOutcome,
        outputFormat: ZenCronJobCommand.OutputFormat
    ) -> String {
        var lines: [String] = []
        if outcome.wasTerminated {
            lines.append("Scheduled prompt #\(number) was terminated.")
        } else {
            lines.append(
                "Scheduled prompt #\(number) finished in \(cronRunDurationDescription(outcome.duration))"
                    + " with exit status \(outcome.exitStatus)."
            )
        }

        switch outputFormat {
        case .jsonl:
            switch ZenCronRunReport.extract(stdout: outcome.stdout) {
            case let .completed(text):
                lines.append("Result:\n\(text)")
            case let .failed(category, message):
                lines.append("Error (\(category)): \(message)")
            case .noResult:
                lines.append("No JSONL result on stdout.")
            }
        case .text:
            let text = outcome.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append(text.isEmpty ? "No output on stdout." : "Result:\n\(text)")
        }

        if !outcome.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Split on `\n` only, like the JSONL reader: a `\r\n` stays one
            // line. Trailing empty lines carry nothing worth quoting.
            var stderrLines = outcome.stderr.utf8
                .split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            while stderrLines.last?.isEmpty == true {
                stderrLines.removeLast()
            }
            lines.append("stderr (last \(cronRunStderrLineLimit) lines):")
            lines.append(contentsOf: stderrLines.suffix(cronRunStderrLineLimit))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Seconds with one decimal (`12.3s`), rounded half up with integer
    /// arithmetic so the text never depends on floating-point formatting.
    nonisolated static func cronRunDurationDescription(_ duration: Duration) -> String {
        let (seconds, attoseconds) = max(duration, .zero).components
        let attosecondsPerTenth: Int64 = 100_000_000_000_000_000
        let tenths = seconds * 10 + (attoseconds + attosecondsPerTenth / 2) / attosecondsPerTenth
        return "\(tenths / 10).\(tenths % 10)s"
    }

    nonisolated static func cronMailToDescription(_ mailTo: String?) -> String {
        guard let mailTo else {
            return "not set (cron default: local mailbox of the crontab owner)"
        }
        return mailTo.isEmpty ? "\"\" (mail disabled)" : mailTo
    }

    nonisolated static func renderCronList(_ document: ZenCrontabDocument) -> String {
        var lines = [
            "Scheduled prompts — MAILTO: \(cronMailToDescription(document.block?.mailTo))"
        ]

        let items = document.block?.items ?? []
        if items.isEmpty {
            lines.append("No scheduled prompts. Use /cron add <schedule> <prompt>.")
        }
        for (offset, item) in items.enumerated() {
            let number = offset + 1
            switch item {
            case let .entry(entry):
                if let job = entry.job {
                    let output = job.outputFormat == .jsonl ? "JSONL" : "text"
                    var line = "  \(number). \(entry.schedule) · agent: \(job.agentName ?? "default")"
                        + " · dir: \(job.workingDirectory) · output: \(output)"
                    if let promptFile = job.promptFile {
                        line += " · file: \(promptFile)"
                    }
                    if let prompt = job.prompt {
                        line += " · prompt: \(prompt)"
                    }
                    lines.append(line)
                } else {
                    lines.append(
                        "  \(number). \(entry.schedule) · command: \(entry.cronCommand)"
                    )
                }
            case let .unrecognized(line):
                lines.append("  \(number). (unrecognized) \(line)")
            }
        }

        lines.append(
            "Results are mailed by cron; set the recipient with /cron mailto <address>."
        )
        return lines.joined(separator: "\n") + "\n"
    }
}
