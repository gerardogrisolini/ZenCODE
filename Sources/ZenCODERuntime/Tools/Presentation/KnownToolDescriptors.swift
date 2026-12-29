//
//  KnownToolDescriptors.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The tool descriptors a process already knows, and the presentation they
//  give to a tool call rebuilt from a transcript.
//

/// A read-only lookup of the tool descriptors a process already knows, for
/// presentation only.
///
/// A session's history stores a tool call as its ID, name, and arguments
/// (`DirectAgentToolCall` descriptor metadata is runtime-only), so a call
/// rebuilt from that history has no title and no presentation of its own. A
/// surface that replays the history completes it with the descriptor of the
/// call's name, as ``DirectSubAgentRuntime/transcript(agentID:rootSessionID:)``
/// does for a delegated agent.
extension AgentCoreSessionRunner {
    /// The tool descriptors `sessionID` already has, by name, for
    /// presentation only. Nothing here is offered to the model, granted, or
    /// executed.
    ///
    /// The descriptors come from the lookups that never start a discovery or
    /// a backend:
    ///
    /// - the live backend's own, when there is one and it already has the
    ///   session (`AgentRuntimeBackend.knownToolDescriptors(sessionID:)`,
    ///   never `activeToolDescriptors`, which can start a feature's
    ///   `--list-tools` and the consent it can ask for);
    /// - the built-in catalog (`DirectToolCatalog/baseDescriptors`), which is
    ///   available even on a cold process with no backend: the file, search,
    ///   text, process, skill, memory, todo, and sub-agent tools, and the
    ///   feature-management ones;
    /// - the tools of the host's sessions, when something hosts them
    ///   (``sessionToolDescriptors``);
    /// - the loaded features already known
    ///   (`SwiftFeatureRuntime/knownDescriptors(allowedToolNames:excludingFeatureIDs:sessionID:)`,
    ///   the tools a feature declares, or those its last successful discovery
    ///   cached);
    /// - the MCP servers `sessionID` can already see
    ///   (`DirectMCPToolRuntime/knownDescriptors(allowedToolNames:preferredWorkspaceRootURL:sessionID:)`).
    ///
    /// The first descriptor of a name wins, so a live backend's descriptor
    /// stays authoritative over the static catalog's.
    package func knownToolDescriptorLookup(
        sessionID: String
    ) async -> [String: DirectToolDescriptor] {
        var descriptors: [DirectToolDescriptor] = []
        if let backend {
            descriptors.append(contentsOf: await backend.knownToolDescriptors(sessionID: sessionID))
        }
        descriptors.append(contentsOf: DirectToolCatalog.baseDescriptors)
        descriptors.append(contentsOf: sessionToolDescriptors)
        descriptors.append(contentsOf: await swiftFeatureRuntime.knownDescriptors(sessionID: sessionID))
        descriptors.append(contentsOf: await mcpRuntime.knownDescriptors(sessionID: sessionID))
        return Dictionary(
            descriptors.map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

package extension DirectAgentToolCall {
    /// The same call with the title, the presentation, and the host contract of
    /// the descriptor with its name in `descriptorsByName`; the call itself when
    /// it already has a presentation or no descriptor is known. The ID, the name, and
    /// the arguments are unchanged.
    func presented(
        withKnown descriptorsByName: [String: DirectToolDescriptor]
    ) -> DirectAgentToolCall {
        guard presentation == nil,
              let descriptor = descriptorsByName[name] else {
            return self
        }
        return presented(
            descriptorTitle: descriptor.title,
            presentation: descriptor.presentation,
            hostContract: descriptor.hostContract
        )
    }
}
