//
//  ChannelFeatureCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  `/feature` for the channels that run it on the session controller and ask
//  their questions through its interaction host (the macOS app): the
//  terminal's actions, reports, and Builder prompts. `/feature <goal>` creates
//  nothing itself: it hands the goal to the Builder as a prompt.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// `/feature` for a channel without a terminal.
///
/// It runs the actions of the terminal's `/feature` on a session controller:
/// both are a ``FeatureCommandRunner``. Bare
/// `/feature` lists the features and the usage; any argument that is not an
/// action is the goal of a new feature, answered with
/// ``TerminalChat/featureCreationPrompt(goal:)`` to run, with no question
/// asked and nothing scaffolded by the command. The questions the actions
/// ask go through the controller's ``ChatInteractionHost``: a confirmation
/// with `chooseOne` (`delete` and `promote`), the enable/disable menu with
/// `chooseMany` (`list`). A host that cannot ask (it lacks text input, single
/// choice, or multiple choice) runs the command as the terminal does without
/// a terminal: `/feature list` is refused, and `delete` and `promote` run
/// without a confirmation.
///
/// A channel declares ``descriptor`` in its registry, visible with the Builder
/// agent only, and calls ``run(_:controller:output:)`` when the shared
/// dispatcher answers `.channelCommand` for it.
@ChatSessionActor
public enum ChannelFeatureCommand {
    /// `/feature` as the terminal and the app declare it.
    public nonisolated static let descriptor = ChatCommandDescriptor(
        command: "/feature",
        summary: "list/manage features",
        help: "/feature <goal> asks the Builder to create a new Swift feature package for the goal (Builder agent only); /feature alone lists the features and the usage. /feature list opens the enable/disable menu, /feature status prints known feature packages, and /feature promote <id> (--linux|--no-linux) [--repository path] prepares a generated package for a Git checkout without committing or pushing.",
        scope: .channel,
        availability: .builderAgent,
        hiddenMessage: TerminalChat.renderFeatureCommandUnavailableForAgent()
    )

    /// The answer of a session without a feature runtime.
    public nonisolated static let unavailableMessage =
        "ZenCODE: Swift features are not available in this session."

    /// Runs `line`, a `/feature` line, on `controller`: what it shows goes to
    /// `output`, in order, as it happens; the result is what the channel does
    /// next (the Builder's creation or modification prompt, to run or to
    /// complete).
    public static func run(
        _ line: String,
        controller: ChatSessionController,
        output: @escaping ChannelCommandOutputSink
    ) async -> ChannelCommandFollowUp {
        guard let featureRuntime = controller.environment.featureRuntime else {
            await output(.failure(unavailableMessage))
            return .none
        }
        return await FeatureCommandRunner(
            controller: controller,
            featureRuntime: featureRuntime,
            surface: ChannelFeatureCommandSurface(host: controller.host),
            writer: ChannelCommandWriter(output: output)
        ).run(line.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// How the channel that runs `/feature` asks its questions.
@ChatSessionActor
protocol FeatureCommandSurface {
    /// Whether the channel can ask: otherwise `/feature list` is refused with
    /// ``selectionMenuRefusal``, and `delete` and `promote` run without a
    /// confirmation.
    var isInteractive: Bool { get }
    var selectionMenuRefusal: String { get }
    /// A yes/no question that defaults to no; `nil` when the operator cancelled.
    func confirm(_ label: String) async -> Bool?
    /// The enable/disable menu, with `enabledIDs` ticked; `nil` when cancelled.
    func chooseFeatures(_ statuses: [SwiftFeatureStatus], enabledIDs: Set<String>) async -> Set<String>?
    /// The session's tools follow the features just changed.
    func toolOptionsDidChange()
}

/// The questions of a channel without a terminal, asked through its
/// ``ChatInteractionHost``.
private struct ChannelFeatureCommandSurface: FeatureCommandSurface {
    let host: any ChatInteractionHost
    let selectionMenuRefusal = "ZenCODE: /feature list requires an interactive channel."

    var isInteractive: Bool {
        host.capabilities.isSuperset(of: [.textInput, .singleChoice, .multipleChoice])
    }

    func confirm(_ label: String) async -> Bool? {
        await host.chooseOne(
            title: label,
            items: [ChatChoiceItem(id: "yes", title: "Yes"), ChatChoiceItem(id: "no", title: "No")],
            selectedID: "no"
        ).map { $0 == "yes" }
    }

    func chooseFeatures(_ statuses: [SwiftFeatureStatus], enabledIDs: Set<String>) async -> Set<String>? {
        await host.chooseMany(
            title: "Features",
            items: statuses.map { status in
                ChatChoiceItem(
                    id: status.id,
                    title: "\(TerminalChat.featureDisplayName(status)) [\(status.id)]",
                    detail: TerminalChat.featureMenuDetail(status)
                )
            },
            selectedIDs: enabledIDs
        )
    }

    func toolOptionsDidChange() {}
}

/// One run of `/feature`, in the terminal or in another channel.
@ChatSessionActor
struct FeatureCommandRunner {
    let controller: ChatSessionController
    let featureRuntime: SwiftFeatureRuntime
    let surface: any FeatureCommandSurface
    let writer: ChannelCommandWriter

    // MARK: - Actions

    func run(_ line: String) async -> ChannelCommandFollowUp {
        let rawArguments = ChatCommandRegistry.arguments(
            from: line,
            commandPrefix: ChannelFeatureCommand.descriptor.command
        )

        if rawArguments.isEmpty {
            await runManagementTool(name: "feature.list", arguments: ["includeTools": true])
            await message(TerminalChat.renderFeatureCommandUsage())
            return .none
        }

        var tokens = rawArguments.split(separator: " ").map(String.init)
        let action = tokens.removeFirst().lowercased()
        switch action {
        case "list", "ls":
            guard tokens.isEmpty else {
                await failure("ZenCODE: /feature \(action) does not accept arguments.")
                await message(TerminalChat.renderFeatureCommandUsage())
                return .none
            }
            await openSelectionMenu()
            return .none
        case "status":
            await printFeatureList()
            return .none
        case "reload":
            await runManagementTool(name: "feature.reload", arguments: ["includeTools": true])
            await updateSessionToolOptions()
            await printFeatureList()
            return .none
        case "edit", "modify", "update":
            return await editFeature(action: action, tokens: tokens)
        case "promote":
            await promoteFeature(action: action, tokens: tokens)
            return .none
        case "enable", "disable", "delete", "build", "validate":
            await runFeatureAction(action, rawID: tokens.first)
            return .none
        default:
            // Anything that is not an action is the goal of a new feature: the
            // Builder picks the metadata and scaffolds the draft itself.
            return .runPrompt(TerminalChat.featureCreationPrompt(goal: rawArguments))
        }
    }

    private func editFeature(action: String, tokens: [String]) async -> ChannelCommandFollowUp {
        guard let id = await resolveFeatureIDOrReport(action: action, rawID: tokens.first) else {
            return .none
        }
        let requirements = tokens.dropFirst().joined(separator: " ").nilIfBlank
        guard let output = await executeManagementTool(name: "feature.edit", arguments: ["id": id]) else {
            return .none
        }
        await message(TerminalChat.renderFeatureManagementToolOutput(name: "feature.edit", output: output))
        guard let report = TerminalChat.decodeFeatureOutput(
            SwiftFeatureEditReport.self,
            from: output.trimmingCharacters(in: .whitespacesAndNewlines)
        ) else {
            await failure("ZenCODE: could not decode the feature.edit report.")
            return .none
        }
        if report.adopt != nil {
            await updateSessionToolOptions()
            await printFeatureList()
        }
        return Self.followUp(
            TerminalChat.featureModificationPrompt(report: report, requirements: requirements),
            requirements: requirements
        )
    }

    private func promoteFeature(action: String, tokens: [String]) async {
        guard let id = await resolveFeatureIDOrReport(action: action, rawID: tokens.first) else {
            return
        }
        var arguments: [String: Any] = ["id": id]
        let remainder = Array(tokens.dropFirst())
        var index = 0
        while index < remainder.count {
            let token = remainder[index]
            switch token {
            case "--repository", "--repository-path", "--checkout", "--checkout-path":
                guard index + 1 < remainder.count else {
                    await failure("ZenCODE: /feature promote requires a path after \(token).")
                    return
                }
                arguments["repository"] = remainder[index + 1]
                index += 2
            case "--overwrite", "--replace":
                arguments["overwrite"] = true
                index += 1
            case "--no-build":
                arguments["build"] = false
                index += 1
            case "--linux":
                arguments["linux"] = true
                index += 1
            case "--no-linux":
                arguments["linux"] = false
                index += 1
            default:
                await failure("ZenCODE: unknown /feature promote option '\(token)'.")
                return
            }
        }
        guard arguments["linux"] != nil else {
            await failure("ZenCODE: /feature promote requires an explicit --linux or --no-linux decision.")
            return
        }
        if surface.isInteractive {
            guard await surface.confirm(
                "Promote '\(id)' into the ZenCODE Git checkout? This writes package and catalog files but never commits or pushes."
            ) == true else {
                await message("Feature promotion cancelled.")
                return
            }
        }
        if await runManagementTool(name: "feature.promote", arguments: arguments) {
            await updateSessionToolOptions()
            await printFeatureList()
        }
    }

    /// `enable`, `disable`, `delete`, `build`, and `validate`.
    private func runFeatureAction(_ action: String, rawID: String?) async {
        guard let id = await resolveFeatureIDOrReport(action: action, rawID: rawID) else {
            return
        }
        if action == "delete", surface.isInteractive {
            guard await surface.confirm("Delete generated feature '\(id)' permanently?") == true else {
                await message("Feature deletion cancelled.")
                return
            }
        }
        let didSucceed: Bool
        switch action {
        case "enable", "disable":
            didSucceed = await setFeatureEnabled(id: id, enabled: action == "enable")
        default:
            didSucceed = await runManagementTool(name: "feature.\(action)", arguments: ["id": id])
            if didSucceed, action == "delete" {
                controller.selection.toolKeys.remove(TerminalToolSelectionCatalog.featurePackageKey(id: id))
            }
        }
        if didSucceed, action != "validate" {
            await updateSessionToolOptions()
            await printFeatureList()
        }
    }

    // MARK: - Features

    private func resolveFeatureIDOrReport(action: String, rawID: String?) async -> String? {
        guard let rawID = rawID?.nilIfBlank else {
            await failure("ZenCODE: /feature \(action) requires a feature id, name, or list number.")
            await message(TerminalChat.renderFeatureCommandUsage())
            return nil
        }
        do {
            let statuses = await featureRuntime.featureStatuses(includeTools: false, includeDisabled: true)
            return try TerminalChat.resolvedFeatureID(rawID, statuses: statuses)
        } catch {
            await failure("ZenCODE: \(error.localizedDescription)")
            return nil
        }
    }

    private func printFeatureList() async {
        let statuses = await featureRuntime.featureStatuses(includeTools: true, includeDisabled: true)
        await message(TerminalChat.renderFeatureStatusList(statuses))
    }

    /// `/feature list`: the menu of the features, the enabled ones ticked;
    /// confirming enables and disables what changed.
    private func openSelectionMenu() async {
        guard surface.isInteractive else {
            await failure(surface.selectionMenuRefusal)
            return
        }
        let statuses = await featureRuntime.featureStatuses(includeTools: true, includeDisabled: true)
            .sorted(by: TerminalChat.featureStatusSortOrder)
        let enabledIDs = Set(statuses.filter(\.enabled).map(\.id))
        guard let requestedIDs = await surface.chooseFeatures(statuses, enabledIDs: enabledIDs) else {
            return
        }

        var changed = false
        for status in statuses where requestedIDs.contains(status.id) && !enabledIDs.contains(status.id) {
            changed = await setFeatureEnabled(id: status.id, enabled: true) || changed
        }
        for status in statuses where enabledIDs.contains(status.id) && !requestedIDs.contains(status.id) {
            changed = await setFeatureEnabled(id: status.id, enabled: false) || changed
        }
        if changed {
            await updateSessionToolOptions()
        }
    }

    /// Enables or disables `id`; a disabled feature leaves the tool
    /// selection. `true` when the tool succeeded.
    @discardableResult
    private func setFeatureEnabled(id: String, enabled: Bool) async -> Bool {
        guard await runManagementTool(
            name: enabled ? "feature.enable" : "feature.disable",
            arguments: ["id": id]
        ) else {
            return false
        }
        if !enabled {
            controller.selection.toolKeys.remove(TerminalToolSelectionCatalog.featurePackageKey(id: id))
        }
        return true
    }

    private func updateSessionToolOptions() async {
        await controller.updateSessionToolOptions(discoverExternalTools: false)
        surface.toolOptionsDidChange()
    }

    // MARK: - Prompts

    /// The Builder's prompt: run at once when the operator gave the
    /// requirements, otherwise left for them to complete.
    static func followUp(_ prompt: String, requirements: String?) -> ChannelCommandFollowUp {
        requirements != nil ? .runPrompt(prompt) : .prefillPrompt(prompt)
    }

    // MARK: - Management tools

    /// Runs the management tool `name` and shows its report; `true` when it
    /// succeeded.
    @discardableResult
    private func runManagementTool(name: String, arguments: [String: Any]) async -> Bool {
        guard let output = await executeManagementTool(name: name, arguments: arguments) else {
            return false
        }
        await message(TerminalChat.renderFeatureManagementToolOutput(name: name, output: output))
        return TerminalChat.featureManagementToolSucceeded(name: name, output: output)
    }

    /// The output of the management tool `name`; `nil`, with the failure
    /// shown, when it threw.
    private func executeManagementTool(name: String, arguments: [String: Any]) async -> String? {
        do {
            return try await featureRuntime.executeManagementTool(
                toolCall: DirectAgentToolCall(
                    id: "feature-command-\(name)-\(UUID().uuidString)",
                    name: name,
                    argumentsObject: arguments,
                    argumentsJSON: jsonString(from: arguments)
                )
            )
        } catch {
            await failure("ZenCODE: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Output

    private func message(_ text: String) async {
        await writer.message(text)
    }

    private func failure(_ text: String) async {
        await writer.failure(text)
    }
}
