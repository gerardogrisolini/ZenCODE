import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime

// Shared only by this suite's thematic files. Domain-specific fixtures remain
// private beside the scenarios that use them.
func builtInDirectSubAgentProfileResolver(
    _ payload: DirectSubAgentRuntime.RequestedAgentPayload
) -> AgentProfile? {
    DirectSubAgentRuntime.agentProfile(
        matching: payload,
        in: AgentProfileStore.defaultProfiles()
    )
}

extension DirectSubAgentRuntime {
    /// Runtime with an injected profile resolver and, optionally, injected
    /// model and profile catalogs. As for any caller-supplied resolver, the
    /// live manifest reads are not coordinated.
    init(
        contextualBackendFactory: @escaping DirectSubAgentContextualBackendFactory,
        profileResolver: @escaping DirectSubAgentProfileResolver,
        modelCatalogProvider: @escaping DirectSubAgentModelCatalogProvider
            = DirectSubAgentRuntime.liveModelCatalogProvider,
        profileCatalogProvider: @escaping DirectSubAgentProfileCatalogProvider
            = DirectSubAgentRuntime.liveProfileCatalogProvider,
        parentProfileID: String? = nil,
        parentProfileName: String? = nil,
        parentProfileRole: AgentProfileRole? = nil
    ) {
        self.init(
            contextualBackendFactory: contextualBackendFactory,
            profileResolver: profileResolver,
            modelCatalogProvider: modelCatalogProvider,
            profileCatalogProvider: profileCatalogProvider,
            coordinatesLiveManifestReads: false,
            parentProfileID: parentProfileID,
            parentProfileName: parentProfileName,
            parentProfileRole: parentProfileRole
        )
    }
}

func makeDirectSubAgentRuntime(backend: any AgentRuntimeBackend) -> DirectSubAgentRuntime {
    DirectSubAgentRuntime(
        contextualBackendFactory: { _ in backend },
        profileResolver: builtInDirectSubAgentProfileResolver
    )
}

// The `agent.*` and `tasks.*` tools by who may use them. A root session may use
// all twelve; a delegated session is refused the root-only tools, and the
// task-reporting tools unless its session is bound to a task.
let delegatedSurfaceRootOnlyToolNames: [String] = [
    "agent.create", "agent.wait", "agent.close",
    "tasks.create", "tasks.retry", "tasks.cancel",
]

let delegatedSurfaceTaskReportingToolNames: [String] = [
    "tasks.list", "tasks.get", "tasks.update",
]

let delegatedSurfaceCollaborationToolNames: [String] = [
    "agent.list", "agent.get", "agent.message",
]

/// The six `agent.*` tools.
let delegatedSurfaceAgentToolNames: Set<String> = Set(
    (delegatedSurfaceRootOnlyToolNames + delegatedSurfaceCollaborationToolNames)
        .filter { $0.hasPrefix("agent.") }
)

/// A tool call as a model emits it: `arguments` are also serialized, with
/// sorted keys, into the JSON text of the call.
func directToolCall(
    name: String,
    arguments: [String: Any]
) -> DirectAgentToolCall {
    let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
    return DirectAgentToolCall(
        id: UUID().uuidString,
        name: name,
        argumentsObject: arguments,
        argumentsJSON: data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    )
}

/// Runs `operation` with the support directory scoped to a throwaway one, so
/// that no profile, feature status, project selection, or checkpoint is read
/// from `~/.zencode`, and hands it a throwaway working directory that exists
/// on disk. Both live in one directory named after a fresh UUID, which is
/// removed when `operation` ends.
func withDelegatedSurfaceSupportDirectory(
    _ operation: (_ workingDirectory: URL) async throws -> Void
) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "zencode-delegated-surface-\(UUID().uuidString)",
        isDirectory: true
    )
    let supportDirectory = root.appendingPathComponent("support", isDirectory: true)
    let workingDirectory = root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(
        at: supportDirectory,
        withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
        at: workingDirectory,
        withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    try await AppStorageDirectory.withSupportDirectoryURL(supportDirectory) {
        try await operation(workingDirectory)
    }
}

final class SubAgentFactoryRecorder: Sendable {
    private let recordedContexts = Mutex<[DirectSubAgentRuntime.BackendContext]>([])

    var contexts: [DirectSubAgentRuntime.BackendContext] {
        recordedContexts.withLock { $0 }
    }

    func append(_ context: DirectSubAgentRuntime.BackendContext) {
        recordedContexts.withLock { $0.append(context) }
    }
}

extension DirectSubAgentRuntime {
    /// `createAgents`, `agent.message`, and shared-chat wake-ups install a
    /// single `runTask` synchronously. Await the captured tasks themselves so
    /// tests observe a completed turn rather than an arbitrary `agent.wait`
    /// polling deadline.
    func waitForDirectSubAgentTestWorkLoops(agentID: String? = nil) async {
        let tasks: [Task<Void, Never>]
        if let agentID, let task = agents[agentID]?.runTask {
            tasks = [task]
        } else if agentID != nil {
            tasks = []
        } else {
            tasks = agents.values.compactMap(\.runTask)
        }
        for task in tasks {
            await task.value
        }
    }
}
