//
//  TerminalCronCommandTests.swift
//  ZenCODECoreTests
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@ChatSessionActor
@Suite
struct TerminalCronCommandTests {
    private static let userLines = [
        "# m h dom mon dow command",
        "MAILTO=root",
        "",
        "0 3 * * * /usr/bin/backup --full",
        "\t# indented comment  ",
        "*/5 * * * * /usr/local/bin/ping >/dev/null 2>&1"
    ]
    private static let userCrontab = userLines.joined(separator: "\n") + "\n"

    @Test
    func completionOnAFieldFollowsTheCursorNotTheEndOfTheLine() {
        let line = "/cron add 0 9 * * 1-5 Summarize"

        // After the `0`: still the first field.
        #expect(cronCompletions(line, cursorIndex: 11).map(\.command) == ["<minute>"])
        // Right before the `9`: the second field, empty prefix.
        #expect(cronCompletions(line, cursorIndex: 12).map(\.command) == ["<hour>"])
        // Inside the prompt.
        #expect(cronCompletions(line, cursorIndex: 27).map(\.command) == ["<prompt>"])

        let completion = TerminalPromptCompletion.completion(
            buffer: Array(line),
            cursorIndex: 13
        )
        #expect(
            completion?.kind == .laterArgument(command: "/cron", precedingArguments: ["add", "0"])
        )
        #expect(completion?.prefix == "9")
        #expect(completion?.replacementRange == 12..<13)
    }

    @Test
    func everyAliasAndExampleOfTheScheduleSlotIsAcceptedByTheScheduleParser() throws {
        var schedules = TerminalPromptCompletionCatalog.cronScheduleExamples.map(\.command)
        // `-json` and `-agent` are options, not schedules.
        schedules += cronCompletions("/cron add ").map(\.command).filter { $0 != "-json" && $0 != "-agent" }
        // The synonyms only show once a letter is typed.
        schedules += cronCompletions("/cron add @a").map(\.command)
        schedules += cronCompletions("/cron add @mid").map(\.command)

        #expect(schedules.count >= 14)
        for schedule in schedules {
            _ = try ZenCronSchedule(parsing: schedule)
        }
    }

    @Test
    func slashCronReachesTheHandlerThroughTheDispatcher() async throws {
        let (terminal, client) = try makeTerminal(crontab: Self.userCrontab)

        let action = await terminal.submittedLineAction("/cron list")

        guard case .continueChat = action else {
            Issue.record("expected /cron to continue the chat")
            return
        }
        #expect(client.readCount == 1)
        #expect(client.writes.isEmpty)
    }

    // MARK: - Helpers

    /// Menu rows for `text` with `/cron` available, the cursor at `cursorIndex`
    /// (the end of the line by default). Pure: no terminal, no crontab.
    private func cronCompletions(
        _ text: String,
        cursorIndex: Int? = nil
    ) -> [TerminalCommandSuggestion] {
        let buffer = Array(text)
        return TerminalPromptCompletion.matches(
            buffer: buffer,
            cursorIndex: cursorIndex ?? buffer.count,
            commands: [TerminalCommandSuggestion(command: "/cron", summary: "schedule prompts")]
        )
    }

    private func makeTerminal(
        crontab: String,
        zen: FakeZenLocator = FakeZenLocator(),
        zenCRON: FakeZenCRONLocator = FakeZenCRONLocator()
    ) throws -> (TerminalChat, FakeCrontabClient) {
        try makeTerminal(client: FakeCrontabClient(text: crontab), zen: zen, zenCRON: zenCRON)
    }

    private func makeTerminal(
        client: FakeCrontabClient,
        zen: FakeZenLocator = FakeZenLocator(),
        zenCRON: FakeZenCRONLocator = FakeZenCRONLocator(),
        renderCoordinator: TerminalChatRenderCoordinator? = nil,
        agents: [AgentProfile] = AgentProfileStore.defaultProfiles()
    ) throws -> (TerminalChat, FakeCrontabClient) {
        let configuration = try AgentConfiguration(
            hostedModelID: "remote-community/test",
            availableAgents: agents,
            workingDirectory: URL(
                fileURLWithPath: "/tmp/ZenCODE-cron-\(UUID().uuidString)",
                isDirectory: true
            )
        )
        let terminal = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: false,
            sessionRunner: AgentCoreSessionRunner(taskGraphStore: nil),
            telegramTransportFactory: nil,
            renderCoordinator: renderCoordinator
        )
        terminal.crontabClient = client
        // Never the system runner, even in tests that do not expect a run.
        terminal.cronJobRunner = FakeCronJobRunner(isReleased: true)
        // Never the machine's PATH search: `/cron add` must not depend on a `zen` being installed.
        terminal.cronZenLocator = { zen.locate(onPath: $0) }
        // Never the installed ZenCRON, nor a real process: no test depends on `zen --setup`.
        terminal.cronZenCRONLocator = { try zenCRON.locate() }
        terminal.selectedAgent = nil
        return (terminal, client)
    }
}
