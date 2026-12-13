//
//  ACPCompatibilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/06/26.
//

import FeatureMCPBridgeKit
import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension ACPCompatibilityTests {
    func makeBridge(
        models: [AgentSettingsModelManifest],
        availableAgents: [AgentProfile] = AgentProfileStore.defaultProfiles(),
        agentName: String? = nil,
        backendFactory: AgentRuntimeBackendFactory? = nil,
        mcpRuntime: DirectMCPToolRuntime = DirectMCPToolRuntime(),
        writer: ACPWriter = ACPWriter()
    ) throws -> ZenCODEACPBridge {
        let configuration = try AgentConfiguration(
            hostedModelID: models.first?.id ?? "model",
            agentName: agentName,
            availableAgents: availableAgents,
            availableModels: models,
            runMode: .acp,
            workingDirectory: FileManager.default.temporaryDirectory
        )
        return ZenCODEACPBridge(
            configuration: configuration,
            writer: writer,
            backendFactory: backendFactory,
            mcpRuntime: mcpRuntime
        )
    }

    static func thinkingModel(
        defaultThinkingSelection: AgentThinkingSelection
    ) -> AgentSettingsModelManifest {
        let provider = AgentRemoteProvider(
            name: "remote-server",
            baseURL: "http://127.0.0.1",
            modelID: "local/thinking-model"
        )
        return AgentSettingsModelManifest(
            id: "thinking-model",
            kind: .remoteAPI,
            modelID: "local/thinking-model",
            provider: provider,
            thinkingOptions: [.off, .medium, .high],
            defaultThinkingSelection: defaultThinkingSelection
        )
    }
}

extension ZenCODEACPBridge {
    func sessionConfigurationsForTesting() -> [AgentCoreSessionConfiguration] {
        sessions.values.map(\.configuration)
    }

    func registerLifecycleOperationForTesting() throws -> UInt64 {
        try registerLifecycleOperation()
    }

    /// Binds a registered operation to one incarnation and invalidates it the
    /// same way `session/close` does, so tests can fence a lifecycle handler
    /// deterministically without tearing the whole bridge down.
    func invalidateBoundLifecycleOperationForTesting(
        _ token: UInt64,
        sessionID: String,
        epoch: UInt64
    ) async {
        bindLifecycleOperation(token, sessionID: sessionID, epoch: epoch)
        invalidateLifecycleOperations(sessionID: sessionID, epoch: epoch)
    }

    /// Installs a new incarnation of `configuration.sessionID` in the host
    /// and publishes its ACP state, without a runner session.
    func installTestSession(_ configuration: AgentCoreSessionConfiguration) async {
        do {
            _ = try await installSession(configuration: configuration)
        } catch {
            Issue.record("installTestSession failed: \(error)")
        }
    }

    func testThinkingOptionValues(
        for modelID: String
    ) -> (currentValue: String?, optionValues: [String]?) {
        guard let thinking = configOptions(for: modelID).first(where: {
            $0["id"] as? String == "thinking"
        }) else {
            return (nil, nil)
        }
        let optionValues = (thinking["options"] as? [[String: Any]])?.compactMap { option in
            option["value"] as? String
        }
        return (thinking["currentValue"] as? String, optionValues)
    }

    func testHasThinkingOption(for modelID: String) -> Bool {
        configOptions(for: modelID).contains { option in
            option["id"] as? String == "thinking"
        }
    }

    func testConfigOptionCategories(for modelID: String) -> [String: String] {
        var categories: [String: String] = [:]
        for option in configOptions(for: modelID) {
            if let id = option["id"] as? String,
               let category = option["category"] as? String {
                categories[id] = category
            }
        }
        return categories
    }

    func testLifecycleModelState(
        sessionID: String
    ) -> (current: String?, available: [String]?, metaCurrent: String?) {
        let result = sessionLifecycleResult(sessionID: sessionID)
        let models = result["models"] as? [String: Any]
        let available = (models?["availableModels"] as? [[String: Any]])?.compactMap { model in
            model["modelId"] as? String
        }
        let metaModels = (result["_meta"] as? [String: Any])?["models"] as? [String: Any]
        return (
            models?["currentModelId"] as? String,
            available,
            metaModels?["currentModelId"] as? String
        )
    }

    func testLifecycleThinkingCurrentValue(sessionID: String) -> String? {
        let result = sessionLifecycleResult(sessionID: sessionID)
        let options = result["configOptions"] as? [[String: Any]]
        let thinking = options?.first { option in
            option["id"] as? String == "thinking"
        }
        return thinking?["currentValue"] as? String
    }

    func planStateForTesting(
        sessionID: String
    ) -> (activePlan: TerminalSessionPlan?, brainstorming: PlanningCommandRuntimeState?) {
        let commandState = sessions[sessionID]?.controller.commandState
        return (commandState?.activePlan, commandState?.planBrainstorming)
    }

    func queuedPlansForTesting(sessionID: String) -> [TerminalSessionPlan] {
        sessions[sessionID]?.controller.commandState.queuedPlans ?? []
    }

    func workflowStateForTesting(
        sessionID: String
    ) -> WorkflowCommandRuntimeState? {
        sessions[sessionID]?.controller.commandState.activeWorkflow
    }

    func sessionEpochForTesting(sessionID: String) -> UInt64 {
        sessions[sessionID]?.epoch ?? 0
    }

    func chatSessionControllerForTesting(sessionID: String) -> ChatSessionController? {
        sessions[sessionID]?.controller
    }
}

actor CapturingACPBackend: AgentRuntimeBackend {
    private var allowedToolNames: Set<String>?

    func createSession(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {
        self.allowedToolNames = allowedToolNames
    }

    func createSessionIfNeeded(
        id: String,
        cwd: String,
        systemPrompt: String?,
        history: [AgentRuntimeMessage],
        cacheKey: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        createSession(
            id: id,
            cwd: cwd,
            systemPrompt: systemPrompt,
            history: history,
            cacheKey: cacheKey,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func updateSessionOptions(
        id _: String,
        systemPrompt _: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {
        self.allowedToolNames = allowedToolNames
    }

    func closeSession(id _: String) {}

    func shutdown() async {}

    func preloadModel(
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        "test-model"
    }

    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        []
    }

    func sendPrompt(
        sessionID _: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        DirectAgentResponse(text: "", stopReason: "end_turn", modelID: "test-model")
    }

        func createdAllowedToolNames() -> Set<String>? {
        allowedToolNames
    }
}


extension ZenCODEACPBridge {
    func selectedAgentIDForTesting(sessionID: String) -> String? {
        sessions[sessionID]?.selectedAgent?.id
    }

    /// Runs a new incarnation of `configuration.sessionID` in the host and
    /// publishes its ACP state: what `session/new` and `session/load` do
    /// between their fences, in one step, for the tests that install a
    /// session directly. The runner session is not created. An entry of an
    /// earlier incarnation with the same id is replaced and its slot closed,
    /// as a close followed by a load of the same id would leave it.
    func installSession(
        configuration: AgentCoreSessionConfiguration,
        selectedAgent: AgentProfile? = nil
    ) async throws -> SessionState {
        if let replaced = sessions.removeValue(forKey: configuration.sessionID) {
            await host.closeSlot(replaced.slotID, runtimeSession: .keep)
        }
        let incarnation = try await openACPSession(
            sessionID: configuration.sessionID,
            cwd: configuration.workingDirectory.path
        )
        let state = sessionState(
            configuration: configuration,
            selectedAgent: selectedAgent,
            incarnation: incarnation
        )
        sessions[configuration.sessionID] = state
        return state
    }
}


extension ZenCODEACPBridge {
    func lifecycleAgentIDForTesting(sessionID: String) -> String? {
        (sessionLifecycleResult(sessionID: sessionID)["_meta"] as? [String: Any])?["agentId"] as? String
    }

    /// Makes the Telegram channel the one that drives the session's slot, or
    /// the editor again, with no Telegram link: the switch `/telegram on` and
    /// `/telegram off` make, for the tests of what the editor may run while it
    /// is dormant. `false` when the session has no slot.
    @discardableResult
    func setTelegramDrivingForTesting(_ drives: Bool, sessionID: String) async -> Bool {
        guard let slotID = sessions[sessionID]?.slotID else { return false }
        return await host.setActiveChannelForTesting(drives ? .telegram : .primary, in: slotID)
    }
}

extension ChatSessionHost {
    /// Switches the channel that drives `slotID` without a link, as the
    /// handover does after it attached the channel.
    func setActiveChannelForTesting(_ channel: ChatSlotChannel, in slotID: ChatSlotID) -> Bool {
        guard let slot = slots[slotID] else { return false }
        slot.setActiveChannel(channel)
        return true
    }
}
