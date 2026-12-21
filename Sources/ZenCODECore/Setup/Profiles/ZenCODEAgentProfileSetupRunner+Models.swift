//
//  ZenCODEAgentProfileSetupRunner+Models.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Bulk setup for associating authorized model bindings to agents.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEAgentProfileSetupRunner {
    enum AgentModelBindingMenuAction: Hashable {
        case done
        case add
        case edit(String)
    }

    enum AgentModelBindingEditAction: Hashable {
        case edit
        case makeDefault
        case remove
    }

    /// Menu values of "Assign from Arena ranking" and "Reset". The bulk menu uses
    /// 0 for "Done" and `index + 1` for agents, so a negative value cannot collide.
    static let assignFromRankingChoice = -1
    static let resetBindingsChoice = -2

    /// What the "Agent model bindings" menu needs from the terminal. ``live``
    /// is the real terminal; tests pass a synthetic one to drive the same loop
    /// (``runAgentModelBindingsMenu(agents:models:io:)``).
    struct AgentModelBindingsMenuIO {
        /// Shows the menu, with `header` above its entries and the cursor on
        /// "Done", and returns the value chosen, or `nil` for Esc/EOF.
        var selectOne: (_ items: [TerminalCheckboxMenuItem<Int>], _ header: [String]) -> Int?
        /// Downloads the Arena agent leaderboard.
        var fetchLeaderboard: () async throws -> [ArenaLeaderboardEntry]
        /// Drops the keys typed while the leaderboard downloaded.
        var discardTypeAhead: () -> Void
        /// Writes a message outside the menu, on the screen shown while no
        /// menu is open.
        var write: (String) -> Void
        /// Columns of the terminal, which the menu frame fills.
        var columns: () -> Int

        static var live: Self {
            Self(
                selectOne: { items, header in
                    TerminalCheckboxMenu.selectOne(
                        title: "Agent model bindings",
                        items: items,
                        selected: 0,
                        header: header
                    )
                },
                fetchLeaderboard: { try await ArenaLeaderboardClient().fetchAgentLeaderboard() },
                discardTypeAhead: { discardKeysTypedWhileWaiting() },
                write: { AgentOutput.standardError.writeString($0) },
                columns: { TerminalCheckboxMenu.terminalGeometry().columns }
            )
        }
    }

    /// Interactive bulk setup for assigning one or more explicitly authorized
    /// model bindings to each agent. Capability and thinking belong to each
    /// binding, not to the profile as a whole. The result is staged: setup
    /// writes `agents.json` only when it finishes.
    @discardableResult
    static func configureAgentModels(
        currentManifest: AgentSettingsManifest,
        currentAgents: [AgentProfile]?
    ) async throws -> [AgentProfile]? {
        guard TerminalRawInput.supportsInteractiveInput() else {
            throw ZenCODEAgentProfileSetupError.nonInteractiveTerminal
        }

        // Setup may have just replaced providers or models in its in-memory
        // session. Do not read settings.json here: it is only written after
        // setup finishes, so reading it would present the previous catalog.
        let models = AgentModelCatalogPresentation.sorted(currentManifest.models)
        guard !models.isEmpty else {
            AgentOutput.standardError.writeString(
                "\nNo configured models found. Configure providers and models first.\n\n"
            )
            return nil
        }

        let agents = try currentAgents ?? AgentProfileStore.loadRequired()
        AgentOutput.standardError.writeString(
            """

            Agent model bindings
            Assign one or more authorized models to each agent. Each binding has its own \
            capability (1–10) and thinking selection. Bindings are optional: agents without \
            a binding use the main session model and provider, including when delegated.

            """
        )
        return try await runAgentModelBindingsMenu(agents: agents, models: models, io: .live)
    }

    /// The loop of the "Agent model bindings" menu, on in-memory agents only:
    /// nothing here reads or writes the disk. "Done" returns the agents
    /// normalized for saving and the caller stages them; Esc (or EOF) returns
    /// `nil` and drops every change.
    ///
    /// No menu is open while "Assign from Arena ranking" downloads the
    /// leaderboard, so its wait message is on screen. The keys typed
    /// meanwhile wait in the terminal, which is no longer raw, and the next
    /// menu would read them first: an Enter would choose "Done", where the
    /// cursor starts, and an Esc would drop the assignment. So they are
    /// discarded when the download ends (`io.discardTypeAhead`), and only
    /// then; a key typed once the menu is back reaches it.
    ///
    /// A menu opened by a standalone setup owns the alternate screen, which
    /// hides what was written before it. The outcome of the action (the
    /// ranking, the models not ranked, the source, the outcome, or why nothing
    /// changed) is therefore shown in the header of the next menu, above the
    /// bindings table, and not written outside it; that menu scrolls its
    /// header (Tab) when it is taller than its room.
    static func runAgentModelBindingsMenu(
        agents initialAgents: [AgentProfile],
        models: [AgentSettingsModelManifest],
        io: AgentModelBindingsMenuIO
    ) async throws -> [AgentProfile]? {
        var agents = initialAgents
        // The report of the last ranking, one line each: the next menu shows
        // it, once.
        var rankingReport: [String] = []

        while true {
            var items = [
                TerminalCheckboxMenuItem(
                    value: 0,
                    title: "Done",
                    detail: "save and exit"
                ),
                TerminalCheckboxMenuItem(
                    value: Self.assignFromRankingChoice,
                    title: "Assign from Arena ranking",
                    detail: "downloads the Arena agent leaderboard and replaces the bindings of ranked models"
                ),
                TerminalCheckboxMenuItem(
                    value: Self.resetBindingsChoice,
                    title: "Reset",
                    detail: "remove every agent's bindings"
                )
            ]
            items.append(contentsOf: agents.enumerated().map { index, agent in
                TerminalCheckboxMenuItem(
                    value: index + 1,
                    title: agent.displayName,
                    detail: agentModelSummary(agent),
                    groupTitle: "Configure"
                )
            })

            let columns = io.columns()
            let header = arenaRankingHeaderLines(rankingReport, columns: columns)
                + agentModelSummaryLines(agents, columns: columns)
            rankingReport = []
            switch io.selectOne(items, header) {
            case nil:
                // Esc/EOF: discard unsaved edits and leave without persisting.
                io.write("\nAgent model bindings not saved.\n\n")
                return nil
            case 0?:
                let normalized = AgentProfileStore.normalizedAgentsForSave(agents)
                io.write("\nStaged: agents.json (\(normalized.count) agents)\n\n")
                return normalized
            case Self.assignFromRankingChoice?:
                // The action runs in the frame of its entry, like the others,
                // although it opens no menu: the wait goes outside the menus,
                // the outcome to the header of the next one.
                var outcome = ""
                agents = await ZenCODESetupRunner.inSetupFrame(for: Self.assignFromRankingChoice, in: items) {
                    await assignBindingsFromRanking(
                        to: agents,
                        models: models,
                        write: { message in
                            if message == arenaDownloadMessage {
                                io.write(message)
                            } else {
                                outcome += message
                            }
                        },
                        fetch: io.fetchLeaderboard
                    )
                }
                io.discardTypeAhead()
                rankingReport = outcome.components(separatedBy: "\n").filter { !$0.isEmpty }
            case Self.resetBindingsChoice?:
                agents = resetBindings(of: agents, write: io.write)
            case let choice?:
                let index = choice - 1
                guard agents.indices.contains(index) else { continue }
                let agent = agents[index]
                agents[index] = try ZenCODESetupRunner.inSetupFrame(for: choice, in: items) {
                    try configureModelBindingsForAgent(agent, models: models)
                }
            }
        }
    }

    // MARK: - Arena ranking

    /// The wait message of "Assign from Arena ranking", written before the
    /// download.
    static let arenaDownloadMessage = "\nDownloading the Arena agent leaderboard…\n"

    /// The "Assign from Arena ranking" action: downloads the Arena agent
    /// leaderboard with `fetch` and replaces, in the in-memory agents, the
    /// bindings of the configured `models` that the leaderboard ranks, by role
    /// (see ``AgentBindingRanking``). Bindings of the other models stay.
    /// Nothing is written to disk here; "Done" stages or saves the result and
    /// Esc discards it.
    ///
    /// The agents are returned unchanged, and a message says why, when the
    /// download fails, when the assignment would break a profile (its
    /// `conflict`), or when no configured model is in the leaderboard. Every
    /// line is inert, without control characters. `write` receives the wait
    /// message (``arenaDownloadMessage``), then the outcome in one message.
    static func assignBindingsFromRanking(
        to agents: [AgentProfile],
        models: [AgentSettingsModelManifest],
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        fetch: () async throws -> [ArenaLeaderboardEntry]
    ) async -> [AgentProfile] {
        write(arenaDownloadMessage)
        let leaderboard: [ArenaLeaderboardEntry]
        do {
            leaderboard = try await fetch()
        } catch {
            write(
                "\nArena ranking unavailable: "
                    + "\(terminalSafe(error.localizedDescription)); bindings unchanged.\n\n"
            )
            return agents
        }

        let result = AgentBindingRanking.assign(
            to: agents,
            models: models,
            leaderboard: leaderboard
        )
        if let conflict = result.conflict {
            // The reason names local profiles and bindings, whose ids are
            // free text.
            write("\nArena ranking not applied: \(terminalSafe(conflict)); bindings unchanged.\n\n")
            return agents
        }
        guard !result.ranked.isEmpty else {
            write(
                "\nNo configured model is in the Arena agent leaderboard; bindings unchanged.\n\n"
            )
            return agents
        }

        var lines = [""]
        for (position, ranked) in result.ranked.enumerated() {
            let line = "\(position + 1). \(modelDisplayTitle(ranked.model))"
                + " · \(ranked.arenaName)\(versionNote(for: ranked.version))"
                + " · \(String(format: "%.2f", ranked.score))"
                + " · capability \(ranked.capability)/10"
                + " · thinking \(ranked.thinkingSelection?.displayTitle ?? "—")"
            lines.append(terminalSafe(line))
        }
        if !result.unranked.isEmpty {
            lines.append(
                terminalSafe(
                    "Not ranked (bindings kept): "
                        + result.unranked.map(modelDisplayTitle).joined(separator: ", ")
                )
            )
        }
        let published = leaderboard.compactMap(\.publishDate).max()
            .map { ", published \($0)" } ?? ""
        lines.append(
            terminalSafe("Source: Arena agent leaderboard (arena.ai)\(published), CC BY 4.0")
        )
        lines.append(
            "Assigned from the Arena ranking: "
                + "\(outcomeDescription(for: result.agents)).\n\n"
        )
        write(lines.joined(separator: "\n"))
        return result.agents
    }

    /// What the ranking adds to an Arena name that is not the version the model
    /// names.
    private static func versionNote(for version: AgentBindingRanking.MatchedVersion) -> String {
        switch version {
        case .same: ""
        case .earlier: " (earlier version)"
        case .latest: " (latest version)"
        }
    }

    /// The title of a ranking in the menu header: its numbers are positions
    /// among the configured models.
    static let arenaRankingTitle = "Arena ranking of your configured models "
        + "(local positions, not Arena leaderboard ranks)"

    /// The title of an outcome that changed nothing.
    static let arenaRankingUnchangedTitle = "Assign from Arena ranking"

    /// The outcome of "Assign from Arena ranking" (`report`, one line each)
    /// as the top of the next menu header: a title, the report, and a blank
    /// separator. Every line is wrapped to the frame, so a narrow terminal
    /// shows it whole instead of cutting it. Empty without a report.
    static func arenaRankingHeaderLines(_ report: [String], columns: Int) -> [String] {
        guard !report.isEmpty else { return [] }
        // An outcome that changed nothing is one line; a ranking lists its
        // models, the source, and the outcome.
        let title = report.count > 1 ? arenaRankingTitle : arenaRankingUnchangedTitle
        // The frame takes four columns: the borders and their padding.
        let width = max(1, columns - 4)
        return ([title] + report).flatMap { wrappedHeaderLine($0, width: width) } + [""]
    }

    /// `text` in rows of at most `width` columns: broken between words, and a
    /// word wider than a row (a long model ID) broken inside.
    private static func wrappedHeaderLine(_ text: String, width: Int) -> [String] {
        TerminalANSIText.wrap(text, width: width)
            .components(separatedBy: "\n")
            .flatMap { TerminalANSIText.wrapPreservingWhitespace($0, width: width) }
    }

    /// `text` as one line without terminal control characters: remote names and
    /// dates cannot clear, overwrite, or spoof the setup screen.
    private static func terminalSafe(_ text: String) -> String {
        ChatConsentText.oneLine(String(text.map { TextSafety.hasUnsafeScalar($0) ? " " : $0 }))
    }

    /// `provider / model` as the bindings table writes it.
    private static func modelDisplayTitle(_ model: AgentSettingsModelManifest) -> String {
        bindingDisplayTitle(
            AgentModelBinding(modelID: model.id, modelProvider: modelProviderTitle(for: model))
        )
    }

    /// A short report of what `profiles` end up with, such as
    /// "5 bindings on 3 of 8 agents".
    static func outcomeDescription(for profiles: [AgentProfile]) -> String {
        let bindingCount = profiles.reduce(0) { $0 + $1.modelBindings.count }
        let profileCount = profiles.filter { !$0.modelBindings.isEmpty }.count
        return "\(bindingCount) binding\(bindingCount == 1 ? "" : "s") "
            + "on \(profileCount) of \(profiles.count) agent\(profiles.count == 1 ? "" : "s")"
    }

    // MARK: - Keys typed while waiting

    /// Drops the keys typed on the terminal while the leaderboard downloaded,
    /// before the next menu can read them (see
    /// ``runAgentModelBindingsMenu(agents:models:io:)``). It acts on the
    /// terminal the menus read, as ``TerminalRawInput`` chooses it: standard
    /// input when it is a terminal, otherwise the controlling terminal. Without
    /// an interactive terminal it does nothing.
    static func discardKeysTypedWhileWaiting() {
        if TerminalRawInput.isTerminalDevice(fileDescriptor: STDIN_FILENO) {
            discardPendingTerminalInput(fileDescriptor: STDIN_FILENO)
            return
        }
        let terminal = open("/dev/tty", O_RDONLY | O_NOCTTY)
        guard terminal >= 0 else { return }
        defer { close(terminal) }
        discardPendingTerminalInput(fileDescriptor: terminal)
    }

    /// Discards the input that the terminal `fileDescriptor` has received and
    /// no one has read yet, the line being edited included, and returns
    /// whether it did. Input that arrives later is kept. A descriptor that is
    /// not a terminal (a pipe, a file) is left alone, and so is a terminal
    /// whose foreground belongs to another process group.
    @discardableResult
    static func discardPendingTerminalInput(fileDescriptor: Int32) -> Bool {
        guard TerminalRawInput.isTerminalDevice(fileDescriptor: fileDescriptor) else {
            return false
        }
        // -1: not this process's controlling terminal, so no job owns it.
        let foreground = tcgetpgrp(fileDescriptor)
        guard foreground < 0 || foreground == getpgrp() else { return false }
        return TerminalRawInput.withSIGTTOUBlocked {
            tcflush(fileDescriptor, TCIFLUSH) == 0
        } ?? false
    }

    // MARK: - Reset

    /// The "Reset" action: removes every binding and every default binding from
    /// the in-memory agents, whatever their source; everything else in the
    /// profiles is untouched. It acts at once, with no confirmation, and writes
    /// nothing to disk: "Done" stages or saves the result and Esc discards it.
    /// `write` receives its message.
    static func resetBindings(
        of agents: [AgentProfile],
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) -> [AgentProfile] {
        let removed = outcomeDescription(for: agents)
        let updated = agents.map {
            profile(basedOn: $0, modelBindings: [], defaultModelBindingID: nil)
        }
        write("\nReset model bindings: removed \(removed).\n\n")
        return updated
    }

    // MARK: - Display

    /// Bindings table shown inside the "Agent model bindings" menu frame.
    /// The menu may own the alternate screen, so a table printed beforehand
    /// would only be reachable by scrolling back. The frame consumes four
    /// columns (borders and padding); the table renderer reserves one more.
    private static func agentModelSummaryLines(_ agents: [AgentProfile], columns: Int) -> [String] {
        let table = TerminalChat.renderAgentModelBindingsTable(
            agents: agents,
            selectedAgent: nil,
            columns: max(1, columns - 3)
        )
        var lines = table.components(separatedBy: "\n")
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            lines.removeLast()
        }
        return lines
    }

    static func agentModelSummary(_ agent: AgentProfile) -> String {
        guard !agent.modelBindings.isEmpty else {
            return "no dedicated model bindings"
        }
        let defaultBindingID = agent.defaultModelBinding?.id
        let models = agent.modelBindings.map { binding in
            let marker = binding.id == defaultBindingID ? "[default] " : ""
            return "\(marker)\(bindingDisplayTitle(binding))"
        }
        return "\(agent.modelBindings.count) binding\(agent.modelBindings.count == 1 ? "" : "s") | models: \(models.joined(separator: ", "))"
    }

    static func bindingDisplayTitle(_ binding: AgentModelBinding) -> String {
        let modelName = ModelNamePresentation.strippedModelNameForBinding(
            binding.modelID,
            modelProvider: binding.modelProvider
        )
        return binding.modelProvider.map { "\($0) / \(modelName)" } ?? modelName
    }

    static func bindingDetail(
        _ binding: AgentModelBinding,
        agent: AgentProfile
    ) -> String {
        var values = [
            binding.capability.map { "capability: \($0)/10" } ?? "capability: unset"
        ]
        if let thinkingSelection = binding.thinkingSelection {
            values.append("thinking: \(thinkingSelection.displayTitle)")
        }
        if binding.id == agent.defaultModelBindingID {
            values.append("default")
        }
        return values.joined(separator: " · ")
    }
}
