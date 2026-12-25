//
//  ZenCODEACPBridge+SessionConfigOptions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  ACP session/set_mode, session/set_config_option, and
//  _zencode/session/set_model, with the publication of the config options of
//  a session.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    public func setMode(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        guard let sessionID = Self.sessionID(from: params) else {
            throw ACPError(code: -32602, message: "Missing sessionId.")
        }
        guard sessions[sessionID] != nil else {
            throw ACPError(code: -32002, message: "Unknown session: \(sessionID)")
        }
        let modeID = ((params["modeId"] as? String) ?? (params["mode_id"] as? String) ?? "default")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModeID = modeID.isEmpty ? "default" : modeID
        guard normalizedModeID == "default" || normalizedModeID == "chat" else {
            throw ACPError(code: -32602, message: "Unsupported mode: \(normalizedModeID)")
        }
        // `SetSessionModeResponse` has no field of its own (only the optional
        // `_meta`), so the result is an empty object.
        await writer.sendResultIfRequest(id: id, result: .object([:]))
    }

    public func setConfigOption(id: JSONValue?, params: [String: Any]) async throws {
        let operation = try registerLifecycleOperation()
        defer { finishLifecycleOperation(operation) }

        guard let sessionID = Self.sessionID(from: params),
              let knownSession = sessions[sessionID] else {
            throw ACPError.invalidParams("Unknown or missing sessionId.")
        }
        let (reservation, session) = try await reserveReconfiguration(
            of: knownSession,
            busyMessage: "Cannot change session options while a prompt is running."
        )

        guard let configID = Self.configOptionID(from: params) else {
            try await failReconfiguration(reservation, ACPError.invalidParams("Missing configId."))
        }
        guard let value = Self.configOptionValue(from: params) else {
            try await failReconfiguration(reservation, ACPError.invalidParams("Missing config option value."))
        }
        let updatedConfiguration: AgentCoreSessionConfiguration
        do {
            updatedConfiguration = try settingOption(configID, to: value, in: session.configuration)
        } catch {
            try await failReconfiguration(reservation, error)
        }
        let sessionEpoch = session.epoch
        // Bind before the runner call: a `session/close` for this incarnation
        // must invalidate this operation, otherwise the suspended
        // `createSession` below would re-create the session in the backend and
        // answer success for a session the host already closed.
        bindLifecycleOperation(operation, sessionID: sessionID, epoch: sessionEpoch)
        do {
            try await sessionRunner.createSession(configuration: updatedConfiguration)
            try await ensureLifecycleOperationLiveAfterSessionWrite(
                operation,
                sessionID: sessionID
            )
            try await commitReconfiguration(
                reservation,
                configuration: updatedConfiguration,
                selectedAgent: session.selectedAgent
            )
            // Committed and still live: save before anything else suspends.
            persistOption(configID, of: updatedConfiguration)
        } catch {
            await rollbackReconfiguration(reservation, originalSession: session)
            throw error
        }
        await writer.sendResultIfRequest(
            id: id,
            result: JSONValue.acpValue(from: [
                "configOptions": configOptions(
                    for: updatedConfiguration.modelID,
                    thinkingSelection: updatedConfiguration.thinkingSelection
                )
            ])
        )
        await publishAvailableCommands(sessionID: sessionID, epoch: sessionEpoch)
    }

    /// `sessionConfiguration` with its option `configID` set to `value`. Setting
    /// the model carries the thinking level over to it, or takes its default.
    /// Throws `invalid_params` for an option the session does not have, or a
    /// value it does not offer.
    func settingOption(
        _ configID: String,
        to value: String,
        in sessionConfiguration: AgentCoreSessionConfiguration
    ) throws -> AgentCoreSessionConfiguration {
        switch configID {
        case "model":
            guard modelCatalog.containsModel(withID: value) else {
                throw ACPError.invalidParams("Unsupported model: \(value)")
            }
            return sessionConfiguration
                .withModelID(value)
                .withThinkingSelection(modelCatalog.thinkingSelection(
                    sessionConfiguration.thinkingSelection,
                    carriedTo: value
                ))
        case "thinking":
            guard let thinkingSelection = modelCatalog.validatedThinkingSelection(
                value,
                forModelID: sessionConfiguration.modelID
            ) else {
                throw ACPError.invalidParams("Unsupported thinking option: \(value)")
            }
            return sessionConfiguration.withThinkingSelection(thinkingSelection)
        default:
            throw ACPError.invalidParams("Unsupported config option: \(configID)")
        }
    }

    /// Saves the option `configID` the client has just set as the default of
    /// the next sessions.
    func persistOption(_ configID: String, of sessionConfiguration: AgentCoreSessionConfiguration) {
        if configID == "model" {
            persistModelSelection(of: sessionConfiguration)
        } else {
            persistThinkingSelection(sessionConfiguration.thinkingSelection)
        }
    }

    public func setModel(id: JSONValue?, params: [String: Any]) async throws {
        guard protocolVersion == .v1 else {
            try await setModelV2(id: id, params: params)
            return
        }
        let operation = try registerLifecycleOperation()
        defer { finishLifecycleOperation(operation) }

        guard let sessionID = Self.sessionID(from: params),
              let knownSession = sessions[sessionID] else {
            throw ACPError.invalidParams("Unknown or missing sessionId.")
        }
        let (reservation, session) = try await reserveReconfiguration(
            of: knownSession,
            busyMessage: "Cannot change session model while a prompt is running."
        )
        guard let modelID = Self.modelID(from: params) else {
            try await failReconfiguration(reservation, ACPError.invalidParams("Missing modelId."))
        }
        guard modelCatalog.containsModel(withID: modelID) else {
            try await failReconfiguration(reservation, ACPError.invalidParams("Unsupported model: \(modelID)"))
        }

        let updatedConfiguration = session.configuration
            .withModelID(modelID)
            .withThinkingSelection(modelCatalog.thinkingSelection(
                session.configuration.thinkingSelection,
                carriedTo: modelID
            ))
        let sessionEpoch = session.epoch
        // Same close-invalidation contract as `setConfigOption`.
        bindLifecycleOperation(operation, sessionID: sessionID, epoch: sessionEpoch)
        do {
            try await sessionRunner.createSession(configuration: updatedConfiguration)
            try await ensureLifecycleOperationLiveAfterSessionWrite(
                operation,
                sessionID: sessionID
            )
            try await commitReconfiguration(
                reservation,
                configuration: updatedConfiguration,
                selectedAgent: session.selectedAgent
            )
            // Same save point as `setConfigOption`.
            persistModelSelection(of: updatedConfiguration)
        } catch {
            await rollbackReconfiguration(reservation, originalSession: session)
            throw error
        }
        await writer.sendResultIfRequest(id: id, result: .object([:]))
        // The model API does not return config options, so keep clients that
        // render `configOptions` (e.g. the thinking levels of the new model) in
        // sync with an agent-side `config_option_update`.
        await publishConfigOptions(sessionID: sessionID, epoch: sessionEpoch)
        await publishAvailableCommands(sessionID: sessionID, epoch: sessionEpoch)
    }

    func publishConfigOptions(sessionID: String, epoch: UInt64) async {
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        await writer.sendSessionUpdate(
            sessionID: sessionID,
            update: JSONValue.acpValue(from: [
                "sessionUpdate": "config_option_update",
                "configOptions": sessionConfigOptions(session.configuration)
            ])
        )
    }

    /// The config options of a session with `sessionConfiguration`, in v1 shape.
    ///
    /// In ACP v2 the current value of an option must be one of the values it
    /// offers. A session can run a model the catalog knows by another
    /// reference, or no longer offers: the first is named by its id, the second
    /// is listed next to the others.
    func sessionConfigOptions(_ sessionConfiguration: AgentCoreSessionConfiguration) -> [[String: Any]] {
        guard protocolVersion == .v2 else {
            return configOptions(
                for: sessionConfiguration.modelID,
                thinkingSelection: sessionConfiguration.thinkingSelection
            )
        }
        var options = configOptions(
            for: modelManifest(for: sessionConfiguration.modelID)?.id ?? sessionConfiguration.modelID,
            thinkingSelection: sessionConfiguration.thinkingSelection
        )
        if let index = options.firstIndex(where: { $0["id"] as? String == "model" }),
           let current = options[index]["currentValue"] as? String,
           let models = options[index]["options"] as? [[String: Any]],
           !models.contains(where: { $0["value"] as? String == current }) {
            options[index]["options"] = models + [["value": current, "name": current]]
        }
        return options
    }

    public static func configOptionID(from params: [String: Any]) -> String? {
        (params["configId"] as? String)?.nilIfBlank
            ?? (params["configID"] as? String)?.nilIfBlank
            ?? (params["config_id"] as? String)?.nilIfBlank
            ?? (params["id"] as? String)?.nilIfBlank
    }

    public static func configOptionValue(from params: [String: Any]) -> String? {
        if let value = (params["value"] as? String)?.nilIfBlank
            ?? (params["currentValue"] as? String)?.nilIfBlank
            ?? (params["current_value"] as? String)?.nilIfBlank {
            return value
        }
        if let option = params["option"] as? [String: Any] {
            return (option["value"] as? String)?.nilIfBlank
                ?? (option["id"] as? String)?.nilIfBlank
        }
        return nil
    }
}
