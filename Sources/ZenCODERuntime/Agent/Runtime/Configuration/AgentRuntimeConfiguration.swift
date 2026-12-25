//
//  AgentRuntimeConfiguration.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

public import ToolCore
import Foundation

public enum AgentLocalExecAccessMode: CaseIterable, Equatable, Sendable {
    case standard
    case fullAccess

    public var next: AgentLocalExecAccessMode {
        switch self {
        case .standard: return .fullAccess
        case .fullAccess: return .standard
        }
    }

}

/// Dynamic turn context propagated while a runtime backend executes one prompt.
///
/// Tool executors construct ``AgentToolAuthorizationRequest`` values in several
/// modules. Keeping the turn identity in a task-local lets those existing call
/// sites remain source compatible while still binding every authorization
/// request to the prompt that initiated it.
public enum AgentToolAuthorizationContext {
    @TaskLocal public static var turnID: UUID? = nil
}

public struct AgentToolAuthorizationRequest: Sendable, Equatable {
    /// Identifies a delegated sub-agent as the origin of an authorization
    /// request, together with the operator session that owns its delegation
    /// tree.
    ///
    /// A sub-agent runs in its own private session and outlives the turn that
    /// spawned it, so its requests can never match a live turn/session pair.
    /// The runner routes them on this identity instead, which is why the
    /// identity is minted by the runtime from the child tool executor's own
    /// state and is never read from model output or tool arguments: a forgeable
    /// identity would let a call borrow another session's operator consent.
    public struct DelegatedIdentity: Sendable, Equatable {
        /// The delegated agent that issued the tool call.
        public let agentID: String
        /// The operator-facing session that started the delegation tree.
        public let rootSessionID: String

        public init(agentID: String, rootSessionID: String) {
            self.agentID = agentID
            self.rootSessionID = rootSessionID
        }
    }

    /// The unique prompt/turn that owns this authorization request.
    ///
    /// This is optional only for source compatibility with callers that build a
    /// request outside a running agent turn. The runner fails such requests
    /// closed rather than guessing a concurrent prompt handler.
    public let turnID: UUID?
    public let sessionID: String?
    public let toolCallID: String
    public let toolName: String
    public let title: String
    public let kind: String
    public let command: String
    public let workingDirectory: String
    /// Non-nil only for requests raised by a delegated sub-agent. The
    /// coordinator's own executor never sets it, so the turn-scoped path stays
    /// exactly as strict as before.
    public let delegatedIdentity: DelegatedIdentity?
    /// The name of the delegated agent that asks, as the runner resolved it
    /// for presentation (the agent's id when it has no name), once the runner
    /// named that agent in ``title`` (``namingDelegatedAgent(_:)``); `nil`
    /// otherwise. Presentation only: nothing routes or caches on it.
    public let delegatedAgentName: String?

    public init(
        turnID: UUID? = AgentToolAuthorizationContext.turnID,
        sessionID: String?,
        toolCallID: String,
        toolName: String,
        title: String,
        kind: String,
        command: String,
        workingDirectory: String,
        delegatedIdentity: DelegatedIdentity? = nil,
        delegatedAgentName: String? = nil
    ) {
        self.turnID = turnID
        self.sessionID = sessionID
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.title = title
        self.kind = kind
        self.command = command
        self.workingDirectory = workingDirectory
        self.delegatedIdentity = delegatedIdentity
        self.delegatedAgentName = delegatedAgentName
    }

    /// Returns a copy that differs only in the operator-facing title.
    ///
    /// Presentation is deliberately the only thing this changes: every field
    /// the runner routes on, and every field consent caching keys on (tool name
    /// and command), is carried over untouched.
    public func withTitle(_ title: String) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            turnID: turnID,
            sessionID: sessionID,
            toolCallID: toolCallID,
            toolName: toolName,
            title: title,
            kind: kind,
            command: command,
            workingDirectory: workingDirectory,
            delegatedIdentity: delegatedIdentity,
            delegatedAgentName: delegatedAgentName
        )
    }

    /// Returns a copy whose title names the delegated agent `name` that asks
    /// (`[agent <name>] <title>`), as the terminal and Telegram show it, and
    /// that keeps `name` in ``delegatedAgentName`` for a channel that shows
    /// the agent elsewhere (``titleWithoutDelegatedAgent``). Like
    /// ``withTitle(_:)``, nothing the runner routes on or consent caching keys
    /// on changes.
    public func namingDelegatedAgent(_ name: String) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            turnID: turnID,
            sessionID: sessionID,
            toolCallID: toolCallID,
            toolName: toolName,
            title: Self.delegatedAgentTitlePrefix(name) + title,
            kind: kind,
            command: command,
            workingDirectory: workingDirectory,
            delegatedIdentity: delegatedIdentity,
            delegatedAgentName: name
        )
    }

    /// ``title`` without the delegated agent ``namingDelegatedAgent(_:)``
    /// named in it: the title itself when no agent was named.
    public var titleWithoutDelegatedAgent: String {
        guard let delegatedAgentName else { return title }
        let prefix = Self.delegatedAgentTitlePrefix(delegatedAgentName)
        guard title.hasPrefix(prefix) else { return title }
        return String(title.dropFirst(prefix.count))
    }

    private static func delegatedAgentTitlePrefix(_ name: String) -> String {
        "[agent \(name)] "
    }
}

public typealias AgentToolAuthorizationHandler = @Sendable (AgentToolAuthorizationRequest) async -> Bool

public struct AgentToolCall: Sendable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(
        id: String,
        name: String,
        argumentsJSON: String
    ) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

public typealias AgentBorrowedToolCall = AgentToolCall
public typealias AgentToolExecutor = @Sendable (AgentToolCall) async throws -> String
public typealias AgentBorrowedToolExecutor = AgentToolExecutor
public typealias AgentRuntimeBackendFactory = @Sendable (
    AgentRuntimeConfiguration,
    DirectMCPToolRuntime
) throws -> any AgentRuntimeBackend

public struct AgentToolProvider: Sendable {
    public let tools: [ToolDescriptor]
    public let executor: AgentToolExecutor

    public init(
        tools: [ToolDescriptor],
        executor: @escaping AgentToolExecutor
    ) {
        self.tools = ToolDescriptor.canonicalized(tools)
        self.executor = executor
    }
}

public struct AgentRuntimeConfiguration: Sendable {
    public private(set) var modelID: String?
    public private(set) var workingDirectory: URL
    public private(set) var configuredContextWindowLimit: Int?
    public private(set) var generationParameterOverrides: AgentGenerationParameterOverrides
    public private(set) var maxToolRounds: Int
    public private(set) var maxOutputTokens: Int?
    public private(set) var appMode: Bool
    public private(set) var locksModelToSession: Bool
    public private(set) var toolAuthorizationHandler: AgentToolAuthorizationHandler?
    public private(set) var agentID: String?
    public private(set) var agentName: String?
    /// Stable profile identity used to decide whether a delegated child may
    /// inherit the coordinator's effective session allowlist.
    public private(set) var profileID: String?
    public private(set) var profileName: String?
    /// Role of the selected profile; with ``profileID`` it tells whether the
    /// session is the Assistant's
    /// (``AgentProfileStore/isAssistant(profileID:role:)``). `nil` when no
    /// profile is selected.
    public private(set) var profileRole: AgentProfileRole?
    /// ID of the session that delegated this sub-agent with `agent.create`,
    /// projected into the child's ``ToolExecutionContext``; `nil` for a
    /// top-level session.
    public private(set) var delegatingSessionID: String?
    /// Whether this sub-agent reads the feature exposures of
    /// ``delegatingSessionID``, projected into the child's
    /// ``ToolExecutionContext``; `false` for a top-level session.
    public private(set) var inheritsFeatureExposures: Bool
    /// Whether this sub-agent is the delegated coordinator of its root session
    /// (`coordinator: true` of `agent.create`), projected into the child's
    /// ``ToolExecutionContext``; `false` for any other session.
    public private(set) var isDelegatedCoordinator: Bool
    /// The session's feature runtime, which a backend factory must reuse when
    /// it builds a backend. Reusing it keeps the feature processes (and the
    /// connections they hold, such as one the user had to authorize) alive
    /// when the backend is rebuilt, for example after a model or agent change.
    /// `nil` lets the backend create its own runtime.
    public private(set) var swiftFeatureRuntime: SwiftFeatureRuntime?
    /// The in-memory history the executor of a backend built from this
    /// configuration records its tool calls in (``ToolCallHistory``), or `nil`
    /// to record nothing. Only the terminal's `AgentCoreSessionRunner` sets
    /// one, its own, which outlives every backend it builds, so a backend
    /// rebuilt for a model, agent, or working-directory change keeps the calls
    /// already recorded. The configuration of every delegated agent descends
    /// from its parent's (`applyingSubAgentBackendContext(_:)`), so the history
    /// reaches the executors of the agents too, nested ones included.
    private(set) var toolCallHistory: ToolCallHistory?

    /// Where the background jobs of a backend built from this configuration are
    /// followed from (``DirectExecJobRegistry``): the one of the runner, which
    /// outlives the backend. As the history above, it reaches the executors of
    /// the delegated agents.
    private(set) var execJobRegistry: DirectExecJobRegistry?

    public init(
        modelID: String?,
        workingDirectory: URL,
        configuredContextWindowLimit: Int? = nil,
        generationParameterOverrides: AgentGenerationParameterOverrides = AgentGenerationParameterOverrides(),
        maxToolRounds: Int,
        maxOutputTokens: Int? = nil,
        appMode: Bool = false,
        locksModelToSession: Bool = false,
        toolAuthorizationHandler: AgentToolAuthorizationHandler?,
        agentID: String? = nil,
        agentName: String? = nil,
        profileID: String? = nil,
        profileName: String? = nil,
        profileRole: AgentProfileRole? = nil,
        delegatingSessionID: String? = nil,
        inheritsFeatureExposures: Bool = false,
        isDelegatedCoordinator: Bool = false,
        swiftFeatureRuntime: SwiftFeatureRuntime? = nil
    ) {
        self.modelID = modelID?.nilIfBlank
        self.workingDirectory = workingDirectory
        self.configuredContextWindowLimit = configuredContextWindowLimit.map {
            min(max($0, 1), 1_048_576)
        }
        self.generationParameterOverrides = generationParameterOverrides.normalized()
        self.maxToolRounds = AgentToolRoundPolicy.normalizedMaxToolRounds(maxToolRounds)
        self.maxOutputTokens = maxOutputTokens
        self.appMode = appMode
        self.locksModelToSession = locksModelToSession
        self.toolAuthorizationHandler = toolAuthorizationHandler
        self.agentID = agentID?.nilIfBlank
        self.agentName = agentName?.nilIfBlank
        self.profileID = profileID?.nilIfBlank
        self.profileName = profileName?.nilIfBlank
        self.profileRole = profileRole
        self.delegatingSessionID = delegatingSessionID?.nilIfBlank
        self.inheritsFeatureExposures = inheritsFeatureExposures
        self.isDelegatedCoordinator = isDelegatedCoordinator
        self.swiftFeatureRuntime = swiftFeatureRuntime
    }

    public func withModelID(_ modelID: String?) -> AgentRuntimeConfiguration {
        renormalized { $0.modelID = modelID }
    }

    public func withModelSettings(
        configuredContextWindowLimit: Int?,
        generationParameterOverrides: AgentGenerationParameterOverrides?
    ) -> AgentRuntimeConfiguration {
        renormalized {
            $0.configuredContextWindowLimit = configuredContextWindowLimit
            $0.generationParameterOverrides = generationParameterOverrides ?? AgentGenerationParameterOverrides()
        }
    }

    public func withToolAuthorizationHandler(
        _ toolAuthorizationHandler: AgentToolAuthorizationHandler?
    ) -> AgentRuntimeConfiguration {
        renormalized { $0.toolAuthorizationHandler = toolAuthorizationHandler }
    }

    /// This configuration carrying the session's feature runtime (see
    /// ``swiftFeatureRuntime``); `nil` leaves the backend to create its own.
    public func withSwiftFeatureRuntime(
        _ swiftFeatureRuntime: SwiftFeatureRuntime?
    ) -> AgentRuntimeConfiguration {
        renormalized { $0.swiftFeatureRuntime = swiftFeatureRuntime }
    }

    /// This configuration carrying `toolCallHistory` (see
    /// ``toolCallHistory``); `nil` records nothing.
    func withToolCallHistory(
        _ toolCallHistory: ToolCallHistory?
    ) -> AgentRuntimeConfiguration {
        renormalized { $0.toolCallHistory = toolCallHistory }
    }

    /// This configuration carrying `execJobRegistry` (see
    /// ``execJobRegistry``).
    func withExecJobRegistry(
        _ execJobRegistry: DirectExecJobRegistry?
    ) -> AgentRuntimeConfiguration {
        renormalized { $0.execJobRegistry = execJobRegistry }
    }

    public func withProfileIdentity(
        profileID: String?,
        profileName: String?,
        profileRole: AgentProfileRole?
    ) -> AgentRuntimeConfiguration {
        renormalized {
            $0.profileID = profileID
            $0.profileName = profileName
            $0.profileRole = profileRole
        }
    }

    public func withToolExecutionIdentity(
        agentID: String?,
        agentName: String?
    ) -> AgentRuntimeConfiguration {
        renormalized {
            $0.agentID = agentID
            $0.agentName = agentName
        }
    }

    /// This configuration for a sub-agent delegated by the session
    /// `delegatingSessionID` (see ``delegatingSessionID``), reading that
    /// session's feature exposures when `inheritsFeatureExposures` (see
    /// ``inheritsFeatureExposures``).
    public func withDelegatingSessionID(
        _ delegatingSessionID: String?,
        inheritsFeatureExposures: Bool
    ) -> AgentRuntimeConfiguration {
        renormalized {
            $0.delegatingSessionID = delegatingSessionID
            $0.inheritsFeatureExposures = inheritsFeatureExposures
        }
    }

    /// This configuration for the delegated coordinator of its root session
    /// (see ``isDelegatedCoordinator``), or, with `false`, for any other
    /// session.
    public func withDelegatedCoordinator(
        _ isDelegatedCoordinator: Bool
    ) -> AgentRuntimeConfiguration {
        renormalized { $0.isDelegatedCoordinator = isDelegatedCoordinator }
    }

    /// The identity a backend built from this configuration attaches to the
    /// tool executions of its executor: the agent and profile identity, the
    /// delegating session, and the flags that shape what the executor offers
    /// (``inheritsFeatureExposures``, ``isDelegatedCoordinator``). `modelID` is
    /// the one the backend runs, which each backend resolves from its own
    /// provider; `isSubAgent` says whether the backend serves a sub-agent.
    func toolExecutionContext(
        modelID: String?,
        isSubAgent: Bool
    ) -> ToolExecutionContext {
        ToolExecutionContext(
            agentID: agentID,
            agentName: agentName,
            profileID: profileID,
            profileName: profileName,
            profileRole: profileRole,
            modelID: modelID,
            isSubAgent: isSubAgent,
            delegatingSessionID: delegatingSessionID,
            inheritsFeatureExposures: inheritsFeatureExposures,
            isDelegatedCoordinator: isDelegatedCoordinator
        )
    }

    /// A copy with `change` applied, passed again through the initializer so
    /// every value, changed or not, keeps the initializer's normalization.
    private func renormalized(
        _ change: (inout AgentRuntimeConfiguration) -> Void
    ) -> AgentRuntimeConfiguration {
        var copy = self
        change(&copy)
        var result = AgentRuntimeConfiguration(
            modelID: copy.modelID,
            workingDirectory: copy.workingDirectory,
            configuredContextWindowLimit: copy.configuredContextWindowLimit,
            generationParameterOverrides: copy.generationParameterOverrides,
            maxToolRounds: copy.maxToolRounds,
            maxOutputTokens: copy.maxOutputTokens,
            appMode: copy.appMode,
            locksModelToSession: copy.locksModelToSession,
            toolAuthorizationHandler: copy.toolAuthorizationHandler,
            agentID: copy.agentID,
            agentName: copy.agentName,
            profileID: copy.profileID,
            profileName: copy.profileName,
            profileRole: copy.profileRole,
            delegatingSessionID: copy.delegatingSessionID,
            inheritsFeatureExposures: copy.inheritsFeatureExposures,
            isDelegatedCoordinator: copy.isDelegatedCoordinator,
            swiftFeatureRuntime: copy.swiftFeatureRuntime
        )
        result.toolCallHistory = copy.toolCallHistory
        result.execJobRegistry = copy.execJobRegistry
        return result
    }
}
