//
//  DirectMCPToolRuntime+SessionOwnership.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The partial release of the MCP servers one ACP session incarnation owns,
//  for a session whose list of client-provided servers changes while it is
//  live (`session/load` or `session/resume` of a live session).
//

import Foundation

extension DirectMCPToolRuntime.ServerFamily {
    /// The normalized server id of the family
    /// (``DirectMCPToolRuntime/externalServerID(for:)``).
    var serverID: String {
        switch self {
        case let .external(name, _):
            return name
        }
    }
}

extension DirectMCPToolRuntime {
    /// Releases the MCP servers registered by the session incarnation
    /// `sessionID`/`epoch` whose normalized server id
    /// (``externalServerID(for:)``) is not in `retainedServerIDs`,
    /// disconnecting the owned executors. The retained servers of the
    /// incarnation stay connected and registered as they are; registrations
    /// with no session ownership (borrowed or non-ACP installs) and those of
    /// other sessions or incarnations are never touched.
    public func releaseSessionOwnership(
        sessionID: String,
        epoch: UInt64,
        retainingServerIDs retainedServerIDs: Set<String>
    ) async {
        let ownership = MCPSessionOwnership(sessionID: sessionID, epoch: epoch)
        func isReleased(_ server: Server) -> Bool {
            server.ownership == ownership && !retainedServerIDs.contains(server.family.serverID)
        }
        let released = servers.filter(isReleased)
        guard !released.isEmpty else {
            return
        }
        servers.removeAll(where: isReleased)
        for server in released {
            await server.disconnectIfOwned()
        }
    }
}
