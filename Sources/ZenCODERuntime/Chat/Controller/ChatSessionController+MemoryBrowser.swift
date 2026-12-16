//
//  ChatSessionController+MemoryBrowser.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation

extension ChatSessionController {
    /// The reads of ``memoryBrowser()`` before it gives up on a selection
    /// that keeps changing while the grant is read.
    private static let memoryBrowserAttempts = 3

    /// The memory of the selected agent as a host browses it
    /// (``ChatMemoryBrowser``): its graph
    /// (``MemoryGraphTarget/forSession(agent:workingDirectory:)``: the
    /// Assistant's global graph, otherwise the workspace graph of
    /// ``workingDirectory``),
    /// the name of the selected agent as the author (`nil` without one), and
    /// the actions the session's effective tool grant allows now
    /// (``ChatMemoryEntryActions/init(allowedToolNames:)``), the grant the
    /// session's own model runs with, external tools left undiscovered.
    ///
    /// The browser does not follow the session: ask for a new one right
    /// before each write. When the selected agent changes while the grant is
    /// read, the grant is read again for the new agent; a selection that
    /// keeps changing gets a browser that allows no action.
    public func memoryBrowser() async -> ChatMemoryBrowser {
        var agent = selection.agent
        for _ in 0..<Self.memoryBrowserAttempts {
            let allowedToolNames = await selectedAllowedToolNames(discoverExternalTools: false)
            let current = selection.agent
            if current?.id == agent?.id, current?.name == agent?.name {
                return ChatMemoryBrowser(
                    workspace: workingDirectory,
                    author: agent?.name,
                    actions: ChatMemoryEntryActions(allowedToolNames: allowedToolNames),
                    graphTarget: .forSession(agent: agent, workingDirectory: workingDirectory)
                )
            }
            agent = current
        }
        return ChatMemoryBrowser(
            workspace: workingDirectory,
            author: agent?.name,
            actions: [],
            graphTarget: .forSession(agent: agent, workingDirectory: workingDirectory)
        )
    }
}
