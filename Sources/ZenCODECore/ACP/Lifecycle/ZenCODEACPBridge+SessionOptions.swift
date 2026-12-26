//
//  ZenCODEACPBridge+SessionOptions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  session/options of both versions of ACP: the config options a session would
//  have, before a client opens it. It reads what the setup of the session reads,
//  with the same code, and opens, starts, and changes nothing.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// `session/options`: for a new session, the options `session/new` would
    /// answer with; with a `sessionId`, the ones `session/resume` would. On ACP v2
    /// also the commands, as far as they are known without the MCP servers of the
    /// session, and on v1 the modes.
    func sessionOptions(id: JSONValue?, params: [String: Any]) async throws {
        try ensureConfigured()
        let method = "session/options"
        var sessionID: String?
        if let value = params["sessionId"], !(value is NSNull) {
            guard let string = (value as? String)?.nilIfBlank else {
                throw ACPError.invalidParams("\(method) requires params.sessionId to be the id of a session.")
            }
            sessionID = string
        }
        let setup: ACPSessionSetup
        if protocolVersion == .v2 {
            // Every other parameter of a setup means nothing here.
            setup = try ACPSessionSetup(
                v2: params.filter { ["cwd", "additionalDirectories"].contains($0.key) }, method: method
            )
        } else {
            guard let cwd = Self.workingDirectory(from: params), ACPSessionSetup.isAbsolutePath(cwd) else {
                throw ACPError.invalidParams("\(method) requires params.cwd, an absolute path.")
            }
            setup = try ACPSessionSetup(v1: params)
        }
        let start = try await sessionStart(sessionID: sessionID, setup: setup)
        let options = JSONValue(jsonObject: sessionConfigOptions(
            modelID: start.modelID, thinkingSelection: start.thinkingSelection
        ))
        await writer.sendResultIfRequest(id: id, result: .object(protocolVersion == .v2 ? [
            "configOptions": ACPV2SessionUpdateEncoder.configOptions(options),
            "availableCommands": ACPV2SessionUpdateEncoder.commands(
                Self.availableCommands(allowedToolNames: start.allowedToolNames)
            )
        ] : [
            "configOptions": options,
            "modes": JSONValue(jsonObject: Self.sessionModes)
        ]))
    }

    /// The model, the thinking level, and the tools a session starts with.
    private typealias SessionStart = (
        modelID: String?,
        thinkingSelection: AgentThinkingSelection?,
        allowedToolNames: Set<String>?
    )

    private func sessionStart(sessionID: String?, setup: ACPSessionSetup) async throws -> SessionStart {
        if let sessionID, let live = sessions[sessionID] {
            if protocolVersion == .v2 {
                try ensureWorkingDirectory(of: live, matches: setup)
            }
            return (live.configuration.modelID, live.configuration.thinkingSelection, live.allowedToolNames)
        }
        let workingDirectory = Self.resolvedWorkingDirectory(of: setup)
        let savedSession = sessionID.flatMap { savedACPSession(id: $0, workingDirectory: workingDirectory) }
        if let sessionID, savedSession == nil {
            let error = ACPError.sessionNotFound(sessionID)
            throw protocolVersion == .v2 ? restoreFailure(error, of: sessionID, with: setup) : error
        }
        let selectedAgent = try resolvedACPAgentProfile(
            from: setup.params,
            workingDirectory: workingDirectory,
            savedAgentID: savedSession?.agentID,
            savedAgentName: savedSession?.agentName
        )
        let model = startingModel(from: setup.params, selectedAgent: selectedAgent, savedSession: savedSession)
        let requestedAllowedToolNames = await requestedSessionAllowedToolNames(
            from: setup.params,
            selectedAgent: selectedAgent,
            workingDirectory: workingDirectory
        )
        let allowedToolNames = Self.narrowedSessionAllowedToolNames(
            Self.sessionBaseAllowedToolNames(requestedAllowedToolNames, adding: ACPProvidedMCPServers()),
            selectedAgent: selectedAgent
        )
        return (model.modelID, model.thinkingSelection, allowedToolNames)
    }

    /// The model a session starts with, and its thinking level. What the client
    /// asks for wins over `savedSession`, the saved session it is restored from,
    /// and that over the defaults of `selectedAgent`: a saved model counts while
    /// the catalog still offers it, a saved level when the model offers it.
    func startingModel(
        from params: [String: Any],
        selectedAgent: AgentProfile?,
        savedSession: TerminalSavedSession? = nil
    ) -> (modelID: String?, thinkingSelection: AgentThinkingSelection?) {
        // A model restored from the saved session stands where the client's model
        // would: the default level is resolved for it.
        let explicitModelID = Self.modelID(from: params)
            ?? savedSession?.modelID.flatMap { modelCatalog.containsModel(withID: $0) ? $0 : nil }
        let modelID = explicitModelID ?? defaultSessionModelID(for: selectedAgent)
        let requestedThinkingSelection = Self.thinkingSelection(from: params["thinkingSelection"])
        let savedThinkingSelection = requestedThinkingSelection == nil
            ? savedSession?.thinkingSelection.flatMap {
                modelCatalog.validatedThinkingSelection($0, forModelID: modelID)
            }
            : nil
        return (modelID, savedThinkingSelection ?? modelCatalog.resolvedThinkingSelection(
            requested: requestedThinkingSelection,
            explicitModelID: explicitModelID ?? configuration.modelID,
            agentModelID: selectedAgent?.modelID,
            agentThinkingSelection: selectedAgent?.thinkingSelection,
            selectedModelID: modelID
        ))
    }
}
