//
//  ZenCODEACPBridge+ConfigOptionsV2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The values an ACP v2 client gives the config options of a session, when it
//  opens it and with session/set_config_option.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// v2 does not admit refusing a change because a turn runs. So a change is
/// written in one synchronous step to the configuration of the live session,
/// which every turn starts from: the turn that runs ends as it began, and the
/// runtime takes the change with the next one. Two changes never lose one
/// another, and no prompt waits for them.
extension ZenCODEACPBridge {
    /// `session/set_config_option`.
    func setConfigOptionV2(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        let session = try activeSessionV2(from: params)
        let option = try ACPV2ConfigValue(JSONValue(jsonObject: params))
        // A close that comes meanwhile waits for what this request writes.
        let handlerToken = enterPromptHandler(sessionID: session.id)
        defer { leavePromptHandler(sessionID: session.id, token: handlerToken) }
        let configuration = try await changeOption(option, of: session)
        await writer.sendResultIfRequest(
            id: id,
            result: .object(["configOptions": configOptionsV2(of: configuration)])
        )
        await publishAvailableCommands(sessionID: session.id, epoch: session.epoch)
    }

    /// `_zencode/session/set_model` on a v2 connection.
    func setModelV2(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        let session = try activeSessionV2(from: params)
        guard let modelID = Self.modelID(from: params) else {
            throw ACPError.invalidParams("Missing modelId.")
        }
        let handlerToken = enterPromptHandler(sessionID: session.id)
        defer { leavePromptHandler(sessionID: session.id, token: handlerToken) }
        _ = try await changeOption(ACPV2ConfigValue(configID: "model", value: .id(modelID)), of: session)
        await writer.sendResultIfRequest(id: id, result: .object([:]))
        await publishAvailableCommands(sessionID: session.id, epoch: session.epoch)
    }

    /// Sets an option as the client asks, saves it as the default of the next
    /// sessions, as v1 does even for the value the session already has, and
    /// tells the client the options that changed. Returns the configuration in
    /// effect once it was told.
    private func changeOption(
        _ option: ACPV2ConfigValue,
        of session: SessionState
    ) async throws -> AgentCoreSessionConfiguration {
        let changed = try setOption(option, sessionID: session.id, epoch: session.epoch)
        persistOption(option.configID, of: changed ?? session.configuration)
        if changed != nil {
            await publishConfigOptions(sessionID: session.id, epoch: session.epoch)
        }
        guard let live = liveSession(id: session.id, epoch: session.epoch) else {
            throw lifecycleOperationFenceError()
        }
        return live.configuration
    }

    /// Sets `option` in the live incarnation `epoch` of `sessionID` for the
    /// turns that start from now on, without suspending. Returns the new
    /// configuration, or `nil` when the option already had that value, so that
    /// the runtime keeps its session.
    private func setOption(
        _ option: ACPV2ConfigValue,
        sessionID: String,
        epoch: UInt64
    ) throws -> AgentCoreSessionConfiguration? {
        guard let live = liveSession(id: sessionID, epoch: epoch) else {
            throw lifecycleOperationFenceError()
        }
        let configuration = try setting(option, in: live.configuration)
        guard configuration.modelID != live.configuration.modelID
            || configuration.thinkingSelection != live.configuration.thinkingSelection else {
            return nil
        }
        updateLiveSession(id: sessionID, epoch: epoch) { live in
            live = sessionState(configuration: configuration, selectedAgent: live.selectedAgent, inheriting: live)
        }
        return configuration
    }

    private func setting(
        _ option: ACPV2ConfigValue,
        in configuration: AgentCoreSessionConfiguration
    ) throws -> AgentCoreSessionConfiguration {
        // Every option of a session is a `select`, which takes an id.
        guard case let .id(value) = option.value else {
            throw ACPError.invalidParams("Config option \(option.configID) requires a value of type \"id\".")
        }
        return try settingOption(option.configID, to: value, in: configuration)
    }

    // MARK: - Initial values

    /// `configuration` with the values the client opens the session with, in
    /// order: the model decides the thinking levels the next one can take. A
    /// value the session does not accept is ignored, and none is saved as a
    /// default: the client gives them for this session, at every setup.
    func applyingInitialValues(
        _ values: [ACPV2ConfigValue],
        to configuration: AgentCoreSessionConfiguration
    ) -> AgentCoreSessionConfiguration {
        values.reduce(configuration) { configuration, value in
            (try? setting(value, in: configuration)) ?? configuration
        }
    }

    /// ``applyingInitialValues(_:to:)`` for a session that is already live.
    func applyInitialValues(_ values: [ACPV2ConfigValue], sessionID: String, epoch: UInt64) {
        for value in values {
            _ = try? setOption(value, sessionID: sessionID, epoch: epoch)
        }
    }
}
