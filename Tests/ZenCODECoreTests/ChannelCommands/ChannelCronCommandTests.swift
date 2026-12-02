//
//  ChannelCronCommandTests.swift
//  ZenCODE
//
//  `/cron` for a channel without a terminal (ChannelCronCommand) over an
//  in-memory crontab, a held job runner, and stand-in `zen` and ZenCRON
//  lookups: no test reads or writes the real crontab or launches a job.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Records what a channel command shows, in order.
private final class CronOutputRecorder: Sendable {
    private let outputs = Mutex<[ChannelCommandOutput]>([])

    var all: [ChannelCommandOutput] {
        outputs.withLock { $0 }
    }

    var sink: ChannelCommandOutputSink {
        { output in
            self.outputs.withLock { $0.append(output) }
        }
    }

    func clear() {
        outputs.withLock { $0 = [] }
    }
}

@Suite("Channel /cron")
struct ChannelCronCommandTests {
    private static let userLines = [
        "# m h dom mon dow command",
        "MAILTO=root",
        "",
        "0 3 * * * /usr/bin/backup --full",
    ]
    private static let userCrontab = userLines.joined(separator: "\n") + "\n"
    private static let usage = ChannelCommandOutput.failure(
        ChannelCommandOutput.trimmingTrailingNewlines(TerminalChat.cronUsageMessage)
    )

    @Test("The terminal and the channels declare the same /cron")
    func theTerminalDeclaresTheSharedDescriptor() {
        #expect(TerminalChat.commandRegistry.descriptor(forLine: "/cron list") == ChannelCronCommand.descriptor)
        #expect(ChannelCronCommand.descriptor.scope == .channel)
        #expect(ChannelCronCommand.descriptor.availability.isEmpty)
        #expect(!ChannelCronCommand.descriptor.availableDuringGeneration)
    }

    @Test("/cron add schedules the prompt in the session's directory, keeps the user's lines, and /cron list shows it")
    func addSchedulesInTheSessionsDirectory() async throws {
        let client = FakeCrontabClient(text: Self.userCrontab)
        let zen = FakeZenLocator()
        try await withChatHarness { harness in
            let command = Self.command(client: client, zen: zen)
            let recorder = CronOutputRecorder()

            await command.run("/cron add @daily Summarize the changes", controller: harness.controller, output: recorder.sink)

            let workspace = harness.controller.workingDirectory.path
            #expect(client.writes.count == 1)
            let written = try #require(client.writes.last)
            for line in Self.userLines where !line.isEmpty {
                #expect(written.contains(line))
            }
            #expect(written.contains("# >>> ZenCODE cron >>>"))
            #expect(written.contains(FakeZenCRONLocator.path))
            #expect(written.contains(workspace))
            #expect(written.contains("Summarize the changes"))
            #expect(zen.requestedPaths == ["/usr/local/bin:/usr/bin:/bin"])
            guard case let .message(added)? = recorder.all.first, recorder.all.count == 1 else {
                Issue.record("expected one message, got \(recorder.all)")
                return
            }
            #expect(added.hasPrefix("Scheduled prompt #1 added:\n"))
            #expect(added.contains("  dir: \(workspace) (working directory of this session)"))
            #expect(added.contains("  ZenCRON: \(FakeZenCRONLocator.path) (\(FakeZenCRONLocator.version))"))
            #expect(added.hasSuffix("  zen: /fake/bin/zen (PATH=/usr/local/bin:/usr/bin:/bin)"))

            recorder.clear()
            await command.run("/cron list", controller: harness.controller, output: recorder.sink)
            guard case let .message(list)? = recorder.all.first else {
                Issue.record("expected the list, got \(recorder.all)")
                return
            }
            #expect(list.hasPrefix("Scheduled prompts — MAILTO: "))
            #expect(list.contains(
                "  1. @daily · agent: default · dir: \(workspace) · output: text · prompt: Summarize the changes"
            ))
        }
    }

    @Test("A rejected /cron add answers the failure and never touches the crontab")
    func aRejectedAddNeverTouchesTheCrontab() async throws {
        let client = FakeCrontabClient(text: Self.userCrontab)
        let missingZenCRON = FakeZenCRONLocator(outcome: .failure(.zenCRONNotInstalled(path: FakeZenCRONLocator.path)))
        try await withChatHarness { harness in
            let command = Self.command(client: client)
            let withoutZenCRON = Self.command(client: client, zenCRON: missingZenCRON)
            let recorder = CronOutputRecorder()

            await command.run("/cron add @daily   ", controller: harness.controller, output: recorder.sink)
            await command.run("/cron add -agent Nobody @daily Check", controller: harness.controller, output: recorder.sink)
            await command.run("/cron add 0 9 * *", controller: harness.controller, output: recorder.sink)
            await withoutZenCRON.run("/cron add @daily Check", controller: harness.controller, output: recorder.sink)

            #expect(client.readCount == 0)
            #expect(client.writes.isEmpty)
            #expect(recorder.all.count == 4)
            // Four fields are not a schedule: the usage.
            #expect(recorder.all[2] == Self.usage)
            // An empty prompt, an unknown agent, a missing ZenCRON: the error.
            for output in [recorder.all[0], recorder.all[1], recorder.all[3]] {
                guard case let .failure(text) = output else {
                    Issue.record("expected a failure, got \(output)")
                    continue
                }
                #expect(text.hasPrefix("ZenCODE: "))
            }
            #expect(missingZenCRON.callCount == 1)
        }
    }

    @Test("/cron mailto and /cron remove edit the ZenCODE block and keep the user's lines")
    func mailToAndRemoveEditTheBlock() async throws {
        let client = FakeCrontabClient(text: Self.userCrontab)
        try await withChatHarness { harness in
            let command = Self.command(client: client)
            let recorder = CronOutputRecorder()
            await command.run("/cron add @hourly Check the build", controller: harness.controller, output: recorder.sink)
            recorder.clear()

            await command.run("/cron mailto none", controller: harness.controller, output: recorder.sink)
            await command.run("/cron mailto", controller: harness.controller, output: recorder.sink)
            await command.run("/cron remove 1", controller: harness.controller, output: recorder.sink)

            #expect(recorder.all == [
                .message("MAILTO for scheduled prompts: \"\" (mail disabled)"),
                .message("MAILTO: \"\" (mail disabled)"),
                .message("Scheduled prompt #1 removed."),
            ])
            let written = try #require(client.writes.last)
            for line in Self.userLines where !line.isEmpty {
                #expect(written.contains(line))
            }
            #expect(!written.contains("Check the build"))
        }
    }

    @Test("/cron run answers at once, refuses a second run, and reports when the job ends")
    func runReportsWhenTheJobEnds() async throws {
        let client = FakeCrontabClient(text: Self.userCrontab)
        let runner = FakeCronJobRunner()
        try await withChatHarness { harness in
            let command = Self.command(client: client, runner: runner)
            let recorder = CronOutputRecorder()
            await command.run("/cron add @daily Summarize", controller: harness.controller, output: recorder.sink)
            recorder.clear()

            await command.run("/cron run 1", controller: harness.controller, output: recorder.sink)
            #expect(recorder.all == [.message("Running scheduled prompt #1 as cron would…")])
            #expect(command.activeRunNumber == 1)
            await runner.waitUntilInvoked()

            await command.run("/cron run 1", controller: harness.controller, output: recorder.sink)
            #expect(recorder.all.last == .failure(
                "ZenCODE: A /cron run is already in progress (#1). Wait for its report."
            ))

            runner.release()
            #expect(await Self.waitUntilIdle(command))
            #expect(recorder.all.last == .message(ChannelCommandOutput.trimmingTrailingNewlines(
                TerminalChat.renderCronRunReport(
                    number: 1,
                    outcome: FakeCronJobRunner.defaultOutcome,
                    outputFormat: .text
                )
            )))
            let call = try #require(runner.calls.first)
            #expect(runner.calls.count == 1)
            #expect(call.cronCommand.contains(FakeZenCRONLocator.path))
            #expect(call.environment["PATH"] == "/usr/local/bin:/usr/bin:/bin")
        }
    }

    @Test("A cancelled /cron run sends no report and frees the slot")
    func aCancelledRunSendsNoReport() async throws {
        let client = FakeCrontabClient(text: Self.userCrontab)
        let runner = FakeCronJobRunner()
        try await withChatHarness { harness in
            let command = Self.command(client: client, runner: runner)
            let recorder = CronOutputRecorder()
            await command.run("/cron add @daily Summarize", controller: harness.controller, output: recorder.sink)
            await command.run("/cron run 1", controller: harness.controller, output: recorder.sink)
            await runner.waitUntilInvoked()
            recorder.clear()

            command.cancelActiveRun()
            runner.release()

            #expect(await Self.waitUntilIdle(command))
            #expect(recorder.all.isEmpty)
        }
    }

    @Test("An unknown subcommand and a missing number answer the usage without reading the crontab")
    func unknownSubcommandsAnswerTheUsage() async throws {
        let client = FakeCrontabClient(text: Self.userCrontab)
        try await withChatHarness { harness in
            let command = Self.command(client: client)
            let recorder = CronOutputRecorder()

            for line in ["/cron frobnicate", "/cron list now", "/cron remove first", "/cron run"] {
                await command.run(line, controller: harness.controller, output: recorder.sink)
            }

            #expect(recorder.all == Array(repeating: Self.usage, count: 4))
            #expect(client.readCount == 0)
        }
    }

    // MARK: - Helpers

    private static func command(
        client: FakeCrontabClient,
        runner: FakeCronJobRunner = FakeCronJobRunner(isReleased: true),
        zen: FakeZenLocator = FakeZenLocator(),
        zenCRON: FakeZenCRONLocator = FakeZenCRONLocator()
    ) -> ChannelCronCommand {
        ChannelCronCommand(
            crontabClient: client,
            jobRunner: runner,
            zenLocator: { zen.locate(onPath: $0) },
            zenCRONLocator: { try zenCRON.locate() }
        )
    }

    /// Waits until `command` has no `/cron run` in flight; `false` after 10 s.
    @ChatSessionActor
    private static func waitUntilIdle(_ command: ChannelCronCommand) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while command.activeRunNumber != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return command.activeRunNumber == nil
    }
}
