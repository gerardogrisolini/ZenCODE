//
//  ChatSessionManagementRuntime.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// The runtime operations behind the session and selection commands.
///
/// ``ChatSessionRuntime`` is deliberately narrow, enough to run turns. A
/// controller that also creates, resets, compacts, and saves sessions, switches
/// the model, and rebuilds the tool and skill selection drives this extension
/// of it. `AgentCoreSessionRunner` implements it with the signatures it already
/// has, so the requirements spell out the parameters its defaults fill in.
public protocol ChatSessionManagementRuntime: ChatSessionRuntime {
    // MARK: Sessions

    func createSession(
        configuration: AgentCoreSessionConfiguration
    ) async throws

    /// Recreates a saved session's runtime state from its configuration.
    func restoreSession(
        configuration: AgentCoreSessionConfiguration
    ) async throws

    func updateSessionOptions(
        configuration: AgentCoreSessionConfiguration
    ) async throws

    /// Discards the session, its task graphs included. `nil` discards every
    /// session of the runtime.
    func resetSession(id sessionID: String?) async

    /// Rebuilds the session's transient state while keeping its task graphs.
    func rebuildSession(id sessionID: String) async

    /// Shuts down the model backend and every session, keeping the connected
    /// external MCP servers alive.
    func shutdownBackendKeepingExternalTools() async

    func compactSession(
        id sessionID: String,
        force: Bool,
        maxTokensOverride: Int?
    ) async throws -> AgentRuntimeSessionCompactionResult?

    // MARK: Model and skills

    /// Loads the configuration's model and returns its ID.
    func preloadModel(
        configuration: AgentCoreSessionConfiguration,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String

    func updatePromptSkillSelection(
        _ skills: [PromptSkill],
        sessionID: String
    ) async

    // MARK: Live voice

    /// Attaches a live voice link to the session of `configuration`, or returns
    /// `nil` when the runtime (or the session's model) has no live voice.
    ///
    /// The link outlives the call: it stays attached until it is closed or its
    /// session ends, and its tool calls are authorized through `authorizeTool`
    /// under the link's own turn identity. `onToolWillExecute` is awaited
    /// with each voice tool call before it runs, as the hook of the same name
    /// is for the tool calls of a typed turn's `sendPrompt`.
    func attachRealtimeVoice(
        configuration: AgentCoreSessionConfiguration,
        authorizeTool: AgentToolAuthorizationHandler?,
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)?
    ) async throws -> RealtimeVoiceLink?

    /// Whether the session of `configuration` runs on a live model. It creates
    /// no session and opens no connection.
    func supportsRealtimeVoice(
        configuration: AgentCoreSessionConfiguration
    ) async -> Bool

    /// The latest image of the screen the session shares now, or `nil` (the
    /// default) when it shares none. Only a share that its feature confirmed
    /// counts.
    func sharedScreen(sessionID: String) async -> LiveCallScreen?

    // MARK: Shared chat

    /// Publishes `text` as the operator's message to `destination`, in the room
    /// of `rootSessionID`.
    ///
    /// With an `instruction` the message is for the running turn of the
    /// coordinator alone. Its model reads it beside the result of the next tool
    /// that ends, with the instruction, which neither the room nor anybody else
    /// gets, and no turn ever starts for it: whoever sent it takes it back when
    /// the turn ends (``takeBackSharedChatMessage(id:rootSessionID:)``).
    ///
    /// The default delivers nothing and answers a failure.
    func deliverSharedChatMessage(
        _ text: String,
        instruction: String?,
        to destination: AgentSharedChat.Destination,
        rootSessionID: String,
        messageID: UUID
    ) async -> SharedChatOperatorDelivery

    /// Takes back a message that was delivered with an `instruction`, once its
    /// turn ended; `false` when the turn read it. In one step: a message that is
    /// taken back is never read. The default answers `true`, since it delivers
    /// nothing.
    func takeBackSharedChatMessage(id: UUID, rootSessionID: String) async -> Bool

    // MARK: Task graphs

    @discardableResult
    func restoreTaskGraph(
        _ snapshot: TaskGraphSnapshot,
        sessionID: String
    ) async throws -> TaskGraphSnapshot

    func clearTaskGraphs(sessionID: String) async throws

    /// The plans in the project's saved-plan library.
    func savedTaskPlans(
        workingDirectory: URL
    ) async -> [SavedTaskPlan]

    /// Removes the plans from the project's saved-plan library and returns the
    /// IDs that were found and removed.
    @discardableResult
    func deleteSavedTaskPlans(
        planIDs: [String],
        workingDirectory: URL
    ) async throws -> [String]

    /// The incomplete task graphs that earlier sessions of the project left in
    /// their checkpoints, most recently updated first.
    func resumableTaskGraphCheckpoints(
        workingDirectory: URL
    ) async -> [ResumableTaskGraph]

    /// Removes the graphs from the checkpoints of the sessions that left
    /// them, keeping every other graph there.
    func removeResumableTaskGraphs(
        _ graphs: [ResumableTaskGraph],
        workingDirectory: URL
    ) async throws

    /// Moves `graph` out of the checkpoint of the session that left it into
    /// the session `sessionID`, which keeps its id, and makes it current
    /// there (see ``SessionTaskOrchestrator/adoptResumableTaskGraph(_:intoSessionID:workingDirectory:)``).
    @discardableResult
    func adoptResumableTaskGraph(
        _ graph: ResumableTaskGraph,
        intoSessionID sessionID: String,
        workingDirectory: URL
    ) async throws -> TaskGraphSnapshot

    @discardableResult
    func activateTaskGraph(
        id graphID: String,
        sessionID: String
    ) async throws -> TaskGraphSnapshot

    @discardableResult
    func archiveTaskGraph(
        id graphID: String,
        sessionID: String
    ) async throws -> TaskGraphSnapshot

    @discardableResult
    func retryTask(
        id taskID: String,
        sessionID: String,
        expectedRevision: Int?
    ) async throws -> TaskRecordView

    /// Cancels the task and closes the sub-agent that was working on it.
    @discardableResult
    func cancelTask(
        id taskID: String,
        sessionID: String,
        reason: String?
    ) async throws -> TaskCancellation

    // MARK: Tools

    /// The descriptors of the `sessions.*` tools the runtime's sessions are
    /// hosted with, empty (the default) when nothing hosts them.
    nonisolated var sessionToolDescriptors: [DirectToolDescriptor] { get }

    /// What the host of those tools says of them in the system prompt of a
    /// session that may call one; `nil` (the default) says nothing.
    nonisolated var sessionToolInstructions: String? { get }

    func activeToolDescriptors(
        sessionID: String
    ) async -> [DirectToolDescriptor]

    /// The descriptors of the MCP tools known so far, discovered or not yet
    /// connected, optionally restricted to `allowedToolNames` and scoped to a
    /// workspace and a session.
    func knownMCPToolDescriptors(
        allowedToolNames: Set<String>?,
        preferredWorkspaceRootURL: URL?,
        sessionID: String?
    ) async -> [DirectToolDescriptor]
}

extension ChatSessionManagementRuntime {
    /// A runtime that hosts no session has no session tool.
    public nonisolated var sessionToolDescriptors: [DirectToolDescriptor] {
        []
    }

    public nonisolated var sessionToolInstructions: String? {
        nil
    }

    /// The runtime has no live voice unless it implements the attachment
    /// itself (``AgentCoreSessionRunner`` forwards it to its live backend).
    public func attachRealtimeVoice(
        configuration _: AgentCoreSessionConfiguration,
        authorizeTool _: AgentToolAuthorizationHandler?,
        onToolWillExecute _: (@Sendable (DirectAgentToolCall) async -> Void)?
    ) async throws -> RealtimeVoiceLink? {
        nil
    }

    /// A runtime without live sessions never runs on a live model.
    public func supportsRealtimeVoice(
        configuration _: AgentCoreSessionConfiguration
    ) async -> Bool {
        false
    }

    /// A runtime without a shared chat takes no message.
    public func deliverSharedChatMessage(
        _: String,
        instruction _: String?,
        to _: AgentSharedChat.Destination,
        rootSessionID _: String,
        messageID _: UUID
    ) async -> SharedChatOperatorDelivery {
        .failed(AgentSharedChat.Error.unavailable)
    }

    public func takeBackSharedChatMessage(id _: UUID, rootSessionID _: String) async -> Bool {
        true
    }

    /// A runtime without feature processes shares no screen.
    public func sharedScreen(sessionID _: String) async -> LiveCallScreen? {
        nil
    }
}

extension AgentCoreSessionRunner: ChatSessionManagementRuntime {}
