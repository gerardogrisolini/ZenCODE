import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// Where a prompt queued for an agent comes from.
    public enum PromptOrigin: Sendable {
        /// The `prompt` of the `agent.create` item that created the agent.
        case assignment
        /// Live messages drained from the agent's shared-chat mailbox.
        case sharedChat
        /// A prompt queued directly on the runtime.
        case direct
    }

    public struct AgentWork {
        public let backend: any AgentRuntimeBackend
        public let sessionID: String
        public let prompt: String
        public let origin: PromptOrigin
    }

    public struct AgentSnapshot: Sendable {
        public let id: String
        public let rootSessionID: String
        public let taskID: String?
        public let taskAttemptID: String?
        public let taskAttemptOrdinal: Int?
        public let name: String
        public let profileID: String?
        public let profileName: String?
        /// Role of the profile the agent was created from; `nil` only for a
        /// snapshot built without a profile.
        public let profileRole: AgentProfileRole?
        /// ID of the agent that created this one with `agent.create`; `nil`
        /// when the root session did.
        public let parentAgentID: String?
        /// Whether this agent is the delegated coordinator of its root session
        /// (created with `coordinator: true`).
        public let isDelegatedCoordinator: Bool
        /// Stable identity of the transient overview wave containing this agent.
        public let overviewBatchID: UUID?
        /// Whether this snapshot belongs to the runtime's current overview
        /// wave. This is captured by the runtime together with the snapshot so
        /// presentation never has to infer the wave from array order.
        public let isInCurrentOverviewWave: Bool
        public let status: Status
        public let pending: Bool
        /// Stable configured model reference used for presentation. `modelID`
        /// remains the actual identifier most recently reported by the backend.
        public let configuredModelID: String?
        /// Thinking level the agent's session was created with, from its
        /// model binding; `nil` when the binding sets none. Presentation shows
        /// it after the model.
        public let thinkingSelection: AgentThinkingSelection?
        public let modelID: String?
        public let currentActivity: String?
        /// Typed provenance of `currentActivity`. Presentation must branch on
        /// this instead of inspecting the activity text.
        public let currentActivityKind: ActivityKind?
        /// The reasoning of the thinking phase in progress, every paragraph
        /// included, oldest first, as the live detail of the agent shows it
        /// growing (`currentActivity` keeps only the paragraph in progress,
        /// for the overview's single rewrite slot). Line endings are
        /// normalized to LF and the text is trimmed; `nil` while the phase has
        /// no non-blank reasoning yet. The text stays while the agent writes
        /// the message that follows its reasoning, and is cleared when a tool
        /// call starts or the turn changes: by then the backend's history has
        /// the reasoning, and the transcript shows it. Reasoning after a
        /// message starts a new phase. Kept in memory only.
        public let currentThought: String?
        /// The text of the message the agent is writing, raw, as it arrived so
        /// far, for the live detail of the agent; the overview shows a message
        /// only once it is complete (`currentActivity`). `nil` while no text
        /// has arrived, and again when a tool call starts or the turn ends: by
        /// then the backend's history has the message, and the transcript
        /// shows it. Kept in memory only.
        public let currentMessage: String?
        public let currentActivityRevision: UInt64
        /// The name of the latest tool call of the turn: the one running now
        /// (``currentToolIsRunning``), or the last one completed, kept until
        /// the next model state so the overview row survives the boundary.
        public let currentToolName: String?
        public let currentToolTarget: String?
        /// Whether the call ``currentToolName`` names is still running: `true`
        /// from its start to its completion, `false` once its result arrived
        /// (the name and the target stay) or when there is no call. A live
        /// presentation that draws nothing while a tool runs branches on this,
        /// not on the name alone, so the agent's next message after a call
        /// shows its activity again.
        public let currentToolIsRunning: Bool
        /// Generation metrics of the latest turn, already merged by the
        /// runtime. Presentation renders them inline on the model row.
        public let latestMetrics: DirectAgentGenerationMetrics?
        public let latestContentPreview: String?
        public let latestEventAt: Date?
        public let latestOutput: String?
        public let executionRevision: UInt64
        public let completedExecutionRevision: UInt64
        public let latestOutputRevision: UInt64
        public let latestError: String?
        public let createdAt: Date
        public let updatedAt: Date
        /// The directory the agent's session was created with; `nil` only for
        /// a snapshot built without one.
        public let workingDirectory: URL?

        public init(
            id: String,
            rootSessionID: String = "default",
            taskID: String? = nil,
            taskAttemptID: String? = nil,
            taskAttemptOrdinal: Int? = nil,
            name: String,
            profileID: String? = nil,
            profileName: String? = nil,
            profileRole: AgentProfileRole? = nil,
            parentAgentID: String? = nil,
            isDelegatedCoordinator: Bool = false,
            overviewBatchID: UUID? = nil,
            isInCurrentOverviewWave: Bool = false,
            status: Status,
            pending: Bool,
            configuredModelID: String? = nil,
            thinkingSelection: AgentThinkingSelection? = nil,
            modelID: String? = nil,
            currentActivity: String? = nil,
            currentActivityKind: ActivityKind? = nil,
            currentThought: String? = nil,
            currentMessage: String? = nil,
            currentActivityRevision: UInt64 = 0,
            currentToolName: String? = nil,
            currentToolTarget: String? = nil,
            currentToolIsRunning: Bool = false,
            latestMetrics: DirectAgentGenerationMetrics? = nil,
            latestContentPreview: String? = nil,
            latestEventAt: Date? = nil,
            latestOutput: String?,
            executionRevision: UInt64 = 0,
            completedExecutionRevision: UInt64 = 0,
            latestOutputRevision: UInt64 = 0,
            latestError: String?,
            createdAt: Date,
            updatedAt: Date,
            workingDirectory: URL? = nil
        ) {
            self.id = id
            self.rootSessionID = rootSessionID
            self.taskID = taskID?.nilIfBlank
            self.taskAttemptID = taskAttemptID?.nilIfBlank
            self.taskAttemptOrdinal = taskAttemptOrdinal
            self.name = name
            self.profileID = profileID?.nilIfBlank
            self.profileName = profileName?.nilIfBlank
            self.profileRole = profileRole
            self.parentAgentID = parentAgentID?.nilIfBlank
            self.isDelegatedCoordinator = isDelegatedCoordinator
            self.overviewBatchID = overviewBatchID
            self.isInCurrentOverviewWave = isInCurrentOverviewWave
            self.status = status
            self.pending = pending
            self.configuredModelID = configuredModelID?.nilIfBlank
            self.thinkingSelection = thinkingSelection
            self.modelID = modelID
            self.currentActivity = currentActivity
            self.currentActivityKind = currentActivityKind
            self.currentThought = currentThought
            self.currentMessage = currentMessage
            self.currentActivityRevision = currentActivityRevision
            self.currentToolName = currentToolName
            self.currentToolTarget = currentToolTarget
            self.currentToolIsRunning = currentToolIsRunning
            self.latestMetrics = latestMetrics
            self.latestContentPreview = latestContentPreview
            self.latestEventAt = latestEventAt
            self.latestOutput = latestOutput
            self.executionRevision = executionRevision
            self.completedExecutionRevision = completedExecutionRevision
            self.latestOutputRevision = latestOutputRevision
            self.latestError = latestError
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.workingDirectory = workingDirectory
        }
    }

    public struct RequestedAgentPayload: Sendable {
        public let name: String
        public let profileReference: String?
        public let taskID: String?
        public let prompt: String?

        /// The model reference supplied to `agent.create`, before it is
        /// checked against the resolved profile. A reference may name either
        /// a binding id or its model id.
        public let requestedModelID: String?

        /// The profile-authorized binding selected for this request. This is
        /// intentionally absent until profile resolution has completed.
        public let modelBinding: AgentModelBinding?

        /// Provider selection captured from the same catalog snapshot that
        /// authorized `modelBinding`. It prevents backend creation from repeating
        /// a global lookup after the task has been claimed.
        public let modelSelection: AgentModelSelection?

        /// The directory the sub-agent works in, as supplied to `agent.create`
        /// (absolute or relative to the coordinator's working directory). It is
        /// validated and resolved at creation time, not by the parser.
        public let workingDirectory: String?

        /// Role-based delegation: the runtime resolves the profile for this role
        /// instead of an explicit `profileReference`.
        public let profileRole: AgentProfileRole?

        /// Whether the request is for the delegated coordinator of the root
        /// session (`coordinator: true` of `agent.create`). It is only the
        /// parsed request: creation validates it later.
        public let isCoordinator: Bool

        /// The actual model selected by the authorized binding. Before
        /// selection this mirrors the request so profile resolvers can still
        /// inspect it.
        public var modelID: String? {
            modelBinding?.modelID ?? requestedModelID
        }

        public var capability: Int? {
            modelBinding?.capability
        }

        public init(
            name: String,
            profileReference: String? = nil,
            taskID: String? = nil,
            prompt: String? = nil,
            modelID: String? = nil,
            modelBinding: AgentModelBinding? = nil,
            workingDirectory: String? = nil,
            profileRole: AgentProfileRole? = nil,
            coordinator: Bool = false
        ) {
            self.init(
                name: name,
                profileReference: profileReference,
                taskID: taskID,
                prompt: prompt,
                modelID: modelID,
                modelBinding: modelBinding,
                modelSelection: nil,
                workingDirectory: workingDirectory,
                profileRole: profileRole,
                coordinator: coordinator
            )
        }

        init(
            name: String,
            profileReference: String?,
            taskID: String?,
            prompt: String?,
            modelID: String?,
            modelBinding: AgentModelBinding?,
            modelSelection: AgentModelSelection?,
            workingDirectory: String? = nil,
            profileRole: AgentProfileRole? = nil,
            coordinator: Bool = false
        ) {
            self.name = name
            self.profileReference = profileReference?.nilIfBlank
            self.taskID = taskID?.nilIfBlank
            self.prompt = prompt?.nilIfBlank
            self.requestedModelID = modelID?.nilIfBlank
            self.modelBinding = modelBinding
            self.modelSelection = modelSelection
            self.workingDirectory = workingDirectory?.nilIfBlank
            self.profileRole = profileRole
            self.isCoordinator = coordinator
        }

        func applying(
            modelBinding: AgentModelBinding?,
            modelSelection: AgentModelSelection?
        ) -> RequestedAgentPayload {
            applying(
                profileReference: profileReference,
                modelBinding: modelBinding,
                modelSelection: modelSelection
            )
        }

        /// Same as ``applying(modelBinding:modelSelection:)`` but also replaces
        /// the profile reference, e.g. once a role has been resolved to a profile.
        func applying(
            profileReference: String?,
            modelBinding: AgentModelBinding?,
            modelSelection: AgentModelSelection?
        ) -> RequestedAgentPayload {
            RequestedAgentPayload(
                name: name,
                profileReference: profileReference,
                taskID: taskID,
                prompt: prompt,
                modelID: requestedModelID,
                modelBinding: modelBinding,
                modelSelection: modelSelection,
                workingDirectory: workingDirectory,
                profileRole: profileRole,
                coordinator: isCoordinator
            )
        }
    }

    public struct BackendContext: Sendable {
        public let requestedName: String
        public let profile: AgentProfile?
        /// The reference originally provided to `agent.create`, if any.
        public let requestedModelID: String?
        /// The binding selected and authorized by the resolved profile.
        public let modelBinding: AgentModelBinding?
        /// Provider selection captured with `modelBinding` before any task claim.
        public let modelSelection: AgentModelSelection?
        /// Parent session's SwiftFeatureRuntime, propagated so subagents share the
        /// same discovery cache (consent, `--list-tools` results) instead of each
        /// getting a fresh runtime. `nil` for top-level sessions.
        public let swiftFeatureRuntime: SwiftFeatureRuntime?
        /// Transient live-chat bus inherited from the parent executor. It is not
        /// part of a session snapshot or task graph persistence.
        public let sharedChat: AgentSharedChat?
        /// Stable participant identity of this child in `sharedChat`.
        public let sharedChatSenderID: String?
        /// Root room that contains the coordinator and sibling agents.
        public let sharedChatRoomID: String?
        /// ID of the session that called `agent.create` for this child, before
        /// root-room resolution. A Builder child exposes the features it
        /// builds to it.
        public let delegatingSessionID: String?
        /// Whether this child reads the feature exposures of
        /// `delegatingSessionID` as its own: true only when it was created with
        /// the coordinator's own profile under a restricted grant, which it
        /// inherits.
        public let inheritsFeatureExposures: Bool
        /// Whether this child is the delegated coordinator of its root session
        /// (`coordinator: true` of `agent.create`): it keeps the `agent.*` and
        /// `tasks.*` tools of its grant instead of the surface of an ordinary
        /// sub-agent. `false` for any other child.
        public let isDelegatedCoordinator: Bool

        public init(
            requestedName: String,
            profile: AgentProfile?,
            modelBinding: AgentModelBinding? = nil,
            modelID: String? = nil,
            swiftFeatureRuntime: SwiftFeatureRuntime? = nil,
            sharedChat: AgentSharedChat? = nil,
            sharedChatSenderID: String? = nil,
            sharedChatRoomID: String? = nil,
            delegatingSessionID: String? = nil,
            inheritsFeatureExposures: Bool = false,
            isDelegatedCoordinator: Bool = false
        ) {
            let resolvedBinding: AgentModelBinding?
            if let modelBinding {
                resolvedBinding = modelBinding
            } else if modelID?.nilIfBlank == nil {
                resolvedBinding = profile?.modelBinding(matching: nil)
            } else {
                resolvedBinding = profile?.modelBinding(matching: modelID)
            }
            self.init(
                requestedName: requestedName,
                profile: profile,
                modelBinding: resolvedBinding,
                modelSelection: nil,
                modelID: modelID,
                swiftFeatureRuntime: swiftFeatureRuntime,
                sharedChat: sharedChat,
                sharedChatSenderID: sharedChatSenderID,
                sharedChatRoomID: sharedChatRoomID,
                delegatingSessionID: delegatingSessionID,
                inheritsFeatureExposures: inheritsFeatureExposures,
                isDelegatedCoordinator: isDelegatedCoordinator
            )
        }

        init(
            requestedName: String,
            profile: AgentProfile?,
            modelBinding: AgentModelBinding?,
            modelSelection: AgentModelSelection?,
            modelID: String?,
            swiftFeatureRuntime: SwiftFeatureRuntime? = nil,
            sharedChat: AgentSharedChat? = nil,
            sharedChatSenderID: String? = nil,
            sharedChatRoomID: String? = nil,
            delegatingSessionID: String? = nil,
            inheritsFeatureExposures: Bool = false,
            isDelegatedCoordinator: Bool = false
        ) {
            self.requestedName = requestedName
            self.profile = profile
            self.requestedModelID = modelID?.nilIfBlank
            self.modelBinding = modelBinding
            self.modelSelection = modelSelection
            self.swiftFeatureRuntime = swiftFeatureRuntime
            self.sharedChat = sharedChat
            self.sharedChatSenderID = sharedChatSenderID?.nilIfBlank
            self.sharedChatRoomID = sharedChatRoomID?.nilIfBlank
            self.delegatingSessionID = delegatingSessionID?.nilIfBlank
            self.inheritsFeatureExposures = inheritsFeatureExposures
            self.isDelegatedCoordinator = isDelegatedCoordinator
        }

        /// Returns a copy of this context with the given SwiftFeatureRuntime,
        /// used by DirectToolExecutor to inject its own runtime for subagents.
        public func injecting(
            swiftFeatureRuntime: SwiftFeatureRuntime? = nil,
            sharedChat: AgentSharedChat? = nil,
            sharedChatSenderID: String? = nil,
            sharedChatRoomID: String? = nil,
            delegatingSessionID: String? = nil,
            inheritsFeatureExposures: Bool? = nil,
            isDelegatedCoordinator: Bool? = nil
        ) -> BackendContext {
            BackendContext(
                requestedName: requestedName,
                profile: profile,
                modelBinding: modelBinding,
                modelSelection: modelSelection,
                modelID: requestedModelID,
                swiftFeatureRuntime: swiftFeatureRuntime ?? self.swiftFeatureRuntime,
                sharedChat: sharedChat ?? self.sharedChat,
                sharedChatSenderID: sharedChatSenderID ?? self.sharedChatSenderID,
                sharedChatRoomID: sharedChatRoomID ?? self.sharedChatRoomID,
                delegatingSessionID: delegatingSessionID ?? self.delegatingSessionID,
                inheritsFeatureExposures: inheritsFeatureExposures ?? self.inheritsFeatureExposures,
                isDelegatedCoordinator: isDelegatedCoordinator ?? self.isDelegatedCoordinator
            )
        }

        public var modelID: String? {
            modelBinding?.modelID.nilIfBlank
        }

        public var thinkingSelection: AgentThinkingSelection? {
            modelBinding?.thinkingSelection
        }
    }
}
