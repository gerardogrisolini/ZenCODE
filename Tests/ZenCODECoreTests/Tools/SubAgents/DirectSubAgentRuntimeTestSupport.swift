import Foundation
import Synchronization
import Testing
import ToolCore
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

// MARK: - Delegated coordinator

/// The profiles of the delegated-coordinator fixtures, all system profiles:
/// the Developer, whose sub-agents tools grant `agent.create`, and the Planner
/// and the Builder, which do not. None has a model binding, so every agent
/// inherits the main session model.
let delegatedCoordinatorProfiles: [AgentProfile] = AgentProfileStore.defaultProfiles()
    .filter { [.developer, .planner, .builder].contains($0.role) }

/// A runtime whose profile catalog is ``delegatedCoordinatorProfiles``: every
/// child uses `backend`, unless the fixture was made with a backend of its
/// own for the delegated coordinator, every backend context the factory
/// receives is in `recorder`, and `orchestrator` is the task orchestrator the
/// runtime shares unless the fixture was made without one.
struct DelegatedCoordinatorFixture {
    let orchestrator: SessionTaskOrchestrator
    let backend: CapturingSubAgentRuntimeBackend
    let recorder: SubAgentFactoryRecorder
    let runtime: DirectSubAgentRuntime
    let workingDirectory: URL
}

/// Makes a ``DelegatedCoordinatorFixture``. Call it inside
/// ``withDelegatedSurfaceSupportDirectory(_:)``: the profile grants and the
/// project selection are read from the support directory.
///
/// - Parameters:
///   - installsTaskOrchestrator: Whether the runtime shares the fixture's
///     orchestrator; with `false` it has none.
///   - sharedChatSenderID: The agent ID of a runtime owned by a delegated
///     agent; `nil` makes the runtime of the root coordinator.
///   - factoryFailure: Thrown by the backend factory instead of returning
///     `backend`, after the context is recorded.
///   - backend: The backend of every child; one that blocks its prompts
///     keeps an agent given a prompt running.
///   - coordinatorBackend: The backend of the delegated coordinator, when it
///     must differ from the one of its sub-agents (for example to fail or
///     block only its prompts); `nil` gives it `backend`.
///   - subAgentBackends: The backend of each child whose requested name is a
///     key, instead of `backend` (for example to block only one sub-agent's
///     prompts, or to observe the shutdown of each sub-agent apart).
///   - factoryHook: Runs in the backend factory, after the context is
///     recorded and before `factoryFailure`, with the fixture's runtime. The
///     factory runs on the runtime's actor, so the hook may enter it with
///     `assumeIsolated`.
///   - profileCatalogHook: Runs whenever the runtime reads its profile
///     catalog, with the fixture's runtime: while it prepares a batch that
///     requests the delegated coordinator or holds a `profileRole` item,
///     before any reservation. The read runs on the runtime's actor, so the
///     hook may enter it with `assumeIsolated`.
///   - parentProfileID: The profile ID of the root coordinator; with
///     `parentProfileName`, a child with that profile inherits the grant the
///     root passes to `createAgents`.
///   - parentProfileRole: The role of the root coordinator's profile: an
///     `organizer` delegates to known projects.
func makeDelegatedCoordinatorFixture(
    workingDirectory: URL,
    installsTaskOrchestrator: Bool = true,
    sharedChatSenderID: String? = nil,
    factoryFailure: (any Error & Sendable)? = nil,
    backend: CapturingSubAgentRuntimeBackend = CapturingSubAgentRuntimeBackend(),
    coordinatorBackend: CapturingSubAgentRuntimeBackend? = nil,
    subAgentBackends: [String: CapturingSubAgentRuntimeBackend] = [:],
    factoryHook: (@Sendable (DirectSubAgentRuntime, DirectSubAgentRuntime.BackendContext) -> Void)? = nil,
    profileCatalogHook: (@Sendable (DirectSubAgentRuntime) -> Void)? = nil,
    parentProfileID: String? = nil,
    parentProfileName: String? = nil,
    parentProfileRole: AgentProfileRole? = nil
) async -> DelegatedCoordinatorFixture {
    let orchestrator = SessionTaskOrchestrator()
    let recorder = SubAgentFactoryRecorder()
    let profiles = delegatedCoordinatorProfiles
    // The factory exists before the runtime it belongs to; a weak reference
    // hands the runtime to the hook without a retain cycle.
    let runtimeReference = WeakSubAgentRuntimeReference()
    let runtime = DirectSubAgentRuntime(
        contextualBackendFactory: { context in
            recorder.append(context)
            if let factoryHook, let runtime = runtimeReference.runtime {
                factoryHook(runtime, context)
            }
            if let factoryFailure {
                throw factoryFailure
            }
            if context.isDelegatedCoordinator, let coordinatorBackend {
                return coordinatorBackend
            }
            if !context.isDelegatedCoordinator,
               let subAgentBackend = subAgentBackends[context.requestedName] {
                return subAgentBackend
            }
            return backend
        },
        profileResolver: { payload in
            DirectSubAgentRuntime.agentProfile(matching: payload, in: profiles)
        },
        modelCatalogProvider: DirectSubAgentRuntime.liveModelCatalogProvider,
        profileCatalogProvider: {
            if let profileCatalogHook, let runtime = runtimeReference.runtime {
                profileCatalogHook(runtime)
            }
            return profiles
        },
        coordinatesLiveManifestReads: false,
        sharedChatSenderID: sharedChatSenderID,
        parentProfileID: parentProfileID,
        parentProfileName: parentProfileName,
        parentProfileRole: parentProfileRole
    )
    runtimeReference.set(runtime)
    if installsTaskOrchestrator {
        await runtime.installTaskOrchestrator(orchestrator)
    }
    return DelegatedCoordinatorFixture(
        orchestrator: orchestrator,
        backend: backend,
        recorder: recorder,
        runtime: runtime,
        workingDirectory: workingDirectory
    )
}

/// A weak reference to a runtime, set once the runtime exists.
final class WeakSubAgentRuntimeReference: Sendable {
    private struct Reference {
        weak var runtime: DirectSubAgentRuntime?
    }

    private let storage = Mutex(Reference())

    var runtime: DirectSubAgentRuntime? {
        storage.withLock { $0.runtime }
    }

    func set(_ runtime: DirectSubAgentRuntime) {
        storage.withLock { $0.runtime = runtime }
    }
}

/// An action that runs at most once, the first time it is fired once armed:
/// a backend's `onShutdown` fires it to act in the middle of an exit, at the
/// moment that backend shuts down. Firing it before it is armed, or again,
/// does nothing.
actor OneShotAsyncHook {
    private var action: (@Sendable () async -> Void)?

    func arm(_ action: @escaping @Sendable () async -> Void) {
        self.action = action
    }

    func fire() async {
        guard let action else { return }
        self.action = nil
        await action()
    }
}

/// A value that a hook or a task stores for the test to read afterwards.
actor AsyncValueBox<Value: Sendable> {
    private(set) var value: Value?

    func store(_ value: Value) {
        self.value = value
    }
}

/// An `agent.create` item that requests the delegated coordinator: `name`,
/// `coordinator: true`, and the Developer profile unless `fields` names
/// another `profile` or a `profileRole`; `fields` override the defaults.
func delegatedCoordinatorItem(
    name: String = "coordinator",
    _ fields: [String: JSONValue] = [:]
) -> JSONValue {
    var item: [String: JSONValue] = [
        "name": .string(name),
        "coordinator": .bool(true),
    ]
    if fields["profileRole"] == nil {
        item["profile"] = .string("Developer")
    }
    item.merge(fields) { $1 }
    return .object(item)
}

/// Creates the delegated coordinator of `rootSessionID` from the root runtime
/// of `fixture`, with the root grant `parentAllowedToolNames` (unrestricted by
/// default) and `delegatingSessionID` as the session that delegates it, and
/// returns the snapshot of the coordinator it created: the one named `name`
/// that is neither closed nor failed, not an earlier coordinator of the root.
@discardableResult
func createDelegatedCoordinator(
    in fixture: DelegatedCoordinatorFixture,
    name: String = "coordinator",
    _ fields: [String: JSONValue] = [:],
    rootSessionID: String = "root",
    parentAllowedToolNames: Set<String>? = nil,
    delegatingSessionID: String? = nil
) async throws -> DirectSubAgentRuntime.AgentSnapshot {
    _ = try await fixture.runtime.createAgents(
        arguments: ["agents": .array([delegatedCoordinatorItem(name: name, fields)])],
        workingDirectory: fixture.workingDirectory,
        parentAllowedToolNames: parentAllowedToolNames,
        rootSessionID: rootSessionID,
        delegatingSessionID: delegatingSessionID
    )
    return try #require(
        await fixture.runtime.snapshots().first {
            $0.rootSessionID == rootSessionID
                && $0.isDelegatedCoordinator
                && $0.name == name
                && $0.status != .closed
                && $0.status != .failed
        }
    )
}

/// Runs the tool `name` with `arguments` on the root runtime of `fixture`
/// through the borrowed surface, as the agent `senderID` of `rootSessionID`
/// would, and returns its output.
func executeBorrowedTool(
    _ name: String,
    _ arguments: [String: Any] = [:],
    as senderID: String,
    in fixture: DelegatedCoordinatorFixture,
    rootSessionID: String = "root"
) async throws -> String {
    let toolCall = directToolCall(name: name, arguments: arguments)
    return try await fixture.runtime.executeBorrowedSubAgentTool(
        senderID: senderID,
        rootSessionID: rootSessionID,
        toolCall: AgentBorrowedToolCall(
            id: toolCall.id,
            name: toolCall.name,
            argumentsJSON: toolCall.argumentsJSON
        )
    )
}

/// The executor of a delegated coordinator, built as its backend builds it:
/// a sub-agent's execution context flagged as the delegated coordinator, the
/// `agent.*` surface borrowed from the root runtime as the coordinator, the
/// fixture's task orchestrator, and no installed feature unless given. Its
/// calls run in the coordinator's session, directory, and grant.
struct DelegatedCoordinatorExecutor {
    let executor: DirectToolExecutor
    let coordinatorID: String
    let workingDirectory: URL
    let allowedToolNames: Set<String>?

    var sessionID: String { "\(coordinatorID)_session" }

    /// Runs `name` as the delegated coordinator and returns its output.
    func run(_ name: String, _ arguments: [String: Any] = [:]) async throws -> String {
        try await executor.executeThrowingResult(
            sessionID: sessionID,
            toolCall: directToolCall(name: name, arguments: arguments),
            workingDirectory: workingDirectory,
            allowedToolNames: allowedToolNames
        ).output
    }

    func shutdown() async {
        await executor.shutdown()
    }
}

/// Makes the ``DelegatedCoordinatorExecutor`` of the active delegated
/// coordinator of `rootSessionID` in `fixture`, with `swiftFeatureRuntime` and
/// the execution context `toolExecutionContext` (by default only the
/// sub-agent and delegated-coordinator flags; see
/// ``subAgentToolExecutionContext(_:)`` for the whole identity its backend
/// would give it).
func makeDelegatedCoordinatorExecutor(
    in fixture: DelegatedCoordinatorFixture,
    rootSessionID: String = "root",
    swiftFeatureRuntime: SwiftFeatureRuntime = SwiftFeatureRuntime(features: []),
    toolExecutionContext: ToolExecutionContext = ToolExecutionContext(
        isSubAgent: true,
        isDelegatedCoordinator: true
    )
) async throws -> DelegatedCoordinatorExecutor {
    let coordinator = try #require(
        await fixture.runtime.activeDelegatedCoordinator(rootSessionID: rootSessionID)
    )
    let runtime = fixture.runtime
    let coordinatorID = coordinator.id
    let executor = DirectToolExecutor(
        swiftFeatureRuntime: swiftFeatureRuntime,
        borrowedSubAgentToolExecutor: { toolCall in
            try await runtime.executeBorrowedSubAgentTool(
                senderID: coordinatorID,
                rootSessionID: rootSessionID,
                toolCall: toolCall
            )
        },
        toolExecutionContext: toolExecutionContext,
        subAgentContextualBackendFactory: { _ in
            throw DirectSubAgentBackendFactoryError.unavailable
        }
    )
    await executor.installTaskOrchestrator(fixture.orchestrator)
    return DelegatedCoordinatorExecutor(
        executor: executor,
        coordinatorID: coordinatorID,
        workingDirectory: coordinator.workingDirectory,
        allowedToolNames: coordinator.allowedToolNames
    )
}

/// The tool execution identity that a backend built from the sub-agent
/// backend context `context` gives its executor: agent, profile, delegating
/// session, inheritance of the feature exposures, and delegated-coordinator
/// flag, through the configuration path every backend uses.
func subAgentToolExecutionContext(
    _ context: DirectSubAgentRuntime.BackendContext
) -> ToolExecutionContext {
    AgentRuntimeConfiguration(
        modelID: "test-model",
        workingDirectory: URL(fileURLWithPath: "/tmp", isDirectory: true),
        maxToolRounds: 1,
        toolAuthorizationHandler: nil
    )
    .applyingSubAgentBackendContext(context)
    .toolExecutionContext(modelID: nil, isSubAgent: true)
}

extension DirectSubAgentRuntimeTests {
    /// The refusal of `agent.create` for the root session that `coordinator`
    /// coordinates.
    static func supervisedRootAgentCreateDenial(
        _ coordinator: DirectSubAgentRuntime.AgentSnapshot
    ) -> SessionTaskOrchestratorError {
        .permissionDenied(
            "Delegated coordinator '\(coordinator.name)' (\(coordinator.id)) coordinates this session, "
                + "so agent.create is unavailable here. Steer it with agent.message, or close it "
                + "with agent.close to take coordination back."
        )
    }
}

extension DirectSubAgentRuntime {
    /// Yields until at least `count` waits of this runtime are suspended
    /// (``suspendedWakeWaiterCount``): an `agent.wait`, an `awaitReply`, or an
    /// exit waiting for the end of a delegated coordinator's role. The
    /// deadline is only a safety net, so a regression fails instead of
    /// hanging.
    func waitUntilSuspendedWakeWaiters(_ count: Int = 1) async {
        let deadline = ContinuousClock.now + .seconds(30)
        while suspendedWakeWaiterCount < count, ContinuousClock.now < deadline {
            await Task.yield()
        }
    }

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

    /// Queues `prompt` for `agentID` and returns the work loop it runs in,
    /// read in the same actor turn. Await it to observe the whole turn: a
    /// failure or a cancellation releases `runTask` before its teardown
    /// ends, so ``waitForDirectSubAgentTestWorkLoops(agentID:)`` could miss it.
    func queuePromptCapturingWorkLoop(
        _ prompt: String,
        for agentID: String
    ) throws -> Task<Void, Never>? {
        try queuePrompt(prompt, for: agentID)
        return agents[agentID]?.runTask
    }
}
