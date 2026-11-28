//
//  AgentCoreSessionRunner+MCP.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension AgentCoreSessionRunner {
    public func knownMCPToolDescriptors(
        allowedToolNames: Set<String>? = nil,
        preferredWorkspaceRootURL: URL? = nil,
        sessionID: String? = nil
    ) async -> [DirectToolDescriptor] {
        await mcpRuntime.knownDescriptors(
            allowedToolNames: allowedToolNames,
            preferredWorkspaceRootURL: preferredWorkspaceRootURL,
            sessionID: sessionID
        )
    }

    public func installACPProvidedMCPServer(
        name: String,
        configuration: MCPServerConfiguration,
        ownership: DirectMCPToolRuntime.MCPSessionOwnership? = nil
    ) async throws -> [DirectToolDescriptor] {
        try await mcpRuntime.installExternalMCPServer(
            name: name,
            configuration: configuration,
            ownership: ownership
        )
    }

    /// Releases the MCP servers registered by one ACP session incarnation.
    /// Called by `session/close`, by the lifecycle rollback paths and by
    /// `shutdown`; installations without session ownership are untouched.
    public func releaseSessionMCPOwnership(
        sessionID: String,
        epoch: UInt64
    ) async {
        await mcpRuntime.releaseSessionOwnership(sessionID: sessionID, epoch: epoch)
    }

    /// Releases the MCP servers of one ACP session incarnation whose
    /// normalized server id is not in `retainedServerIDs`, keeping the others
    /// connected: the servers a live session is no longer provided with.
    public func releaseSessionMCPOwnership(
        sessionID: String,
        epoch: UInt64,
        retainingServerIDs retainedServerIDs: Set<String>
    ) async {
        await mcpRuntime.releaseSessionOwnership(
            sessionID: sessionID,
            epoch: epoch,
            retainingServerIDs: retainedServerIDs
        )
    }

}
