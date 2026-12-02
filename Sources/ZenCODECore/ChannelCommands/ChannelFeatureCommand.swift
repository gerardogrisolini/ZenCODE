//
//  ChannelFeatureCommand.swift
//  ZenCODE
//
//  `/feature` for the channels that run it on the session controller and ask
//  their questions through its interaction host (the macOS app): the
//  terminal's actions, reports, and Builder prompts.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// `/feature` for a channel without a terminal.
///
/// It runs the actions of the terminal's `/feature`
/// (`TerminalChat+Features.swift`) on a session controller, with the same
/// reports, the same failures, and the same prompts for the Builder. The
/// questions are asked through the controller's ``ChatInteractionHost``: a
/// text with `readLine(prompt:)` (empty answers take the default shown in
/// brackets, as in the terminal), a choice and a confirmation with
/// `chooseOne`, the enable/disable menu with `chooseMany`. A host that cannot
/// ask all three runs the command as the terminal does without a terminal:
/// bare `/feature` lists the features and the usage, `/feature list` is
/// refused, and `delete` and `promote` run without a confirmation.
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
        help: "/feature creates and manages Swift feature packages (Builder agent only). /feature list opens the enable/disable menu, /feature status prints known feature packages, and /feature promote <id> (--linux|--no-linux) [--repository path] prepares a generated package for a Git checkout without committing or pushing.",
        scope: .channel,
        availability: .builderAgent,
        hiddenMessage: TerminalChat.renderFeatureCommandUnavailableForAgent()
    )

    /// The answer of a session without a feature runtime.
    public nonisolated static let unavailableMessage =
        "ZenCODE: Swift features are not available in this session."

    /// Runs `line`, a `/feature` line, on `controller`: what it shows goes to
    /// `output`, in order, as it happens; the result is what the channel does
    /// next (the Builder's implementation or modification prompt, to run or
    /// to complete).
    public static func run(
        _ line: String,
        controller: ChatSessionController,
        output: @escaping ChannelCommandOutputSink
    ) async -> ChannelCommandFollowUp {
        guard let featureRuntime = controller.environment.featureRuntime else {
            await output(.failure(unavailableMessage))
            return .none
        }
        let runner = ChannelFeatureCommandRunner(
            controller: controller,
            featureRuntime: featureRuntime,
            output: output
        )
        return await runner.run(line.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// One run of ``ChannelFeatureCommand``.
@ChatSessionActor
private struct ChannelFeatureCommandRunner {
    let controller: ChatSessionController
    let featureRuntime: SwiftFeatureRuntime
    let output: ChannelCommandOutputSink

    private var writer: ChannelCommandWriter {
        ChannelCommandWriter(output: output)
    }

    /// The item IDs of the wizard's menus.
    private enum ChoiceID {
        static let basic = "basic"
        static let mcpBridge = "mcp-bridge"
        static let http = "http"
        static let stdio = "stdio"
        static let yes = "yes"
        static let no = "no"
    }

    private var host: any ChatInteractionHost {
        controller.host
    }

    /// The host asks texts, choices, and menus: the terminal's
    /// `stdinIsTerminal`.
    private var isInteractive: Bool {
        host.capabilities.isSuperset(of: [.textInput, .singleChoice, .multipleChoice])
    }

    // MARK: - Actions

    func run(_ line: String) async -> ChannelCommandFollowUp {
        let rawArguments = ChatCommandRegistry.arguments(
            from: line,
            commandPrefix: ChannelFeatureCommand.descriptor.command
        )

        if rawArguments.isEmpty {
            guard isInteractive else {
                await runManagementTool(name: "feature.list", arguments: ["includeTools": true])
                await message(TerminalChat.renderFeatureCommandUsage())
                return .none
            }
            return await runWizard()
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
            await failure("ZenCODE: unknown /feature command '\(action)'.")
            await message(TerminalChat.renderFeatureCommandUsage())
            return .none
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
        if isInteractive {
            guard await confirm(
                "Promote '\(id)' into the ZenCODE Git checkout? This writes package and catalog files but never commits or pushes.",
                defaultValue: false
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
        if action == "delete", isInteractive {
            guard await confirm("Delete generated feature '\(id)' permanently?", defaultValue: false) == true else {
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
        guard isInteractive else {
            await failure("ZenCODE: /feature list requires an interactive channel.")
            return
        }
        let statuses = await featureRuntime.featureStatuses(includeTools: true, includeDisabled: true)
            .sorted(by: TerminalChat.featureStatusSortOrder)
        let enabledIDs = Set(statuses.filter(\.enabled).map(\.id))
        guard let requestedIDs = await host.chooseMany(
            title: "Features",
            items: statuses.map(Self.choiceItem),
            selectedIDs: enabledIDs
        ) else {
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

    /// The row of `status` in the enable/disable menu, as the terminal's
    /// checkbox menu shows it.
    static func choiceItem(_ status: SwiftFeatureStatus) -> ChatChoiceItem {
        ChatChoiceItem(
            id: status.id,
            title: "\(TerminalChat.featureDisplayName(status)) [\(status.id)]",
            detail: TerminalChat.featureMenuDetail(status)
        )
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
    }

    // MARK: - Creation wizard

    /// Bare `/feature`: asks for the new feature, scaffolds it, and hands
    /// it to the Builder (a basic feature) or builds it (an MCP bridge).
    private func runWizard() async -> ChannelCommandFollowUp {
        guard let rawRequirements = await readLine("Goal / requirements (optional)", required: false) else {
            return await cancelledWizard()
        }
        let requirements = rawRequirements.nilIfBlank

        let template: FeatureWizardTemplate
        switch await host.chooseOne(
            title: "Feature template",
            items: [
                ChatChoiceItem(
                    id: ChoiceID.basic,
                    title: "Basic Swift Feature",
                    detail: "Create an editable Swift tool, then let Builder implement it"
                ),
                ChatChoiceItem(
                    id: ChoiceID.mcpBridge,
                    title: "MCP Bridge",
                    detail: "Expose tools from an HTTP or stdio MCP service"
                ),
            ],
            selectedID: ChoiceID.basic
        ) {
        case ChoiceID.basic:
            template = .basic
        case ChoiceID.mcpBridge:
            template = .mcpBridge
        default:
            return await cancelledWizard()
        }

        guard let id = await readLine("Feature id", required: true) else {
            return await cancelledWizard()
        }
        guard let displayName = await readLine(
            "Display name",
            defaultValue: TerminalChat.featureWizardDisplayName(from: id)
        ) else {
            return await cancelledWizard()
        }
        guard let description = await readLine(
            "Description",
            defaultValue: TerminalChat.featureWizardDescription(
                requirements: requirements,
                fallback: template.defaultDescription(displayName: displayName)
            )
        ) else {
            return await cancelledWizard()
        }

        var arguments: [String: Any] = [
            "id": id,
            "displayName": displayName,
            "description": description,
        ]

        switch template {
        case .basic:
            guard let toolName = await readLine(
                "Tool name",
                defaultValue: "\(TerminalChat.featureWizardPrefix(from: id))run"
            ) else {
                return await cancelledWizard()
            }
            arguments["toolName"] = toolName
        case .mcpBridge:
            arguments["template"] = "mcp-bridge"
            guard let serviceName = await readLine("Service name", defaultValue: displayName) else {
                return await cancelledWizard()
            }
            arguments["serviceName"] = serviceName
            guard let toolPrefix = await readLine(
                "Tool prefix",
                defaultValue: TerminalChat.featureWizardPrefix(from: id)
            ) else {
                return await cancelledWizard()
            }
            arguments["toolPrefix"] = toolPrefix

            switch await host.chooseOne(
                title: "MCP transport",
                items: [
                    ChatChoiceItem(id: ChoiceID.http, title: "HTTP", detail: "Connect to an MCP endpoint URL"),
                    ChatChoiceItem(
                        id: ChoiceID.stdio,
                        title: "Stdio",
                        detail: "Launch an MCP server executable using ZenCODE's environment"
                    ),
                ],
                selectedID: ChoiceID.http
            ) {
            case ChoiceID.http:
                guard let endpointURL = await readEndpointURL() else {
                    return await cancelledWizard()
                }
                arguments["endpointURL"] = endpointURL
            case ChoiceID.stdio:
                guard let executablePath = await readLine("MCP executable path", required: true) else {
                    return await cancelledWizard()
                }
                arguments["executablePath"] = executablePath
                if let rawArguments = await readLine("Executable arguments", defaultValue: "") {
                    let parsedArguments = TerminalChat.featureWizardArguments(rawArguments)
                    if !parsedArguments.isEmpty {
                        arguments["arguments"] = parsedArguments
                    }
                }
            default:
                return await cancelledWizard()
            }
        }

        let activationPrompt = switch template {
        case .basic:
            "Enable feature after implementation and a successful build?"
        case .mcpBridge:
            "Enable and select feature if the initial build succeeds?"
        }
        let activateAfterSuccessfulBuild = await confirm(activationPrompt, defaultValue: true) ?? false

        return await createFeature(
            template: template,
            id: id,
            displayName: displayName,
            arguments: arguments,
            activateAfterSuccessfulBuild: activateAfterSuccessfulBuild,
            requirements: requirements
        )
    }

    /// Scaffolds the feature the wizard described, as the terminal's
    /// `createFeatureFromWizard`.
    private func createFeature(
        template: FeatureWizardTemplate,
        id: String,
        displayName: String,
        arguments: [String: Any],
        activateAfterSuccessfulBuild: Bool,
        requirements: String?
    ) async -> ChannelCommandFollowUp {
        let plan = FeatureWizardCreationPlan(
            template: template,
            activateAfterSuccessfulBuild: activateAfterSuccessfulBuild
        )
        var scaffoldArguments = arguments
        scaffoldArguments["build"] = plan.buildsScaffold
        scaffoldArguments["enable"] = plan.enablesScaffold
        guard let scaffoldOutput = await executeManagementTool(
            name: "feature.scaffold",
            arguments: scaffoldArguments
        ) else {
            return .none
        }
        await message(TerminalChat.renderFeatureManagementToolOutput(name: "feature.scaffold", output: scaffoldOutput))
        guard let scaffoldReport = TerminalChat.decodeFeatureOutput(
            SwiftFeatureScaffoldReport.self,
            from: scaffoldOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        ) else {
            await failure("ZenCODE: could not decode the feature.scaffold report.")
            return .none
        }

        if plan.runsImplementationPrompt {
            await message(TerminalChat.renderFeatureDraftCompletion(
                id: id,
                enableAfterBuild: plan.enablesAfterImplementation
            ))
            return Self.followUp(
                TerminalChat.featureImplementationPrompt(
                    id: id,
                    displayName: displayName,
                    directoryPath: scaffoldReport.directoryPath,
                    manifestPath: scaffoldReport.manifestPath,
                    sourcePath: scaffoldReport.sourcePath,
                    toolName: scaffoldReport.toolName,
                    enableAfterBuild: plan.enablesAfterImplementation,
                    requirements: requirements
                ),
                requirements: requirements
            )
        }

        guard scaffoldReport.ok == true, scaffoldReport.built == true else {
            await message("The MCP bridge scaffold was preserved so Builder can inspect and repair it.")
            return Self.followUp(
                TerminalChat.featureMCPRepairPrompt(
                    report: scaffoldReport,
                    displayName: displayName,
                    enableAfterBuild: activateAfterSuccessfulBuild,
                    requirements: requirements
                ),
                requirements: requirements
            )
        }

        let enabled = scaffoldReport.enabled ?? false
        let selectionKey = TerminalToolSelectionCatalog.featurePackageKey(id: id)
        let shouldSelect = plan.selectsScaffold && enabled
        if shouldSelect {
            var nextSelection = controller.selection.toolKeys
            nextSelection.insert(selectionKey)
            let outcome = await controller.applyToolSelectionCommand(keys: nextSelection)
            await writer.notices(outcome.notices)
        } else if enabled {
            await updateSessionToolOptions()
        }
        let selected = shouldSelect && controller.selection.toolKeys.contains(selectionKey)
        await message(TerminalChat.renderFeatureWizardCompletion(
            id: id,
            built: scaffoldReport.built ?? false,
            enabled: enabled,
            selected: selected
        ))
        return .none
    }

    private func cancelledWizard() async -> ChannelCommandFollowUp {
        await message("Feature creation cancelled.")
        return .none
    }

    /// Asks for the endpoint of an HTTP bridge until it is an absolute HTTP
    /// URL without credentials; `nil` when the operator cancelled.
    private func readEndpointURL() async -> String? {
        while let endpointURL = await readLine(
            "MCP endpoint URL (without embedded credentials)",
            required: true
        ) {
            switch SwiftFeatureRuntime.mcpBridgeEndpointIssue(endpointURL) {
            case nil:
                return endpointURL
            case .invalidHTTPURL:
                await failure("ZenCODE: enter an absolute http:// or https:// MCP endpoint URL.")
            case .embeddedCredentials:
                await failure(
                    "ZenCODE: do not embed credentials, tokens, API keys, or passwords in the endpoint URL. Configure them outside generated source."
                )
            }
        }
        return nil
    }

    /// The Builder's prompt: run at once when the operator gave the
    /// requirements, otherwise left for them to complete.
    static func followUp(_ prompt: String, requirements: String?) -> ChannelCommandFollowUp {
        requirements != nil ? .runPrompt(prompt) : .prefillPrompt(prompt)
    }

    // MARK: - Questions

    /// One line of text, `label` with the default in brackets: the trimmed
    /// answer, the default for an empty answer, or `""` for an empty answer
    /// to an optional question without a default; a required one is asked
    /// again. `nil` when the operator cancelled.
    private func readLine(
        _ label: String,
        defaultValue: String? = nil,
        required: Bool = false
    ) async -> String? {
        while true {
            let prompt = if let defaultValue, !defaultValue.isEmpty {
                "\(label) [\(defaultValue)]: "
            } else {
                "\(label): "
            }
            guard let line = await host.readLine(prompt: prompt) else {
                return nil
            }
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                return value
            }
            if let defaultValue {
                return defaultValue
            }
            guard required else {
                return ""
            }
            await failure("ZenCODE: \(label) is required.")
        }
    }

    /// A yes/no question, as a choice whose highlight starts on
    /// `defaultValue`; `nil` when the operator cancelled.
    private func confirm(_ label: String, defaultValue: Bool) async -> Bool? {
        let answer = await host.chooseOne(
            title: label,
            items: [
                ChatChoiceItem(id: ChoiceID.yes, title: "Yes"),
                ChatChoiceItem(id: ChoiceID.no, title: "No"),
            ],
            selectedID: defaultValue ? ChoiceID.yes : ChoiceID.no
        )
        switch answer {
        case ChoiceID.yes:
            return true
        case ChoiceID.no:
            return false
        default:
            return nil
        }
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
                    id: "channel-\(name)-\(UUID().uuidString)",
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
