//
//  DirectSubAgentRuntime+AgentRecord.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The status, activity, and per-agent record types of the sub-agent runtime,
//  including the bounded tool-call durations and the state that agent waits
//  observe.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    public enum Status: String, Sendable {
        case queued
        case running
        case idle
        case standby
        case failed
        case closed

        public var isPending: Bool {
            self == .queued || self == .running
        }
    }

    /// Which model phase produced `currentActivity`. Presentation selects the
    /// thinking affordance from this value instead of sniffing a marker prefix
    /// out of the activity text, so model-authored content that happens to
    /// start with "🤔 " is never mistaken for reasoning.
    public enum ActivityKind: String, Sendable, Equatable {
        /// Streamed reasoning. `currentActivity` holds the paragraph in
        /// progress, or nil while no non-blank paragraph exists yet; the
        /// reasoning of the whole phase is in `currentThought`.
        case thinking
        /// A completed assistant message projected into the overview.
        case content
    }

    /// What a wait for agents observes of one record; see
    /// ``AgentRecord/waitObservedState``.
    struct WaitObservedState: Equatable {
        let status: Status
        let hasWorkInFlight: Bool
        let pendingRelease: Bool
        let isSuperseded: Bool
        let isStandbyResident: Bool
    }

    /// The durations of an agent's completed tool calls, as the tool executor
    /// measured them, by tool call id, bounded to the `limit` most recent
    /// ones. A repeated id overwrites its duration and becomes the most
    /// recent; beyond the limit the oldest are evicted first. Kept in memory
    /// only, in the agent's record: never persisted, snapshotted, or
    /// checkpointed.
    struct ToolCallDurations {
        let limit: Int
        /// The durations, by tool call id.
        private(set) var byCallID: [String: Duration] = [:]
        /// The ids of ``byCallID``, oldest first.
        private var order: [String] = []

        init() {
            self.limit = max(0, DirectSubAgentRuntime.maximumRetainedToolCallDurationsPerAgent)
        }

        mutating func record(_ duration: Duration, forCallID callID: String) {
            if byCallID.updateValue(duration, forKey: callID) != nil {
                order.removeAll { $0 == callID }
            }
            order.append(callID)
            while order.count > limit {
                byCallID.removeValue(forKey: order.removeFirst())
            }
        }
    }

    /// A prompt waiting for its agent's work loop, with everything its turn
    /// needs to know about where it came from.
    struct PendingPrompt {
        let text: String
        let origin: PromptOrigin
        /// True when the turn was created by a direct human-operator message
        /// and therefore needs a runtime fallback reply if the model does not
        /// call `agent.message`.
        let repliesToOperator: Bool
    }

    struct AgentRecord {
        public let id: String
        public let sessionID: String
        public let rootSessionID: String
        public let taskID: String?
        public let taskAttemptID: String?
        public let taskAttemptOrdinal: Int?
        /// The task graph of ``taskID``, from the claim receipt; `nil` without
        /// a claimed task. Kept in memory only: it tells apart the same task
        /// ID in two graphs of one session (selective undo).
        let taskGraphID: String?
        var tasklessDelegationReservationID: UUID?
        public let name: String
        public let profileID: String?
        public let profileName: String?
        /// Role of the profile the agent was created from.
        public let profileRole: AgentProfileRole
        /// ID of the agent that created this one with `agent.create`; `nil`
        /// when the root session did. Kept in memory only.
        let parentAgentID: String?
        /// Whether this agent is the delegated coordinator of its root session
        /// (created with `coordinator: true`). It runs the root session's
        /// task graph while the root session only supervises. Never `true`
        /// for an ordinary sub-agent.
        let isDelegatedCoordinator: Bool
        /// Whether an exit took over the end of this delegated coordinator's
        /// role. Set in the synchronous write that stops it (closed, failed,
        /// cancelled, interrupted), so exactly one exit closes its sub-agents
        /// and unregisters its session; see
        /// ``DirectSubAgentRuntime/takeOverCoordinationEnd(of:)``. Never set
        /// for an ordinary sub-agent.
        var coordinationEnding = false
        /// The sub-agents that the end of this delegated coordinator's role
        /// closed, in creation order, once that end is complete; `nil` before.
        var coordinationEndClosedSubAgents: [AgentSnapshot]?
        /// The delegation identity the agent's executor was created with:
        /// the session that delegated it (``BackendContext/delegatingSessionID``)
        /// and whether it reads that session's feature exposures as its own
        /// (``BackendContext/inheritsFeatureExposures``). Kept in memory only.
        let delegatingSessionID: String?
        let inheritsFeatureExposures: Bool
        /// The directory the agent's session was created with: the item's
        /// resolved `workingDirectory`.
        let workingDirectory: URL
        /// The tool grant the agent's session was created with (the resolved
        /// ``SubAgentToolGrant``); `nil` is unrestricted.
        let allowedToolNames: Set<String>?
        /// Identity of the transient overview "wave" this agent belongs to.
        /// Mutable because an agent that receives new work through
        /// `agent.message` re-joins the wave that is currently on screen.
        var overviewBatchID: UUID
        public let backend: any AgentRuntimeBackend
        public let createdAt: Date
        public var updatedAt: Date
        public var status: Status
        var pendingPrompts: [PendingPrompt]
        var currentTurnRepliesToOperator = false
        var currentTurnSentOperatorMessage = false
        /// Whether the turn the work loop took from `pendingPrompts` has no
        /// outcome yet: from ``DirectSubAgentRuntime/nextWork(for:)`` to the
        /// write that records how it ended.
        var isTurnInFlight = false
        /// Set by ``DirectSubAgentRuntime/cancelAgentTurn(id:rootSessionID:)``:
        /// the turn in flight, or else the next one of the queue, ends as
        /// cancelled unless its response is already there.
        var turnCancellationRequested = false
        /// The execution whose start the stream event handler was told of and
        /// whose end it was not; see
        /// ``DirectSubAgentRuntime/presentTurnStarted(_:agentID:)``.
        var streamedExecutionRevision: UInt64?
        public var latestOutput: String?
        /// Monotonic identity of the latest completed response for transient
        /// presentation. Unlike `updatedAt`, this does not change when the agent
        /// is merely closed or otherwise receives a metadata-only update.
        /// Monotonic identity of the actual runtime turn, not the output history.
        public var executionRevision: UInt64 = 0
        public var completedExecutionRevision: UInt64 = 0
        public var latestOutputRevision: UInt64 = 0
        public var latestError: String?
        /// Stable configured model reference selected for this agent. Providers
        /// may later report a less-specific runtime model identifier, so the TUI
        /// uses this value to retain the binding's human-readable title.
        public let configuredModelID: String?
        /// Thinking level of the binding the agent's session was created with
        /// (``BackendContext/thinkingSelection``); `nil` when the binding sets
        /// none. Kept in memory only.
        public let thinkingSelection: AgentThinkingSelection?
        public var modelID: String? = nil
        public var currentActivity: String? = nil
        /// Typed provenance of `currentActivity`; nil when there is no activity.
        public var currentActivityKind: ActivityKind? = nil
        /// Monotonic identity of assistant content promoted into
        /// `currentActivity` at a tool boundary. It lets the presenters
        /// publish every visible 💬 block exactly once across overview refreshes.
        public var currentActivityRevision: UInt64 = 0
        /// The incomplete thinking paragraph currently being streamed, kept in
        /// its raw stream form (a trailing CR is preserved so a CRLF split
        /// across deltas is not mistaken for a paragraph break). Completed
        /// paragraphs are deliberately discarded: the overview owns one rewrite
        /// slot and presents only the latest paragraph.
        var pendingThoughtParagraph: String? = nil
        /// The reasoning of the thinking phase in progress, every paragraph
        /// included, for the live detail of the agent; see
        /// ``AgentSnapshot/currentThought``.
        public var currentThought: String? = nil
        /// The reasoning of the thinking phase in progress as
        /// ``DirectSubAgentRuntime/accumulatedThought(appending:to:)`` keeps
        /// it: line endings normalized, and a trailing CR kept verbatim while
        /// its LF may still arrive. `nil` once the phase ended (a message or a
        /// tool call started), so the next reasoning starts a new phase.
        var pendingThought: String? = nil
        /// The text of the message being written, as it arrived so far. Only
        /// the live detail of the agent shows it before the message is
        /// complete; see ``AgentSnapshot/currentMessage``.
        var pendingContentBuffer: String? = nil
        public var currentToolName: String? = nil
        public var currentToolTarget: String? = nil
        /// Whether the call `currentToolName` names is still running; see
        /// ``AgentSnapshot/currentToolIsRunning``.
        public var currentToolIsRunning = false
        /// Generation metrics accumulated for the turn in progress, folded with
        /// the same semantics the status bar uses for the root session.
        public var latestMetrics: DirectAgentGenerationMetrics? = nil
        /// Set when a new turn starts. The previous turn's counters stay
        /// visible until the first metrics event of the new turn arrives, which
        /// then replaces them instead of accumulating across turns. This
        /// mirrors `TerminalStatusBar.beginRequest()`.
        var shouldReplaceMetricsOnNextUpdate = false
        public var latestContentPreview: String? = nil
        public var latestEventAt: Date? = nil
        /// The durations of the agent's latest completed tool calls, as the
        /// tool executor measured them (``DirectAgentToolResult/elapsed``),
        /// for its transcript (``ChatSubAgentTranscript/toolDurations``),
        /// which is rebuilt from the history and so has no result's time.
        /// They survive the turns and ``prepareForTerminalRetention()``: a
        /// read after the agent ended may still return a transcript, and it
        /// must keep its times. The store is bounded
        /// (``DirectSubAgentRuntime/maximumRetainedToolCallDurationsPerAgent``)
        /// and in memory only.
        var toolCallDurations = ToolCallDurations()
        public var runTask: Task<Void, Never>?
        /// Single-flight guard for the shared-chat mailbox drain. Only one
        /// drain loop may be active per agent, so a burst of wake-up callbacks
        /// cannot start overlapping loops that double-queue the same batch.
        var isDrainingSharedChatMailbox = false

        /// The graph ID that authorizes this agent's standby. When nil the
        /// agent is not in standby.
        var standbyGraphID: String?
        /// Timestamp of the most recent standby activity (turn or entry).
        var standbySince: Date?
        /// Number of standby turns completed so far.
        var standbyTurns: Int = 0
        /// Set when a newer attempt claims the same task, signalling that
        /// this standby agent must be superseded.
        var supersededByAttemptID: String?
        /// Flagged by `releaseStandbyAgents` (and by the supersede path) while a
        /// standby turn is still running, so `recordStandbyTurnCompletion` and
        /// `concludeTaskBoundTurn` complete the release after the in-flight
        /// response finishes instead of returning the agent to `.standby`.
        var pendingRelease = false

        /// True while the agent still owes work: it is queued or running, or it
        /// has prompts waiting for its work loop. The transient overview keeps
        /// every such agent visible. Standby agents are intentionally NOT
        /// included: `agent.wait` must return when only standby agents remain.
        var hasWorkInFlight: Bool {
            status.isPending || !pendingPrompts.isEmpty
        }

        /// Whether there is a turn to cancel: one that has no outcome yet, or
        /// that a queued prompt is about to start.
        var hasTurnToCancel: Bool {
            status.isPending && (isTurnInFlight || !pendingPrompts.isEmpty)
        }

        /// The part of the record that `agent.wait` and an `awaitReply` wait
        /// decide on. A write that changes it wakes those waits at once
        /// instead of at their next polling interval; see
        /// ``DirectSubAgentRuntime/signalWakeWaiters()``.
        var waitObservedState: WaitObservedState {
            WaitObservedState(
                status: status,
                hasWorkInFlight: hasWorkInFlight,
                pendingRelease: pendingRelease,
                isSuperseded: supersededByAttemptID != nil,
                isStandbyResident: standbyGraphID != nil
            )
        }

        /// The session whose feature exposures the agent's executor reads, as
        /// ``DirectToolExecutor/featureExposureSessionID(for:)`` resolves it
        /// for a call in ``sessionID``: ``delegatingSessionID`` when the agent
        /// inherits the exposures, its own session otherwise.
        var featureExposureSessionID: String {
            guard inheritsFeatureExposures, let delegatingSessionID = delegatingSessionID?.nilIfBlank else {
                return sessionID
            }
            return delegatingSessionID
        }

        /// Clears every in-flight model-phase projection: the visible activity
        /// and its kind plus the thinking/content buffers and the tool row.
        /// Lifecycle transitions call this so no partial paragraph, buffered
        /// message, or open tool call can survive into the next turn or into a
        /// closed agent. The measured durations of completed calls are kept.
        mutating func resetActivityState() {
            currentActivity = nil
            currentActivityKind = nil
            pendingThoughtParagraph = nil
            currentThought = nil
            pendingThought = nil
            pendingContentBuffer = nil
            currentToolName = nil
            currentToolTarget = nil
            currentToolIsRunning = false
        }

        /// Records that the turn in flight has its outcome: a cancellation
        /// that comes later finds nothing left to cancel. Every write that
        /// records an outcome calls it, except a close: nothing of a closed
        /// agent can be cancelled.
        mutating func endTurn() {
            isTurnInFlight = false
            turnCancellationRequested = false
        }

        /// Hands the work-loop ownership token back from inside the loop; see
        /// ``DirectSubAgentRuntime/releaseWorkLoopOwnership(agentID:heldBy:)``.
        mutating func releaseWorkLoop() {
            runTask = nil
        }

        /// Takes the work-loop ownership token from a loop that is cancelled
        /// with the agent, and returns that loop so the caller can cancel it
        /// once the record is written.
        mutating func revokeWorkLoop() -> Task<Void, Never>? {
            defer { runTask = nil }
            return runTask
        }

        /// Drops heavyweight report prefixes before this inactive record enters
        /// the bounded terminal-history cache. The latest tail is retained because
        /// it contains the final answer and validation summary callers need most.
        /// The tool-call durations are deliberately kept: they are bounded,
        /// and a transcript read after the agent ended must not lose them.
        mutating func prepareForTerminalRetention() {
            latestOutput = DirectSubAgentRuntime.boundedTerminalOutput(latestOutput)
            latestContentPreview = DirectSubAgentRuntime.boundedTerminalOutput(latestContentPreview)
            resetActivityState()
        }
    }
}
