//
//  ChatSessionController+Commands.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

/// What `/sessions` does, read from its arguments
/// (``ChatSessionController/savedSessionCommandAction(rawArguments:)``).
enum ChatSavedSessionCommandAction: Equatable, Sendable {
    /// `/sessions`: list and pick a saved session.
    case list
    /// `/sessions delete`.
    case delete
    /// `/sessions new`.
    case newSession
    /// `/sessions save`.
    case saveActive
    /// `/sessions compact`.
    case compact
    /// `/sessions memory`, the unadvertised alias of `/memory context`.
    case memory
    /// `/sessions restore [entry-id]`; an empty ID asks with a picker.
    case restore(entryID: String)
    /// `/sessions <name>`.
    case saveNamed(String)
}

/// The shared dispatcher of slash commands.
///
/// ``handleCommandLine(_:context:)`` resolves the command a line names in
/// ``commandRegistry`` and runs it: the shared commands here, on the
/// operations of the controller, and every command only the channel runs as
/// ``ChatCommandAction/channelCommand``, for the channel to run. A line that
/// names no command, or a command the operator does not see, is answered
/// here.
///
/// Each shared command takes the line the terminal handed its handler, with
/// the arguments read the same way, and answers in the terminal's order: the
/// steps the terminal ran between an operation and its closing notices run
/// through the ``ChatSessionChannelHooks`` command hooks, and the closing
/// notices are the outcome's. A failure the terminal wrote as
/// `ZenCODE: <error>` is ``ChatSessionNotice/operationFailed(description:)``.
extension ChatSessionController {
    // MARK: - Dispatcher

    /// Runs the slash command `line` names, for an operator who sees the
    /// commands `context` allows.
    public func handleCommandLine(
        _ line: String,
        context: ChatCommandContext
    ) async -> ChatCommandOutcome {
        let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let descriptor = commandRegistry.descriptor(forLine: command) else {
            return ChatCommandOutcome(notices: [.unknownCommand(line: command)])
        }
        if let message = commandRegistry.message(
            forHiddenLine: command,
            context: context,
            isGenerating: false
        ) {
            return ChatCommandOutcome(notices: [
                descriptor.hiddenMessage == nil
                    ? .unknownCommand(line: command)
                    : .commandUnavailable(message: message),
            ])
        }
        guard descriptor.scope == .shared else {
            return ChatCommandOutcome(action: .channelCommand)
        }

        switch descriptor.command {
        case "/help":
            // `/help` takes no arguments: with some, the line names no command.
            guard Self.commandArguments(of: command).isEmpty else {
                return ChatCommandOutcome(notices: [.unknownCommand(line: command)])
            }
            return ChatCommandOutcome(notices: [
                .help(commandHelp: commandRegistry.helpLines(in: context)),
            ])
        case "/models":
            return await runModelsCommand(line: command)
        case "/subscriptions":
            return await runSubscriptionsCommand(line: command)
        case "/think":
            return await runThinkCommand(line: command)
        case "/agents":
            return await runAgentsCommand(line: command)
        case "/tools":
            return await runToolsCommand(line: command)
        case "/skills":
            return await runSkillsCommand(line: command)
        case "/sessions":
            return await runSessionsCommand(line: command)
        case "/memory":
            return await runMemoryCommand(line: command)
        case "/attach":
            return await runAttachCommand(line: command)
        case "/open":
            return await runOpenCommand(line: command)
        case "/artifacts":
            return await runArtifactsCommand(line: command)
        case "/changes":
            return await runChangesCommand(line: command)
        case "/stats":
            return await runStatsCommand(line: command)
        case "/undo":
            return await runUndoCommand(line: command)
        case "/tasks":
            return await runTasksCommand(line: command)
        case "/plan":
            return await runPlanCommand(line: command)
        case "/goal":
            return await runGoalCommand(line: command)
        case "/review":
            return await runReviewCommand(line: command)
        default:
            return ChatCommandOutcome(notices: [.unknownCommand(line: command)])
        }
    }

    /// What follows the command token of `line`, trimmed.
    private static func commandArguments(of line: String) -> String {
        guard let token = ChatCommandRegistry.commandToken(from: line) else {
            return ""
        }
        return ChatCommandRegistry.arguments(from: line, commandPrefix: token)
    }

    /// The closing notices of a selection command, after the channel's step
    /// for the selection it applied.
    private func selectionCommandOutcome(
        _ outcome: ChatSelectionOutcome,
        command: ChatSelectionCommand
    ) async -> ChatCommandOutcome {
        if let change = outcome.change {
            await channelHooks?.selectionDidApply(change, command: command)
        }
        return ChatCommandOutcome(notices: outcome.notices)
    }

    /// A failure the terminal wrote as `ZenCODE: <error>`.
    static func failedCommand(_ error: Error) -> ChatCommandOutcome {
        ChatCommandOutcome(notices: [.operationFailed(description: error.localizedDescription)])
    }

    // MARK: - /models and /think

    /// `/models`: the model menu (``chooseModel()``). It takes no arguments.
    func runModelsCommand(line: String = "/models") async -> ChatCommandOutcome {
        guard Self.commandArguments(of: line).isEmpty else {
            return ChatCommandOutcome(notices: [.unknownCommand(line: line)])
        }
        do {
            return await selectionCommandOutcome(try await chooseModel(), command: .models)
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// `/subscriptions`: the accounts of the subscription the session's model
    /// runs on (``switchableSubscription()``), the project's one marked. It
    /// takes no arguments. Another account is saved as the project's
    /// (``ProjectSubscriptionSelectionStore``) and the session moves to it
    /// (``applySubscriptionAccountChange()``); a model the new account cannot
    /// serve fails at the next turn, with no other model in its place.
    func runSubscriptionsCommand(line: String) async -> ChatCommandOutcome {
        guard Self.commandArguments(of: line).isEmpty,
              let subscription = switchableSubscription() else {
            return ChatCommandOutcome(notices: [.unknownCommand(line: line)])
        }
        let activeID = ProjectSubscriptionSelectionStore.activeSubscriptionID(
            providerID: subscription.providerID,
            manifest: AgentSettingsManifestStore.load(),
            workspaceRootURL: workingDirectory
        )
        guard let chosenID = await host.chooseOne(
            title: "\(subscription.title) accounts · project: \(Self.projectDisplayName(workingDirectory))",
            items: subscription.accounts.map {
                ChatChoiceItem(id: $0.id.uuidString, title: $0.name, isCurrent: $0.id == activeID)
            },
            selectedID: activeID?.uuidString
        ), let account = subscription.accounts.first(where: { $0.id.uuidString == chosenID }),
           account.id != activeID else {
            return ChatCommandOutcome(notices: [.subscriptionAccountUnchanged])
        }
        do {
            try ProjectSubscriptionSelectionStore.save(
                subscriptionID: account.id,
                providerID: subscription.providerID,
                workspaceRootURL: workingDirectory
            )
        } catch {
            return ChatCommandOutcome(notices: [
                .operationFailed(description: "unable to save the subscription account: \(error.localizedDescription)"),
            ])
        }
        do {
            try await applySubscriptionAccountChange()
        } catch {
            return Self.failedCommand(error)
        }
        return ChatCommandOutcome(notices: [.subscriptionAccountSelected(name: account.name)])
    }

    /// `/think`: the thinking menu (``chooseThinking()``). Arguments are
    /// refused: the level is chosen from the menu.
    func runThinkCommand(line: String = "/think") async -> ChatCommandOutcome {
        guard Self.commandArguments(of: line).isEmpty else {
            return ChatCommandOutcome(notices: [.thinkingTakesNoArguments])
        }
        do {
            return await selectionCommandOutcome(try await chooseThinking(), command: .thinking)
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// The model `modelID` a channel picked from a model menu it presents
    /// itself (``modelChoices()``), applied as a confirmed `/models` menu:
    /// ``selectModel(id:)``, then the channel's step for the selection.
    public func applyModelSelection(id modelID: String) async -> ChatCommandOutcome {
        do {
            return await selectionCommandOutcome(
                try await selectModel(id: modelID),
                command: .models
            )
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// The thinking level `thinkingID` a channel picked from a thinking menu
    /// it presents itself (``thinkingMenu()``), applied as a confirmed
    /// `/think` menu: ``selectThinking(_:)``, then the channel's step for the
    /// selection. The level must be one of the current model's options
    /// (otherwise ``ChatSelectionError/unknownThinkingLevel(_:)``); without a
    /// configurable current model the notice `/think` answers with is the
    /// answer.
    public func applyThinkingSelection(id thinkingID: String) async -> ChatCommandOutcome {
        do {
            switch try thinkingMenu() {
            case let .unavailable(notice):
                return ChatCommandOutcome(notices: [notice])
            case let .available(choices):
                guard choices.items.contains(where: { $0.id == thinkingID }),
                      let thinkingSelection = AgentThinkingSelection(rawValue: thinkingID) else {
                    throw ChatSelectionError.unknownThinkingLevel(thinkingID)
                }
                return await selectionCommandOutcome(
                    try await selectThinking(thinkingSelection),
                    command: .thinking
                )
            }
        } catch {
            return Self.failedCommand(error)
        }
    }

    // MARK: - /agents

    /// `/agents`: the project's agent menu without arguments
    /// (``chooseProjectAgents()``), the selected agent and the agent list for
    /// `list`, `ls`, or `status`, otherwise the agent the arguments name
    /// (``selectAgent(rawSelection:)``).
    func runAgentsCommand(line: String) async -> ChatCommandOutcome {
        let rawArguments = ChatCommandRegistry.arguments(from: line, commandPrefix: "/agents")
        do {
            if rawArguments.isEmpty {
                return await selectionCommandOutcome(
                    try await chooseProjectAgents(),
                    command: .agents
                )
            }
            switch rawArguments.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "list", "ls", "status":
                var notices: [ChatSessionNotice] = [.selectedAgent(selection.agent)]
                do {
                    notices.append(
                        .availableAgents(
                            agents: try availableAgents(),
                            selected: selection.agent,
                            manifestPath: AgentProfileStore.agentsManifestURL().path
                        )
                    )
                } catch {
                    notices.append(.operationFailed(description: error.localizedDescription))
                }
                return ChatCommandOutcome(notices: notices)
            default:
                return await selectionCommandOutcome(
                    try await selectAgent(rawSelection: rawArguments),
                    command: .agents
                )
            }
        } catch {
            return Self.failedCommand(error)
        }
    }

    /// The agent `agentID` (``agentChoiceID(_:)``) a channel picked from an
    /// agent menu it presents itself (``agentChoices()``), activated as
    /// `/agents <agent>` activates it (``selectAgent(_:)``), then the
    /// channel's step for the selection. An ID of no available profile is
    /// ``TerminalAgentSelectionError/unknownAgent(_:)``.
    public func applyAgentSelection(id agentID: String) async -> ChatCommandOutcome {
        do {
            guard let agent = try availableAgents().first(where: {
                Self.agentChoiceID($0) == agentID
            }) else {
                throw TerminalAgentSelectionError.unknownAgent(agentID)
            }
            return await selectionCommandOutcome(try await selectAgent(agent), command: .agents)
        } catch {
            return Self.failedCommand(error)
        }
    }

    // MARK: - /tools

    /// `true` for the arguments of `/tools logs`, which only the channel runs.
    package nonisolated static func isToolLogsRequest(_ rawArguments: String) -> Bool {
        let tokens = rawArguments.split(whereSeparator: \.isWhitespace)
        return tokens.count == 1 && tokens[0].lowercased() == "logs"
    }

    /// `/tools`: the tool menu without arguments (``chooseTools()``),
    /// otherwise the selection the arguments name. `/tools logs` is the
    /// channel's.
    package func runToolsCommand(line: String) async -> ChatCommandOutcome {
        let rawArguments = ChatCommandRegistry.arguments(from: line, commandPrefix: "/tools")
        if Self.isToolLogsRequest(rawArguments) {
            return ChatCommandOutcome(action: .channelCommand)
        }
        if rawArguments.isEmpty {
            return await selectionCommandOutcome(await chooseTools(), command: .tools)
        }
        return await applyToolSelectionCommand(rawSelection: rawArguments)
    }

    /// The tool selection `rawSelection` names
    /// (``selectTools(rawSelection:)``); a selection that cannot be read is
    /// answered with the failure and the usage.
    func applyToolSelectionCommand(rawSelection: String) async -> ChatCommandOutcome {
        do {
            return await selectionCommandOutcome(
                try await selectTools(rawSelection: rawSelection),
                command: .tools
            )
        } catch {
            return ChatCommandOutcome(notices: [
                .operationFailed(description: error.localizedDescription),
                .toolSelectionUsage,
            ])
        }
    }

    /// The tool groups `keys` (``selectTools(keys:)``), as a channel applies
    /// them itself.
    package func applyToolSelectionCommand(keys: Set<String>) async -> ChatCommandOutcome {
        await selectionCommandOutcome(await selectTools(keys: keys), command: .tools)
    }

    // MARK: - /skills

    /// `/skills`: the uninstall picker, an install from a GitHub URL or a
    /// local path, the skill menu without arguments, otherwise the selection
    /// the arguments name.
    package func runSkillsCommand(line: String) async -> ChatCommandOutcome {
        let rawArguments = ChatCommandRegistry.arguments(from: line, commandPrefix: "/skills")

        if Self.isSkillUninstallRequest(rawArguments) {
            return await selectionCommandOutcome(await chooseSkillsToUninstall(), command: .skills)
        }

        let installValue = Self.skillInstallValue(from: rawArguments)
        if Self.isSkillInstallRequest(rawArguments)
            || installValue.flatMap({
                Self.skillInstallSource($0, workingDirectory: workingDirectory)
            }) != nil {
            return await selectionCommandOutcome(
                await installSkill(source: installValue ?? ""),
                command: .skills
            )
        }

        if rawArguments.isEmpty {
            return await selectionCommandOutcome(await chooseSkills(), command: .skills)
        }

        return await applySkillSelectionCommand(rawSelection: rawArguments)
    }

    /// The skill selection `rawSelection` names
    /// (``selectSkills(rawSelection:)``); a selection that cannot be read is
    /// answered with the failure and the usage.
    func applySkillSelectionCommand(rawSelection: String) async -> ChatCommandOutcome {
        do {
            return await selectionCommandOutcome(
                try await selectSkills(rawSelection: rawSelection),
                command: .skills
            )
        } catch {
            return ChatCommandOutcome(notices: [
                .operationFailed(description: error.localizedDescription),
                .skillSelectionUsage,
            ])
        }
    }
}
