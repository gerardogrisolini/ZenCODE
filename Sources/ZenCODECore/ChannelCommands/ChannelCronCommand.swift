//
//  ChannelCronCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  `/cron` for the channels that run it without a terminal (the macOS app):
//  the terminal's subcommands, validations, and reports on the user's
//  crontab, with the `/cron run` report delivered when the job ends.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// `/cron`, in the terminal and in the other channels.
///
/// It runs `list`, `add`, `remove`, `run`, and `mailto` on the
/// ZenCODE block of the user's crontab, whose other lines are kept verbatim.
/// `add` schedules the prompt in the working directory of the session that
/// runs the command, and validates `-agent` against that session's agent
/// profiles. Nothing is asked: the command takes no interaction.
///
/// `run` starts the entry the way cron would and returns at once: its report
/// goes to the sink of the line that started it when the job ends, and at
/// most one runs at a time per instance. A channel keeps one instance for as
/// long as it lives and calls ``cancelActiveRun()`` when it ends.
@ChatSessionActor
public final class ChannelCronCommand {
    /// `/cron` as the terminal and the app declare it.
    public nonisolated static let descriptor = ChatCommandDescriptor(
        command: "/cron",
        summary: "schedule prompts with crontab: list, add, remove, run, mailto",
        help: """
        /cron [list]                                                       List the prompts scheduled in your crontab
        /cron add [-json] [-agent <name>] <schedule> [-f <path>] <prompt>  Schedule a headless prompt that runs in the working directory of this session (five cron fields or an @alias); -json mails JSONL instead of text; -agent runs it with that agent profile (default: Developer); -f reads the prompt from a file (absolute path)
        /cron remove <n>                                                   Remove scheduled prompt number n
        /cron run <n>                                                      Run scheduled prompt number n now
        /cron mailto [address|none|default]                                Show or set where cron mails results (none disables mail)
        """,
        scope: .channel
    )

    /// Reads and replaces the user's crontab.
    let crontabClient: any CrontabClient
    /// Runs a scheduled prompt at once for `/cron run`.
    let jobRunner: any CronJobRunning
    /// Finds the `zen` that cron will start, given the `PATH` of the ZenCODE
    /// block, for `/cron add`.
    let zenLocator: @Sendable (String) -> String?
    /// What `/cron add` tells about the signature of that `zen`, if anything.
    let zenWarning: @Sendable (String) -> String?
    /// The `/cron run` in flight. Only its own task clears it, once the
    /// report is sent; ``cancelActiveRun()`` cancels the task without
    /// clearing it.
    private var activeRun: (number: Int, task: Task<Void, Never>)?

    /// A command on the user's crontab, the system's cron environment, and
    /// the installed `zen`.
    public nonisolated convenience init() {
        self.init(
            crontabClient: SystemCrontabClient(),
            jobRunner: SystemCronJobRunner(),
            zenLocator: { ZenCronJobCommand.locateZen(onPath: $0) },
            zenWarning: { ZenCronJobCommand.signatureWarning(forZenAt: $0) }
        )
    }

    /// A command on the given seams; tests install stand-ins so no command
    /// reads or writes the real crontab, launches a job, or depends on what
    /// is installed on the machine.
    package nonisolated init(
        crontabClient: any CrontabClient,
        jobRunner: any CronJobRunning,
        zenLocator: @escaping @Sendable (String) -> String?,
        zenWarning: @escaping @Sendable (String) -> String?
    ) {
        self.crontabClient = crontabClient
        self.jobRunner = jobRunner
        self.zenLocator = zenLocator
        self.zenWarning = zenWarning
    }

    /// The number of the `/cron run` in flight; `nil` when none runs.
    public var activeRunNumber: Int? {
        activeRun?.number
    }

    /// Ends the `/cron run` in flight, if any, terminating its job; its
    /// report is not sent. For the channel's teardown.
    public func cancelActiveRun() {
        activeRun?.task.cancel()
    }

    /// Runs `line`, a `/cron` line, for the session of `controller`: what it
    /// shows goes to `output`, in order, and so does the report of a
    /// `/cron run`, later, when its job ends.
    public func run(
        _ line: String,
        controller: ChatSessionController,
        output: @escaping ChannelCommandOutputSink
    ) async {
        await run(line, controller: controller, writer: ChannelCommandWriter(output: output))
    }

    func run(_ line: String, controller: ChatSessionController, writer: ChannelCommandWriter) async {
        let arguments = ChatCommandRegistry.arguments(
            from: line.trimmingCharacters(in: .whitespacesAndNewlines),
            commandPrefix: Self.descriptor.command
        )
        let (subcommand, remainder) = TerminalChat.cronSplitLeadingToken(arguments)

        do {
            switch subcommand.lowercased() {
            case "", "list":
                guard remainder.isEmpty else {
                    await writer.failure(TerminalChat.cronUsageMessage)
                    return
                }
                await writer.message(TerminalChat.renderCronList(try await readDocument(writer: writer)))
            case "add":
                try await addEntry(arguments: remainder, controller: controller, writer: writer)
            case "remove":
                try await removeEntry(arguments: remainder, writer: writer)
            case "run":
                try await runEntry(arguments: remainder, writer: writer)
            case "mailto":
                try await mailTo(arguments: remainder, writer: writer)
            default:
                await writer.failure(TerminalChat.cronUsageMessage)
            }
        } catch {
            await writer.failure("ZenCODE: \(error.localizedDescription)")
        }
    }

    // MARK: - Subcommands

    private func addEntry(
        arguments: String,
        controller: ChatSessionController,
        writer: ChannelCommandWriter
    ) async throws {
        guard let parsed = TerminalChat.parseCronAddArguments(arguments) else {
            await writer.failure(TerminalChat.cronUsageMessage)
            return
        }
        // Schedule, prompt, prompt file, agent, and directories are validated
        // before the crontab is read, so a rejected command never touches it.
        let schedule = try ZenCronSchedule(parsing: parsed.schedule)
        // With `-f` the prompt is an optional instruction; without it, required.
        let prompt: String?
        if parsed.promptFile != nil,
           parsed.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            prompt = nil
        } else {
            prompt = try TerminalChat.validatedCronPrompt(parsed.prompt)
        }
        // Only the path is stored: cron reads the file at every run, so it is
        // checked here once, to refuse a job that could never start.
        let promptFile: String?
        if let path = parsed.promptFile {
            promptFile = try TerminalChat.validatedCronPromptFile(path)
            _ = try ZenCODEPromptFile.read(path: path)
        } else {
            promptFile = nil
        }
        // Only `-agent` names the agent; the agent selected in the session is
        // never used.
        let agentName: String?
        if let requested = parsed.agentName {
            agentName = try TerminalChat.validatedCronAgentName(
                requested,
                availableAgents: controller.availableAgents()
            )
        } else {
            agentName = nil
        }
        let job = ZenCronJobCommand(
            executable: ZenCronJobCommand.zenExecutable,
            supportDirectory: try ProcessInfo.processInfo
                .environment[AppStorageDirectory.supportDirectoryEnvironmentKey]?.nilIfBlank
                .map(TerminalChat.validatedCronDirectory),
            agentName: agentName,
            workingDirectory: try TerminalChat.validatedCronDirectory(controller.workingDirectory.path),
            outputFormat: parsed.outputFormat,
            promptFile: promptFile,
            prompt: prompt
        )

        var document = try await readDocument(writer: writer)
        // cron finds `zen` through the block's `PATH=`; refuse to schedule a
        // job that it could not start.
        let path = document.effectivePath
        guard let zenPath = zenLocator(path) else {
            throw ZenCrontabError.zenNotOnPath(path: path)
        }
        document.appendEntry(schedule: schedule, job: job)
        try await writeDocument(document)

        let items = document.block?.items ?? []
        var message = "Scheduled prompt #\(items.count) added:\n"
        if case let .entry(entry)? = items.last {
            message += "  \(entry.cronLine)\n"
        }
        message += "  dir: \(job.workingDirectory) (working directory of this session)\n"
        message += "  zen: \(zenPath) (PATH=\(path))\n"
        if let warning = zenWarning(zenPath) {
            message += "\(warning)\n"
        }
        await writer.message(message)
    }

    private func removeEntry(arguments: String, writer: ChannelCommandWriter) async throws {
        guard let number = Int(arguments) else {
            await writer.failure(TerminalChat.cronUsageMessage)
            return
        }
        var document = try await readDocument(writer: writer)
        try document.removeItem(number: number)
        try await writeDocument(document)
        await writer.message("Scheduled prompt #\(number) removed.")
    }

    /// Runs one entry now, the way cron would (minimal environment, home
    /// directory, `/bin/sh`), so the operator can check the environment, the
    /// binary, and the approvals. The report arrives later, through
    /// `writer`: the channel stays usable while the job runs.
    private func runEntry(arguments: String, writer: ChannelCommandWriter) async throws {
        guard let number = Int(arguments) else {
            await writer.failure(TerminalChat.cronUsageMessage)
            return
        }
        let document = try await readDocument(writer: writer)
        let items = document.block?.items ?? []
        guard number >= 1, number <= items.count else {
            throw ZenCrontabError.noSuchEntry(number)
        }
        guard case let .entry(entry) = items[number - 1] else {
            await writer.failure("ZenCODE: Scheduled prompt #\(number) is not a recognized ZenCODE entry.")
            return
        }
        // Checked after the crontab read and recorded below without any
        // suspension in between, so two `/cron run` can never both pass.
        if let active = activeRun {
            await writer.failure(
                "ZenCODE: A /cron run is already in progress (#\(active.number)). Wait for its report."
            )
            return
        }

        let runner = jobRunner
        let cronCommand = entry.cronCommand
        // An entry ZenCODE did not write keeps the JSONL extraction.
        let outputFormat = entry.job?.outputFormat ?? .jsonl
        // Cron's environment, with the PATH the block sets for its jobs.
        let environment = ZenCronEnvironment.minimal(path: document.effectivePath)
        let homeDirectory = UserHomeDirectory.current()
        // Isolated to the actor, so it cannot start before `activeRun` is
        // assigned; the runner itself waits for the child off the actor.
        let task = Task(name: "ZenCODE.channel.cron-run") { @ChatSessionActor [weak self] in
            let result: Result<ZenCronRunOutcome, any Error>
            do {
                result = .success(
                    try await runner.run(
                        cronCommand: cronCommand,
                        environment: environment,
                        homeDirectory: homeDirectory
                    )
                )
            } catch {
                result = .failure(error)
            }
            await self?.finishRun(number: number, outputFormat: outputFormat, result: result, writer: writer)
        }
        activeRun = (number, task)
        await writer.message("Running scheduled prompt #\(number) as cron would…")
    }

    /// Sends the report of a `/cron run`, then releases the slot. A run
    /// cancelled by the channel's teardown sends nothing.
    private func finishRun(
        number: Int,
        outputFormat: ZenCronJobCommand.OutputFormat,
        result: Result<ZenCronRunOutcome, any Error>,
        writer: ChannelCommandWriter
    ) async {
        if !Task.isCancelled {
            switch result {
            case let .success(outcome):
                await writer.message(
                    TerminalChat.renderCronRunReport(number: number, outcome: outcome, outputFormat: outputFormat)
                )
            case let .failure(error):
                await writer.failure(
                    "ZenCODE: Scheduled prompt #\(number) could not run: \(error.localizedDescription)"
                )
            }
        }
        if activeRun?.number == number {
            activeRun = nil
        }
    }

    private func mailTo(arguments: String, writer: ChannelCommandWriter) async throws {
        guard !arguments.isEmpty else {
            let document = try await readDocument(writer: writer)
            await writer.message("MAILTO: \(TerminalChat.cronMailToDescription(document.block?.mailTo))")
            return
        }

        let value: String?
        switch arguments.lowercased() {
        case "none":
            value = ""
        case "default":
            value = nil
        default:
            value = try ZenCrontabDocument.validatedCronMailTo(arguments)
        }

        var document = try await readDocument(writer: writer)
        document.setMailTo(value)
        try await writeDocument(document)
        await writer.message("MAILTO for scheduled prompts: \(TerminalChat.cronMailToDescription(value))")
    }

    // MARK: - Crontab access

    /// The user's crontab, whose scheduled prompts are first converted when an
    /// earlier version wrote them to run ZenCRON; `writer` says so.
    ///
    /// `Process` blocks, so every crontab call runs outside the actor.
    private func readDocument(writer: ChannelCommandWriter) async throws -> ZenCrontabDocument {
        let client = crontabClient
        let (document, notice) = try await Task.detached {
            try ZenCrontabDocument.readConvertingZenCRON(from: client)
        }.value
        if let notice {
            await writer.message(notice)
        }
        return document
    }

    private func writeDocument(_ document: ZenCrontabDocument) async throws {
        let client = crontabClient
        let text = document.render()
        try await Task.detached { try client.writeCrontab(text) }.value
    }
}
