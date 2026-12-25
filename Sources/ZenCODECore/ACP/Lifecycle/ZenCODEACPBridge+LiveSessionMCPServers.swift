//
//  ZenCODEACPBridge+LiveSessionMCPServers.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The MCP servers of a live ACP session that a `session/load` or
//  `session/resume` of it provides again: the list the request brings is
//  applied to the incarnation as a reconfiguration, removals and
//  replacements included.
//

import FeatureMCPBridgeKit
import Foundation
import ZenCODERuntime

/// What the MCP servers of one live incarnation were composed from: the
/// session's own tool grant before any server, or any feature replacing one,
/// added names to it, and the servers the session was last provided with.
///
/// The restore of a live session compares the list it brings with
/// ``requestedServers`` and, when it changes, composes the session's grant
/// again from ``requestedAllowedToolNames``: the tools of the servers the
/// session is no longer provided with never stay in it, while the grant of
/// the request (or of its agent) stays exactly as `session/new` or the
/// restore resolved it.
struct ACPSessionMCPComposition {
    /// The incarnation it belongs to.
    let epoch: UInt64
    /// The session's own grant before the MCP servers: the request's, else
    /// its agent's, resolved. `nil` is no restriction.
    let requestedAllowedToolNames: Set<String>?
    /// The servers the session was last provided with, by normalized server
    /// id (`DirectMCPToolRuntime.externalServerID(for:)`); for an id named
    /// twice, the last definition, as its install keeps it.
    let requestedServers: [String: MCPServerConfiguration]
}

extension ZenCODEACPBridge {
    /// The answer to the restore of a live session whose list of MCP servers
    /// changes while a prompt (or another reconfiguration) holds it.
    static let liveSessionMCPServersBusyMessage =
        "Cannot change the MCP servers of the session while a prompt is running."

    /// The MCP servers `params` provide, by normalized server id, as
    /// ``ACPSessionMCPComposition/requestedServers`` records them.
    static func requestedMCPServers(from params: [String: Any]) -> [String: MCPServerConfiguration] {
        var servers: [String: MCPServerConfiguration] = [:]
        for definition in mcpServerDefinitions(from: params) {
            servers[DirectMCPToolRuntime.externalServerID(for: definition.name)] = definition.configuration
        }
        return servers
    }

    /// Records what the MCP servers of the incarnation `epoch` of `sessionID`
    /// were composed from, as its entry is published.
    func recordMCPComposition(
        sessionID: String,
        epoch: UInt64,
        requestedAllowedToolNames: Set<String>?,
        params: [String: Any]
    ) {
        sessionMCPCompositions[sessionID] = ACPSessionMCPComposition(
            epoch: epoch,
            requestedAllowedToolNames: requestedAllowedToolNames,
            requestedServers: Self.requestedMCPServers(from: params)
        )
    }

    /// Drops the composition of the incarnation `epoch` of `sessionID` with
    /// its entry; a newer incarnation's is never touched.
    func dropMCPComposition(sessionID: String, epoch: UInt64) {
        guard sessionMCPCompositions[sessionID]?.epoch == epoch else {
            return
        }
        sessionMCPCompositions.removeValue(forKey: sessionID)
    }

    /// The composition of the live `session`: the recorded one, else (an
    /// entry the bridge did not publish itself) its own grant as an agent
    /// mention reads it, with no server.
    func mcpComposition(of session: SessionState) -> ACPSessionMCPComposition {
        if let composition = sessionMCPCompositions[session.id],
           composition.epoch == session.epoch {
            return composition
        }
        return ACPSessionMCPComposition(
            epoch: session.epoch,
            requestedAllowedToolNames: session.baseAllowedToolNames ?? session.configuration.allowedToolNames,
            requestedServers: [:]
        )
    }

    /// Applies the list of MCP servers that `params`, a `session/load` or
    /// `session/resume` of the live incarnation `epoch` of `sessionID`,
    /// provide. A request without a list (`mcpServers` missing or `null`), or
    /// with the list the session already has, changes nothing and reserves
    /// nothing. Otherwise the change is a reconfiguration of the incarnation,
    /// reserved in the host so that no prompt runs meanwhile (answered
    /// ``liveSessionMCPServersBusyMessage`` while one does):
    ///
    /// - the servers of the list are installed for the incarnation as
    ///   `session/new` installs them (a server a loaded feature replaces is
    ///   not; one already registered with the same configuration is kept,
    ///   connected, without starting it again; one with another configuration
    ///   replaces it), and every other server the incarnation owns is
    ///   released;
    /// - the grant is composed again from the session's own grant before the
    ///   servers (``ACPSessionMCPComposition/requestedAllowedToolNames``) and
    ///   what the installed servers, or the features replacing them, give,
    ///   then narrowed by the session's agent: the tools of the servers it no
    ///   longer has leave it, and nothing else of the grant changes;
    /// - when the grant changed, the configuration (its prompt sections, a
    ///   new revision) is the session's with the runner's history, and the
    ///   runner session is created again from it, so the session keeps its
    ///   history, epoch, controller, and title. A failed creation is logged
    ///   only: the next turn creates it from the same configuration.
    ///
    /// A `session/close`, a replacement of the id, or a shutdown that lands
    /// meanwhile fences it: the servers the incarnation still owns are
    /// released, those it installed meanwhile included, and the request fails
    /// with `lifecycleOperationFenceError()`.
    ///
    /// Returns the names of the servers of the list that could not be started
    /// or connected.
    func reconcileLiveSessionMCPServers(
        from params: [String: Any],
        sessionID: String,
        epoch: UInt64,
        operation: UInt64
    ) async throws -> [String] {
        guard Self.providesMCPServerList(params),
              let session = liveSession(id: sessionID, epoch: epoch) else {
            return []
        }
        let composition = mcpComposition(of: session)
        let requestedServers = Self.requestedMCPServers(from: params)
        guard requestedServers != composition.requestedServers else {
            return []
        }
        let (reservation, _) = try await reserveReconfiguration(
            of: session,
            busyMessage: Self.liveSessionMCPServersBusyMessage
        )
        do {
            try ensureLifecycleOperationLive(operation)
            let servers = await installACPProvidedMCPServers(
                from: params,
                ownership: DirectMCPToolRuntime.MCPSessionOwnership(
                    sessionID: sessionID,
                    epoch: epoch
                ),
                operation: operation
            )
            try ensureLifecycleOperationLive(operation)
            await sessionRunner.releaseSessionMCPOwnership(
                sessionID: sessionID,
                epoch: epoch,
                retainingServerIDs: servers.installedServerIDs
            )
            try ensureLifecycleOperationLive(operation)
            // The history the runner holds now, the turns another channel of
            // the slot ran included: the reservation keeps every turn out.
            let snapshot = await sessionRunner.snapshotSession(id: sessionID)
            try ensureLifecycleOperationLive(operation)
            guard let live = liveSession(id: sessionID, epoch: epoch) else {
                throw lifecycleOperationFenceError()
            }
            let baseAllowedToolNames = Self.sessionBaseAllowedToolNames(
                composition.requestedAllowedToolNames,
                adding: servers
            )
            let allowedToolNames = Self.narrowedSessionAllowedToolNames(
                baseAllowedToolNames,
                selectedAgent: live.selectedAgent
            )
            let configuration = allowedToolNames == live.configuration.allowedToolNames
                ? nil
                : reconfiguredLiveSessionConfiguration(
                    of: live,
                    allowedToolNames: allowedToolNames,
                    history: snapshot?.history ?? live.configuration.history
                )
            // Written while the reservation keeps every prompt out: the next
            // one reads the new grant.
            updateLiveSession(id: sessionID, epoch: epoch) { live in
                if let configuration {
                    live = sessionState(
                        configuration: configuration,
                        selectedAgent: live.selectedAgent,
                        inheriting: live
                    )
                }
                live.baseAllowedToolNames = baseAllowedToolNames
            }
            sessionMCPCompositions[sessionID] = ACPSessionMCPComposition(
                epoch: epoch,
                requestedAllowedToolNames: composition.requestedAllowedToolNames,
                requestedServers: requestedServers
            )
            // Only a runner that holds the session is told: an entry without
            // a runner session gets one from its first turn.
            if let configuration, snapshot != nil {
                do {
                    try await sessionRunner.createSession(configuration: configuration)
                } catch {
                    ZenLogger.warning(
                        .viewModelRuntime,
                        "ACP session \(sessionID) keeps its MCP servers for its next turn: \(error.localizedDescription)"
                    )
                }
                try await ensureLifecycleOperationLiveAfterSessionWrite(
                    operation,
                    sessionID: sessionID
                )
            }
            guard await host.releaseReconfiguration(reservation) else {
                throw lifecycleOperationFenceError()
            }
            return servers.failedServerNames
        } catch {
            await host.releaseReconfiguration(reservation)
            // A fenced incarnation is gone: what it still owns, a server
            // installed after its close released the others included, goes
            // with it. A live one keeps its servers.
            if liveSession(id: sessionID, epoch: epoch) == nil {
                await sessionRunner.releaseSessionMCPOwnership(sessionID: sessionID, epoch: epoch)
            }
            throw error
        }
    }

    /// The configuration of the live `session` with `allowedToolNames`: its
    /// prompt sections composed again for that grant and its agent, as
    /// `session/new` composes them, with the text the client appended to the
    /// system prompt (``SessionState/clientSystemPrompt``) and the section that
    /// names its workspace roots (``SessionState/additionalDirectories``), a
    /// new revision, and
    /// `history`; the model, the agent, the thinking level, and the cache key
    /// stay the session's.
    func reconfiguredLiveSessionConfiguration(
        of session: SessionState,
        allowedToolNames: Set<String>?,
        history: [AgentRuntimeMessage]
    ) -> AgentCoreSessionConfiguration {
        let base = session.configuration
        let promptSections = composedPromptSections(
            cwd: base.workingDirectory.path,
            allowedToolNames: allowedToolNames,
            selectedAgent: session.selectedAgent,
            clientSystemPrompt: session.clientSystemPrompt,
            additionalDirectories: session.additionalDirectories
        )
        return AgentCoreSessionConfiguration(
            sessionID: base.sessionID,
            modelID: base.modelID,
            agentID: base.agentID,
            agentName: base.agentName,
            agentRole: base.agentRole,
            workingDirectory: base.workingDirectory,
            systemPrompt: promptSections.systemPrompt,
            dynamicContext: promptSections.dynamicContext,
            cacheKey: base.cacheKey,
            sessionRevision: base.sessionRevision + 1,
            history: history,
            allowedToolNames: allowedToolNames,
            configuredContextWindowLimit: base.configuredContextWindowLimit,
            generationParameterOverrides: base.generationParameterOverrides,
            maxToolRounds: base.maxToolRounds,
            maxOutputTokens: base.maxOutputTokens,
            appMode: base.appMode,
            thinkingSelection: base.thinkingSelection,
            preserveThinking: base.preserveThinking,
            responseLanguageSection: base.responseLanguageSection
        )
    }
}
