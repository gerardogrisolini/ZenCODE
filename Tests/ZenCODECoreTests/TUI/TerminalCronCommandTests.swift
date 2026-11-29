//
//  TerminalCronCommandTests.swift
//  ZenCODECoreTests
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// In-memory crontab that records every access. No test uses the system
/// `crontab`: the real one is never read or written.
private final class FakeCrontabClient: CrontabClient {
    private struct State {
        var text: String
        var writes: [String] = []
        var readCount = 0
    }

    private let state: Mutex<State>
    private let readError: (any Error & Sendable)?
    private let writeError: (any Error & Sendable)?

    init(
        text: String,
        readError: (any Error & Sendable)? = nil,
        writeError: (any Error & Sendable)? = nil
    ) {
        state = Mutex(State(text: text))
        self.readError = readError
        self.writeError = writeError
    }

    var writes: [String] { state.withLock { $0.writes } }
    var readCount: Int { state.withLock { $0.readCount } }

    func readCrontab() throws -> String {
        let text = state.withLock { state -> String in
            state.readCount += 1
            return state.text
        }
        if let readError { throw readError }
        return text
    }

    func writeCrontab(_ text: String) throws {
        if let writeError { throw writeError }
        state.withLock { state in
            state.writes.append(text)
            state.text = text
        }
    }
}

/// Stand-in for the cron runner: records each call and, unless created
/// released, holds it until `release()` before returning `outcome`. No test
/// uses the system runner: no job is ever launched.
private final class FakeCronJobRunner: CronJobRunning {
    struct Call: Equatable {
        let cronCommand: String
        let environment: [String: String]
        let homeDirectory: URL
    }

    private struct State {
        var calls: [Call] = []
        var isReleased: Bool
        var pendingRuns: [CheckedContinuation<Void, Never>] = []
        var invocationWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>
    private let outcome: ZenCronRunOutcome

    init(outcome: ZenCronRunOutcome = FakeCronJobRunner.defaultOutcome, isReleased: Bool = false) {
        state = Mutex(State(isReleased: isReleased))
        self.outcome = outcome
    }

    static let defaultOutcome = ZenCronRunOutcome(
        exitStatus: 0,
        stdout: #"{"type":"message.completed","text":"All good"}"# + "\n",
        stderr: "",
        duration: .milliseconds(1_250),
        wasTerminated: false
    )

    var calls: [Call] { state.withLock { $0.calls } }

    func run(
        cronCommand: String,
        environment: [String: String],
        homeDirectory: URL
    ) async throws -> ZenCronRunOutcome {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.calls.append(
                Call(cronCommand: cronCommand, environment: environment, homeDirectory: homeDirectory)
            )
            defer { state.invocationWaiters = [] }
            return state.invocationWaiters
        }
        waiters.forEach { $0.resume() }

        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                guard !state.isReleased else { return true }
                state.pendingRuns.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return outcome
    }

    /// Lets every held run, and every later one, return.
    func release() {
        let pending = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isReleased = true
            defer { state.pendingRuns = [] }
            return state.pendingRuns
        }
        pending.forEach { $0.resume() }
    }

    /// Returns once `run` has been called at least once.
    func waitUntilInvoked() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                guard state.calls.isEmpty else { return true }
                state.invocationWaiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

/// Stand-in for the `zen` search of `/cron add`: records every `PATH` it is
/// asked about and answers with a fixed result. No test depends on what is
/// installed on the machine.
private final class FakeZenLocator: Sendable {
    private let result: String?
    private let requests = Mutex<[String]>([])

    init(result: String? = "/fake/bin/zen") {
        self.result = result
    }

    var requestedPaths: [String] { requests.withLock { $0 } }

    func locate(onPath path: String) -> String? {
        requests.withLock { $0.append(path) }
        return result
    }
}

/// Stand-in for the ZenCRON check of `/cron add`: counts the calls and answers
/// with a fixed result. No test depends on a ZenCRON built on the machine, and
/// no test starts a real process.
private final class FakeZenCRONLocator: Sendable {
    static let path = "/fake/support/bin/ZenCRON"
    static let version = "ZenCRON 1"

    private let outcome: Result<ZenCRONInstallation.InstalledExecutable, ZenCrontabError>
    private let calls = Mutex(0)

    init(
        outcome: Result<ZenCRONInstallation.InstalledExecutable, ZenCrontabError> = .success(
            ZenCRONInstallation.InstalledExecutable(path: FakeZenCRONLocator.path, version: FakeZenCRONLocator.version)
        )
    ) {
        self.outcome = outcome
    }

    var callCount: Int { calls.withLock { $0 } }

    func locate() throws -> ZenCRONInstallation.InstalledExecutable {
        calls.withLock { $0 += 1 }
        return try outcome.get()
    }
}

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
