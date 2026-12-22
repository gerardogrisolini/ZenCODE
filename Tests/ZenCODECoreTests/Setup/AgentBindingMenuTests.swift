//
//  AgentBindingMenuTests.swift
//  ZenCODE
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The "Agent model bindings" menu around "Assign from Arena ranking", run
/// through its real loop (`runAgentModelBindingsMenu`) on a scripted
/// terminal: the keys typed before each menu and while the leaderboard
/// downloads, the header every menu shows, and what is written outside the
/// menus. The leaderboard is synthetic and the loop has no disk dependency,
/// so nothing here reaches the network, the disk, or the real terminal. The
/// last tests open a pseudo-terminal of their own to check that the discard
/// drops the keys a terminal holds, and only those.
@Suite
struct AgentBindingMenuTests {
    private typealias Runner = ZenCODEAgentProfileSetupRunner

    // MARK: Fixtures

    private static func model(_ id: String) -> AgentSettingsModelManifest {
        AgentSettingsModelManifest(
            id: id,
            kind: .remoteAPI,
            modelID: id,
            provider: AgentRemoteProvider(
                id: "fixture",
                name: "Fixture",
                baseURL: "https://fixture.example.invalid/v1",
                modelID: id
            )
        )
    }

    private static func row(_ name: String, _ score: Double, date: String? = nil) -> ArenaLeaderboardEntry {
        ArenaLeaderboardEntry(
            modelName: name,
            organization: nil,
            score: score,
            scoreInterval: nil,
            rank: 1,
            publishDate: date,
            costPerTask: nil
        )
    }

    private static func agent(
        _ role: AgentProfileRole,
        id: String? = nil,
        bindings: [AgentModelBinding] = []
    ) -> AgentProfile {
        AgentProfile(
            id: id ?? role.rawValue,
            name: role.title,
            instructions: "Instructions of \(role.title)",
            role: role,
            tools: ["local.read"],
            modelBindings: bindings
        )
    }

    private static let alpha = model("p:alpha")
    private static let bravo = model("p:bravo")
    private static let mystery = model("p:mystery")
    private static let models = [alpha, bravo, mystery]
    private static let leaderboard = [row("alpha", 2000, date: "2025-12-02"), row("bravo", 1000)]
    /// A Developer without bindings and a Builder with a binding to a model
    /// the leaderboard does not rank.
    private static var agents: [AgentProfile] {
        [agent(.developer), agent(.builder, bindings: [AgentModelBinding(modelID: "p:mystery")])]
    }

    private static func title(_ model: AgentSettingsModelManifest) -> String {
        Runner.bindingDisplayTitle(
            AgentModelBinding(modelID: model.id, modelProvider: Runner.modelProviderTitle(for: model))
        )
    }

    private struct Offline: LocalizedError {
        var errorDescription: String? { "the network is unreachable" }
    }

    // MARK: Scripted terminal

    private enum Key: Equatable {
        /// Enter on the entry under the cursor: "Done" when a menu opens.
        case enter
        case escape
        /// Moves to the entry with this value and presses Enter.
        case choose(Int)
    }

    /// The keyboard and the screen of the loop. A typed key waits in
    /// `pending` until a menu reads it. When a menu opens, the operator types
    /// the keys of its turn in `script`, then the menu reads the oldest
    /// pending key; with none (EOF) it returns `nil`, like Esc.
    private final class Terminal {
        var script: [[Key]]
        /// Typed while the leaderboard downloads, when no menu is open.
        let typedWhileDownloading: [Key]
        let download: () throws -> [ArenaLeaderboardEntry]
        let columns: Int
        private(set) var pending: [Key] = []
        /// The header of every menu, in order.
        private(set) var headers: [[String]] = []
        /// "menu", "download" and "discard", in order.
        private(set) var events: [String] = []
        /// The frame title while the leaderboard downloads.
        private(set) var downloadFrameTitles: [String?] = []
        /// What the loop wrote outside the menus.
        private(set) var output = ""

        init(
            script: [[Key]],
            typedWhileDownloading: [Key] = [],
            columns: Int = 200,
            download: @escaping () throws -> [ArenaLeaderboardEntry] = { AgentBindingMenuTests.leaderboard }
        ) {
            self.script = script
            self.typedWhileDownloading = typedWhileDownloading
            self.columns = columns
            self.download = download
        }

        var io: Runner.AgentModelBindingsMenuIO {
            Runner.AgentModelBindingsMenuIO(
                selectOne: { items, header in self.select(items, header: header) },
                fetchLeaderboard: {
                    self.events.append("download")
                    self.downloadFrameTitles.append(TerminalMenuFrame.title)
                    self.pending += self.typedWhileDownloading
                    return try self.download()
                },
                discardTypeAhead: {
                    self.events.append("discard")
                    self.pending.removeAll()
                },
                write: { self.output += $0 },
                columns: { self.columns }
            )
        }

        private func select(_ items: [TerminalCheckboxMenuItem<Int>], header: [String]) -> Int? {
            events.append("menu")
            headers.append(header)
            if !script.isEmpty {
                pending += script.removeFirst()
            }
            guard !pending.isEmpty else { return nil }
            switch pending.removeFirst() {
            case .enter:
                return items.first { $0.title == "Done" }?.value
            case .escape:
                return nil
            case let .choose(value):
                return items.first { $0.value == value }?.value
            }
        }
    }

    private static let assign = Key.choose(Runner.assignFromRankingChoice)

    private static func run(
        _ terminal: Terminal,
        agents: [AgentProfile] = agents
    ) async throws -> [AgentProfile]? {
        try await Runner.runAgentModelBindingsMenu(agents: agents, models: models, io: terminal.io)
    }

    /// The report at the top of a menu header: the rows before the first
    /// blank one.
    private static func report(in header: [String]) -> [String] {
        Array(header.prefix { !$0.isEmpty })
    }

    // MARK: Esc and Done

    @Test
    func escAfterTheAssignmentDiscardsIt() async throws {
        let terminal = Terminal(script: [[Self.assign], [.escape]])

        let result = try await Self.run(terminal)

        #expect(result == nil)
        #expect(terminal.events == ["menu", "download", "discard", "menu"])
        // The action opens in the frame of its entry.
        #expect(terminal.downloadFrameTitles == ["Assign from Arena ranking"])
        #expect(terminal.output == Runner.arenaDownloadMessage + "\nAgent model bindings not saved.\n\n")
    }

    @Test
    func doneAfterTheAssignmentReturnsTheInMemoryAgentsAndNothingIsWrittenBefore() async throws {
        let terminal = Terminal(script: [[Self.assign], [.enter]])
        let assigned = AgentBindingRanking.assign(to: Self.agents, models: Self.models, leaderboard: Self.leaderboard)
        #expect(assigned.conflict == nil)
        #expect(assigned.agents != Self.agents)

        let result = try await Self.run(terminal)

        #expect(result == AgentProfileStore.normalizedAgentsForSave(assigned.agents))
        // Before Done only the wait was written: staging belongs to the
        // caller, and the loop has no way to the disk.
        #expect(terminal.output == Runner.arenaDownloadMessage + "\nStaged: agents.json (2 agents)\n\n")
        // The menu after the assignment already shows the new bindings: the
        // report, a blank row, and the table of the assigned agents.
        var table = TerminalChat.renderAgentModelBindingsTable(
            agents: assigned.agents,
            selectedAgent: nil,
            columns: 197
        ).components(separatedBy: "\n")
        while table.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            table.removeLast()
        }
        let header = terminal.headers[1]
        let separator = try #require(header.firstIndex(of: ""))
        #expect(Array(header[(separator + 1)...]) == table)
    }

    @Test
    func resetAndDoneStillWorkWithoutTheDiscard() async throws {
        // Reset, then Enter typed before the next menu opens: a key typed
        // ahead outside the download still reaches that menu.
        let terminal = Terminal(script: [[.choose(Runner.resetBindingsChoice), .enter]])

        let result = try await Self.run(terminal)

        let reset = Runner.resetBindings(of: Self.agents, write: { _ in })
        #expect(result == AgentProfileStore.normalizedAgentsForSave(reset))
        #expect(terminal.events == ["menu", "menu"])
        #expect(terminal.output.hasPrefix("\nReset model bindings: removed 1 binding on 1 of 2 agents.\n\n"))
    }

    // MARK: The report in the menu

    @Test
    func theNextMenuShowsTheWholeReportOnceAboveTheTable() async throws {
        let terminal = Terminal(script: [[Self.assign], [.choose(Runner.resetBindingsChoice)], [.escape]])

        _ = try await Self.run(terminal)

        let assigned = AgentBindingRanking.assign(to: Self.agents, models: Self.models, leaderboard: Self.leaderboard)
        let outcome = Runner.outcomeDescription(for: assigned.agents)
        let expected = [
            Runner.arenaRankingTitle,
            "1. \(Self.title(Self.alpha)) · alpha · 2000.00 · capability 10/10 · thinking —",
            "2. \(Self.title(Self.bravo)) · bravo · 1000.00 · capability 1/10 · thinking —",
            "Not ranked (bindings kept): \(Self.title(Self.mystery))",
            "Source: Arena agent leaderboard (arena.ai), published 2025-12-02, CC BY 4.0",
            "Assigned from the Arena ranking: \(outcome)."
        ]
        #expect(terminal.headers.count == 3)
        #expect(Self.report(in: terminal.headers[1]) == expected)
        // A blank row, then the bindings table.
        #expect(terminal.headers[1].count > expected.count + 1)
        #expect(terminal.headers[1][expected.count] == "")
        // Not before the action, and not again in the menu after the next one.
        for header in [terminal.headers[0], terminal.headers[2]] {
            #expect(!header.contains(Runner.arenaRankingTitle))
            #expect(!header.contains { $0.hasPrefix("Source: Arena") })
        }
        // Outside the menu only the wait: the report is not written twice.
        #expect(terminal.output.components(separatedBy: "Downloading the Arena agent leaderboard").count == 2)
        #expect(!terminal.output.contains("Source: Arena"))
        #expect(!terminal.output.contains("Assigned from the Arena ranking"))
    }

    @Test
    func aNarrowTerminalWrapsTheReportInsteadOfCuttingIt() async throws {
        let long = Self.model("p:" + String(repeating: "x", count: 60))
        let terminal = Terminal(script: [[Self.assign], [.escape]], columns: 28)

        _ = try await Runner.runAgentModelBindingsMenu(
            agents: Self.agents,
            models: Self.models + [long],
            io: terminal.io
        )

        let report = Self.report(in: terminal.headers[1])
        // The frame leaves 28 - 4 columns to its text.
        for line in report {
            #expect(TerminalANSIText.visibleWidth(line) <= 24)
        }
        let text = report.joined(separator: " ")
        #expect(text.contains(Runner.arenaRankingTitle))
        #expect(text.contains("Source: Arena agent leaderboard (arena.ai), published 2025-12-02, CC BY 4.0"))
        // The long model ID is broken, not cut.
        #expect(report.joined().contains(String(repeating: "x", count: 60)))
    }

    @Test
    func aFailedDownloadIsShownInTheMenuAndChangesNothing() async throws {
        let terminal = Terminal(script: [[Self.assign], [.enter]], download: { throw Offline() })

        let result = try await Self.run(terminal)

        #expect(result == AgentProfileStore.normalizedAgentsForSave(Self.agents))
        #expect(Self.report(in: terminal.headers[1]) == [
            Runner.arenaRankingUnchangedTitle,
            "Arena ranking unavailable: the network is unreachable; bindings unchanged."
        ])
        #expect(terminal.events == ["menu", "download", "discard", "menu"])
    }

    @Test
    func noRankedModelIsShownInTheMenuAndChangesNothing() async throws {
        let terminal = Terminal(script: [[Self.assign], [.enter]], download: { [Self.row("zulu", 1500)] })

        let result = try await Self.run(terminal)

        #expect(result == AgentProfileStore.normalizedAgentsForSave(Self.agents))
        #expect(Self.report(in: terminal.headers[1]) == [
            Runner.arenaRankingUnchangedTitle,
            "No configured model is in the Arena agent leaderboard; bindings unchanged."
        ])
    }

    @Test
    func aConflictIsExplainedInertlyAndChangesNothing() async throws {
        // The kept binding has the id of the new binding of p:alpha, for a
        // model that is not configured; the profile id carries escapes.
        let agents = [
            Self.agent(.developer, id: "dev\u{1B}[2J", bindings: [AgentModelBinding(id: "p:alpha", modelID: "p:other")])
        ]
        let conflict = try #require(
            AgentBindingRanking.assign(to: agents, models: Self.models, leaderboard: Self.leaderboard).conflict
        )
        #expect(conflict.contains("\u{1B}"))
        let terminal = Terminal(script: [[Self.assign], [.enter]])

        let result = try await Self.run(terminal, agents: agents)

        #expect(result == AgentProfileStore.normalizedAgentsForSave(agents))
        let report = Self.report(in: terminal.headers[1])
        #expect(report.count == 2)
        #expect(report.first == Runner.arenaRankingUnchangedTitle)
        let line = try #require(report.last)
        #expect(line.hasPrefix("Arena ranking not applied: profile 'dev"))
        #expect(line.contains("keeps binding 'p:alpha' for model 'p:other'"))
        #expect(line.hasSuffix("; bindings unchanged."))
        #expect(!line.contains("\u{1B}"))

        // The printing form says the same and returns the agents as they were.
        var output = ""
        let returned = await Runner.assignBindingsFromRanking(
            to: agents,
            models: Self.models,
            write: { output += $0 },
            fetch: { Self.leaderboard }
        )
        #expect(returned == agents)
        #expect(output == Runner.arenaDownloadMessage + "\n" + line + "\n\n")
    }

    // MARK: Keys typed while downloading

    @Test
    func anEnterTypedWhileDownloadingDoesNotChooseDone() async throws {
        // Without the discard the next menu would read the Enter first and
        // return the agents; the Esc typed once it is back wins instead.
        let terminal = Terminal(script: [[Self.assign], [.escape]], typedWhileDownloading: [.enter])

        let result = try await Self.run(terminal)

        #expect(result == nil)
        #expect(terminal.events == ["menu", "download", "discard", "menu"])
        #expect(terminal.pending.isEmpty)
    }

    @Test
    func anEscTypedWhileDownloadingDoesNotDropTheAssignment() async throws {
        let terminal = Terminal(script: [[Self.assign], [.enter]], typedWhileDownloading: [.escape, .escape])

        let result = try await Self.run(terminal)

        let assigned = AgentBindingRanking.assign(to: Self.agents, models: Self.models, leaderboard: Self.leaderboard)
        #expect(result == AgentProfileStore.normalizedAgentsForSave(assigned.agents))
    }

    // MARK: A real terminal

    private struct TerminalUnavailable: Error {}
    private struct TimedOut: Error {}

    /// A pseudo-terminal: the controller, where the test types, and the
    /// terminal, which the menus read. It starts in the normal (canonical)
    /// mode a terminal has while no menu is open. The same `openpty` call on
    /// Darwin and Glibc.
    private static func openPseudoTerminal() throws -> (controller: Int32, terminal: Int32) {
        var controller: Int32 = -1
        var terminal: Int32 = -1
        guard openpty(&controller, &terminal, nil, nil, nil) == 0 else { throw TerminalUnavailable() }
        var attributes = termios()
        guard tcgetattr(terminal, &attributes) == 0 else {
            close(terminal)
            close(controller)
            throw TerminalUnavailable()
        }
        attributes.c_lflag |= tcflag_t(ICANON | ECHO)
        attributes.c_iflag |= tcflag_t(ICRNL)
        guard tcsetattr(terminal, TCSANOW, &attributes) == 0 else {
            close(terminal)
            close(controller)
            throw TerminalUnavailable()
        }
        return (controller, terminal)
    }

    /// What a menu does when it opens: the line being edited becomes readable.
    private static func makeNonCanonical(_ terminal: Int32) throws {
        var attributes = termios()
        guard tcgetattr(terminal, &attributes) == 0 else { throw TerminalUnavailable() }
        attributes.c_lflag &= ~tcflag_t(ICANON | ECHO)
        guard tcsetattr(terminal, TCSANOW, &attributes) == 0 else { throw TerminalUnavailable() }
    }

    private static func type(_ text: String, into controller: Int32) {
        let bytes = Array(text.utf8)
        #expect(bytes.withUnsafeBytes { write(controller, $0.baseAddress, $0.count) } == bytes.count)
    }

    private static func isReadable(_ descriptor: Int32, timeoutMilliseconds: Int32 = 0) -> Bool {
        var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&entry, 1, timeoutMilliseconds) > 0 && entry.revents & Int16(POLLIN) != 0
    }

    private static func readAvailable(from descriptor: Int32) -> [UInt8] {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while isReadable(descriptor), read(descriptor, &byte, 1) == 1 {
            bytes.append(byte)
        }
        return bytes
    }

    private static func waitUntilReadable(_ descriptor: Int32) throws {
        let deadline = Date().addingTimeInterval(30)
        while !isReadable(descriptor, timeoutMilliseconds: 50) {
            guard Date() < deadline else { throw TimedOut() }
        }
    }

    /// Waits until the terminal has echoed an Esc (as `^[`, or as itself):
    /// the line discipline has taken it into the line being edited.
    private static func waitForEchoOfEscape(on controller: Int32) throws {
        let deadline = Date().addingTimeInterval(30)
        var echo: [UInt8] = []
        while !(echo.contains(0x1B) || String(decoding: echo, as: UTF8.self).contains("^[")) {
            guard Date() < deadline else { throw TimedOut() }
            if isReadable(controller, timeoutMilliseconds: 50) {
                echo += readAvailable(from: controller)
            }
        }
    }

    /// Enter and Esc typed while no menu is open: Enter ends a line, the Esc
    /// starts the next one.
    private static func typeEnterAndEscapeWhileWaiting(on pty: (controller: Int32, terminal: Int32)) throws {
        type("\r\u{1B}", into: pty.controller)
        try waitUntilReadable(pty.terminal)
        try waitForEchoOfEscape(on: pty.controller)
    }

    @Test
    func withoutTheDiscardTheNextMenuWouldReadTheKeysTypedWhileWaiting() throws {
        let pty = try Self.openPseudoTerminal()
        defer {
            close(pty.terminal)
            close(pty.controller)
        }
        try Self.typeEnterAndEscapeWhileWaiting(on: pty)

        try Self.makeNonCanonical(pty.terminal)

        // Enter (as a newline) would choose "Done", the Esc would cancel.
        #expect(Self.readAvailable(from: pty.terminal) == [0x0A, 0x1B])
    }

    @Test
    func theDiscardDropsTheKeysTypedWhileWaitingAndKeepsTheLaterOnes() throws {
        let pty = try Self.openPseudoTerminal()
        defer {
            close(pty.terminal)
            close(pty.controller)
        }
        try Self.typeEnterAndEscapeWhileWaiting(on: pty)

        #expect(Runner.discardPendingTerminalInput(fileDescriptor: pty.terminal))
        try Self.makeNonCanonical(pty.terminal)

        #expect(!Self.isReadable(pty.terminal))
        // A key typed once the menu is back reaches it.
        Self.type("\u{1B}", into: pty.controller)
        try Self.waitUntilReadable(pty.terminal)
        #expect(Self.readAvailable(from: pty.terminal) == [0x1B])
    }

    @Test
    func aDescriptorThatIsNotATerminalKeepsItsInput() throws {
        var descriptors: [Int32] = [0, 0]
        try #require(pipe(&descriptors) == 0)
        defer {
            close(descriptors[0])
            close(descriptors[1])
        }
        Self.type("\r", into: descriptors[1])

        #expect(!Runner.discardPendingTerminalInput(fileDescriptor: descriptors[0]))
        #expect(Self.readAvailable(from: descriptors[0]) == [0x0D])
    }
}
