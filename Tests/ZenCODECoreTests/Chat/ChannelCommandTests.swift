//
//  ChannelCommandTests.swift
//  ZenCODECoreTests
//
//  `/cron` and `/feature`, each one implementation for the terminal and the
//  other channels.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChannelCommandTests {
    @Test("/cron edits only the ZenCODE block, reports each step, and runs one entry at a time")
    func cronSchedulesRunsAndRemoves() async throws {
        try await ChatFixture.run { fixture in
            let crontab = InMemoryCrontab(text: "0 1 * * * backup\n")
            let command = ChannelCronCommand(
                crontabClient: crontab,
                jobRunner: ReportingRunner(),
                zenLocator: { _ in "/opt/bin/zen" },
                zenCRONLocator: { .init(path: "/support/bin/ZenCRON", version: "ZenCRON 1") }
            )
            let controller = try fixture.makeController()
            let (outputs, continuation) = AsyncStream.makeStream(of: ChannelCommandOutput.self)
            var received = outputs.makeAsyncIterator()
            func run(_ line: String) async -> ChannelCommandOutput? {
                await command.run(line, controller: controller) { continuation.yield($0) }
                return await received.next()
            }

            guard case let .message(added)? = await run("/cron add 0 9 * * * review the inbox") else {
                Issue.record("expected the entry just added")
                return
            }
            #expect(added.hasPrefix("Scheduled prompt #1 added:\n") && !added.hasSuffix("\n"))
            #expect(crontab.text.hasPrefix("0 1 * * * backup\n") && crontab.text.contains("review the inbox"))

            #expect(await run("/cron run 1") == .message("Running scheduled prompt #1 as cron would…"))
            guard case let .message(report)? = await received.next() else {
                Issue.record("expected the report of the run")
                return
            }
            #expect(report.contains("#1") && report.contains("done"))

            #expect(await run("/cron remove 1") == .message("Scheduled prompt #1 removed."))
            #expect(!crontab.text.contains("review the inbox") && crontab.text.contains("0 1 * * * backup"))
            guard case .failure? = await run("/cron remove 7") else {
                Issue.record("an unknown entry is refused")
                return
            }
        }
    }

    @Test("/feature asks before it deletes, and refuses the menu on a channel that cannot ask")
    func featureQuestionsGoThroughTheSurface() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let texts = Mutex<[String]>([])
            func run(_ line: String, isInteractive: Bool) async -> ChannelCommandFollowUp {
                texts.withLock { $0 = [] }
                return await FeatureCommandRunner(
                    controller: controller,
                    featureRuntime: SwiftFeatureRuntime(features: []),
                    surface: RefusingSurface(isInteractive: isInteractive),
                    writer: ChannelCommandWriter { output in
                        texts.withLock { $0.append("\(output)") }
                    }
                ).run(line)
            }

            #expect(await run("/feature list", isInteractive: false) == .none)
            #expect(texts.withLock { $0 } == ["failure(\"no menu here\")"])
            #expect(await run("/feature delete", isInteractive: true) == .none)
            #expect(texts.withLock { $0.first }?.contains("requires a feature id") == true)
            #expect(await run("/feature a tool for X", isInteractive: true)
                == .runPrompt(TerminalChat.featureCreationPrompt(goal: "a tool for X")))
        }
    }
}

private final class InMemoryCrontab: CrontabClient {
    private let storage: Mutex<String>

    init(text: String) {
        storage = Mutex(text)
    }

    var text: String { storage.withLock { $0 } }
    func readCrontab() throws -> String { text }
    func writeCrontab(_ text: String) throws { storage.withLock { $0 = text } }
}

private struct ReportingRunner: CronJobRunning {
    func run(cronCommand: String, environment: [String: String], homeDirectory: URL) async throws -> ZenCronRunOutcome {
        ZenCronRunOutcome(exitStatus: 0, stdout: "done", stderr: "", duration: .seconds(1), wasTerminated: false)
    }
}

private struct RefusingSurface: FeatureCommandSurface {
    let isInteractive: Bool
    let selectionMenuRefusal = "no menu here"

    func confirm(_ label: String) async -> Bool? { nil }
    func chooseFeatures(_ statuses: [SwiftFeatureStatus], enabledIDs: Set<String>) async -> Set<String>? { nil }
    func toolOptionsDidChange() {}
}
