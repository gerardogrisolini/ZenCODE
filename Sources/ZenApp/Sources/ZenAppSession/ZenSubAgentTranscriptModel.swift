//
//  ZenSubAgentTranscriptModel.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The model of a sub-agent tab: the agent's latest snapshot and the last
//  transcript it read, as rows, followed live from the session the tab was
//  opened in and kept for as long as the tab stays open.
//

import Foundation
import Observation
import Synchronization
import ToolCore
import ZenCODECore

/// The state of one sub-agent tab of a window: the agent's latest snapshot
/// (``snapshot``), the last transcript read, as rows (``items``), and the
/// durations the Core measured of its tool calls (``toolDurations``), from
/// the session the tab was opened in.
///
/// The page keeps the history, not the Core. The Core only reads the live
/// history of the agent's backend
/// (`ChatSessionController.subAgentTranscript(agentID:)`) and answers `nil`
/// once the agent ended and its backend was shut down. The model keeps the
/// last transcript it read for as long as the tab stays open: a read that
/// answers `nil` (an agent that ended, a backend shut down, a pruned record)
/// never clears the rows, so after the agent ends the tab shows its last
/// read. Nothing is saved.
///
/// While it runs (from ``start()`` to ``stop()``) the model follows the
/// snapshots of the session's sub-agents
/// (`AgentCoreSessionRunner.subAgentSnapshotEvents(rootSessionID:)`), keeps
/// the one of its agent, and reads the transcript:
///
/// - When it starts. The reload key starts from the snapshot the tab opened
///   with, so the first value of the stream, which repeats that snapshot,
///   reads nothing more.
/// - At once on a change of the agent's lifecycle (its status, whether it is
///   pending, its execution revision) from the last snapshot applied: the
///   snapshot is applied and the transcript read without waiting for the
///   throttle, in the selected tab and in a hidden one alike.
/// - In the selected tab (``isSelected``), whenever an applied snapshot
///   changes the reload key (the lifecycle, the tool, the latest event, the
///   latest update).
/// - In a hidden tab, only on the lifecycle changes: any other change of the
///   reload key marks a read as due, done as soon as the tab is selected.
///
/// The lifecycle reads of a hidden tab save the end of the conversation: the
/// turn of an agent ends with a lifecycle change, and the read made then
/// keeps the conversation before the coordinator closes the agent and its
/// backend, shut down, takes the history away.
///
/// The updates other than the lifecycle changes are applied at most once per
/// ``updateInterval``: the stream is iterated by a child task that keeps only
/// the newest value while the model waits (``TerminalSubAgentSnapshotMailbox``),
/// so the latest value is never lost, and that wakes the model during the
/// wait for a lifecycle change. A stream that finishes (the runtime had no
/// backend yet) is subscribed again after ``resubscribeInterval``, for as
/// long as the model runs.
///
/// Every observed property is assigned only when it changes. When the agent
/// leaves the snapshots, the model keeps the snapshot it showed last.
///
/// The same reads give the answers `/voice on` reads aloud on a model that is
/// not live (``readAloud``): a ``ChatSubAgentReadAloudCursor`` follows every
/// transcript applied, and the assistant blocks the agent completed since the
/// previous one are handed on only by a read started while the tab is
/// selected, and applied while it still is. The first read, the reads of a
/// hidden tab, and the read that a selection starts or finds running read
/// nothing aloud: selecting the tab never repeats what came before. That
/// includes what the agent wrote while the tab was hidden but its snapshot did
/// not reach the model yet (``select(_:isTextToSpeech:)``).
@MainActor
@Observable
public final class ZenSubAgentTranscriptModel: Identifiable {
    /// Whether the model has a transcript of the agent to show.
    public enum Availability: Equatable, Sendable {
        /// The first read has not answered yet.
        case loading
        /// ``ZenSubAgentTranscriptModel/items`` holds the transcript of the
        /// latest read that returned one.
        case available
        /// No read returned a transcript yet: the agent ended before the tab
        /// read its history, the session has no such agent, or no backend.
        case unavailable
    }

    /// The shortest time between two applied updates: twice a second.
    public nonisolated static let defaultUpdateInterval: Duration = .milliseconds(500)
    /// The wait before the model subscribes again to a snapshot stream that
    /// finished.
    public nonisolated static let defaultResubscribeInterval: Duration = .seconds(1)

    /// The sub-agent of the tab.
    public nonisolated let agentID: String

    public nonisolated var id: String {
        agentID
    }

    // MARK: Observable state

    /// The latest snapshot of the agent; `nil` before the first one. It stays
    /// when the agent leaves the snapshots.
    public private(set) var snapshot: DirectSubAgentRuntime.AgentSnapshot?
    /// The last transcript read, as rows
    /// (``ZenSubAgentTranscriptProjection/items(for:agentID:)``). A read
    /// without a transcript keeps them.
    public private(set) var items: [ZenTranscriptItem] = []
    /// The durations the Core measured of the completed tool calls of
    /// ``items``, by row id
    /// (``ZenSubAgentTranscriptProjection/toolDurations(for:callDurations:)``
    /// of `ChatSubAgentTranscript.toolDurations`), so a call that ran before
    /// the tab opened has its time too. Recomputed when the transcript's kinds
    /// or its durations change: the backend records a tool result before the
    /// Core records the call's duration, so a later read can add only a
    /// duration. A read without a transcript keeps them.
    public private(set) var toolDurations: [String: Duration] = [:]
    /// Whether ``items`` holds a transcript.
    public private(set) var availability: Availability = .loading

    // MARK: Selection

    /// Whether the tab of the model is the selected tab of its window. The
    /// window sets it with ``select(_:isTextToSpeech:)`` whenever its
    /// selection changes, the opening of the tab included.
    @ObservationIgnored private(set) var isSelected = false

    /// Sets ``isSelected``; a call that does not change it does nothing.
    /// Selecting a tab with a read due reads the transcript at once. So does
    /// selecting a tab that already started while `/voice on` reads aloud
    /// (`isTextToSpeech`), due or not: the agent may have answered while the
    /// tab was hidden before the update interval let its snapshot through, and
    /// that read makes what it wrote the silent base, so the answer is not
    /// read at the next update. The opening of the tab selects it before
    /// ``start()``, which reads anyway. A read started before a change of
    /// selection reads nothing aloud.
    func select(_ isSelected: Bool, isTextToSpeech: Bool) {
        guard isSelected != self.isSelected else { return }
        self.isSelected = isSelected
        readAloudStart = startedReadCount + 1
        guard isSelected, !isStopped, isReloadDue || (isTextToSpeech && task != nil) else { return }
        // What the agent completed while the tab was hidden is not read
        // aloud: the cursor starts again from the first read applied from
        // now on.
        readAloudCursor = ChatSubAgentReadAloudCursor()
        readAloudCursorStart = readAloudStart
        selectionReloadTask?.cancel()
        selectionReloadTask = Task { [weak self] in
            await self?.reloadTranscript()
        }
    }

    // MARK: Composition

    @ObservationIgnored private let source: ZenSubAgentTranscriptSource
    /// Takes each answer to read aloud (see the type's documentation).
    @ObservationIgnored private let readAloud: (String) -> Void
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let updateInterval: Duration
    @ObservationIgnored private let resubscribeInterval: Duration

    // MARK: Private state

    @ObservationIgnored private var task: Task<Void, Never>?
    /// The read started by a selection (see ``isSelected``).
    @ObservationIgnored private var selectionReloadTask: Task<Void, Never>?
    /// ``stop()`` ran: the model writes nothing from now on.
    @ObservationIgnored private(set) var isStopped = false
    /// The kinds of the latest transcript applied, reduced to what a row
    /// keeps of a tool call (``ZenToolCallPayload``).
    @ObservationIgnored private var kinds: [ChatTurnEntry.Kind]?
    /// The tool durations of the latest transcript applied, by call id.
    @ObservationIgnored private var callDurations: [String: Duration] = [:]
    /// The latest applied snapshot of the agent, as the reads decide on it;
    /// it starts from the snapshot the tab opened with.
    @ObservationIgnored private var reloadKey: TerminalSubAgentReloadKey?
    /// A hidden tab put a read off: it reads when it is selected.
    @ObservationIgnored private(set) var isReloadDue = false
    /// The reads started, and the one whose transcript is applied: a read
    /// that answers after a later one was applied is stale.
    @ObservationIgnored private var startedReadCount: UInt64 = 0
    @ObservationIgnored private var appliedRead: UInt64 = 0
    /// The assistant blocks of the transcripts applied, already seen.
    @ObservationIgnored private var readAloudCursor = ChatSubAgentReadAloudCursor()
    /// The first read whose transcript ``readAloudCursor`` follows.
    @ObservationIgnored private var readAloudCursorStart: UInt64 = 0
    /// The first read that may read aloud: the first one started after the
    /// latest change of selection.
    @ObservationIgnored private var readAloudStart: UInt64 = 0
    /// The updates applied (a batch of snapshots each), for tests.
    @ObservationIgnored private(set) var updateCount = 0
    /// The transcript reads, for tests.
    @ObservationIgnored private(set) var transcriptReadCount = 0

    /// - Parameters:
    ///   - agentID: The sub-agent of the tab.
    ///   - snapshot: The agent's snapshot as the window knows it, shown until
    ///     the first update, and the reload key the reads start from.
    ///   - source: Where the snapshots and the transcript are read.
    ///   - readAloud: Takes each new answer of the agent to read aloud.
    ///   - updateInterval: The shortest time between two applied updates
    ///     that do not change the agent's lifecycle.
    ///   - resubscribeInterval: The wait before a finished stream is
    ///     subscribed again.
    ///   - sleep: Waits for a duration; throws when the task is cancelled.
    init(
        agentID: String,
        snapshot: DirectSubAgentRuntime.AgentSnapshot?,
        source: ZenSubAgentTranscriptSource,
        readAloud: @escaping (String) -> Void = { _ in },
        updateInterval: Duration = ZenSubAgentTranscriptModel.defaultUpdateInterval,
        resubscribeInterval: Duration = ZenSubAgentTranscriptModel.defaultResubscribeInterval,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.agentID = agentID
        self.snapshot = snapshot
        // The read at the start covers the snapshot the tab opened with: the
        // stream's first value, which repeats it, reads nothing more.
        reloadKey = snapshot.map(TerminalSubAgentReloadKey.init)
        self.source = source
        self.readAloud = readAloud
        self.updateInterval = updateInterval
        self.resubscribeInterval = resubscribeInterval
        self.sleep = sleep
    }

    // MARK: - Running

    /// Starts following the agent: reads its transcript, then its snapshots.
    /// A second call, or a call after ``stop()``, does nothing.
    func start() {
        guard task == nil, !isStopped else { return }
        let agentID = agentID
        let source = source
        let sleep = sleep
        let updateInterval = updateInterval
        let resubscribeInterval = resubscribeInterval
        task = Task { [weak self] in
            await self?.reloadTranscript()
            while !Task.isCancelled {
                // `nil`: the session the tab belongs to is gone.
                guard let stream = await source.snapshotEvents() else { return }
                // `self` stays weak while the model follows the stream: only
                // an update being applied holds it.
                guard self != nil else { return }
                let mailbox = TerminalSubAgentSnapshotMailbox(agentID: agentID, lifecycle: self?.reloadKey?.lifecycle)
                let sleepFailed = await mailbox.follow(
                    stream,
                    updateInterval: updateInterval,
                    sleep: sleep
                ) { delivery in
                    guard let self, !Task.isCancelled else { return false }
                    await self.apply(delivery)
                    return true
                }
                guard !sleepFailed, !Task.isCancelled else { return }
                // The stream finished (no backend yet, or a cancellation).
                do {
                    try await sleep(resubscribeInterval)
                } catch {
                    return
                }
                guard self != nil else { return }
            }
        }
    }

    /// Stops following the agent and cancels the model's tasks; the model
    /// keeps what it shows and writes nothing from now on.
    func stop() {
        isStopped = true
        task?.cancel()
        task = nil
        selectionReloadTask?.cancel()
        selectionReloadTask = nil
    }

    // MARK: - Updates

    /// Applies the snapshots of one update: the agent's snapshot when it
    /// shows something new, then a read of the transcript when it is due (see
    /// the type's documentation). An update without the agent changes
    /// nothing.
    private func apply(_ delivery: TerminalSubAgentSnapshotMailbox.Delivery) async {
        guard !isStopped else { return }
        updateCount += 1
        guard let agent = delivery.snapshots.first(where: { $0.id == agentID }) else { return }
        if snapshot.map(DisplayKey.init) != DisplayKey(agent) {
            snapshot = agent
        }
        let key = TerminalSubAgentReloadKey(agent)
        let changesLifecycle = delivery.changesLifecycle || key.lifecycle != reloadKey?.lifecycle
        guard changesLifecycle || key != reloadKey else { return }
        reloadKey = key
        if changesLifecycle || isSelected {
            await reloadTranscript()
        } else {
            isReloadDue = true
        }
    }

    /// Reads the agent's transcript and applies it. A read without a
    /// transcript keeps the rows the model has, and so does a read that
    /// answers after a later one was applied.
    private func reloadTranscript() async {
        guard !isStopped else { return }
        isReloadDue = false
        startedReadCount += 1
        let read = startedReadCount
        transcriptReadCount += 1
        let transcript = await source.transcript()
        guard !isStopped, !Task.isCancelled else { return }
        guard let transcript else {
            if availability == .loading {
                availability = .unavailable
            }
            return
        }
        guard read > appliedRead else { return }
        appliedRead = read
        readAnswersAloud(of: transcript, read: read)
        // The rows keep the metadata of a call, and its output only when the
        // call failed (``ZenToolCallPayload``). The kinds the model keeps are
        // the reduced ones, so those are what the next read is compared with.
        let reducedKinds = transcript.kinds.map(ZenToolCallPayload.metadataOnly)
        let kindsChanged = kinds != reducedKinds
        if kindsChanged {
            kinds = reducedKinds
            let rows = ZenSubAgentTranscriptProjection.items(for: reducedKinds, agentID: agentID)
            if items != rows {
                items = rows
            }
        }
        if kindsChanged || callDurations != transcript.toolDurations {
            callDurations = transcript.toolDurations
            let durations = ZenSubAgentTranscriptProjection.toolDurations(
                for: items,
                callDurations: transcript.toolDurations
            )
            if toolDurations != durations {
                toolDurations = durations
            }
        }
        if availability != .available {
            availability = .available
        }
    }

    /// Moves the read-aloud cursor to the transcript of the read `read`, and
    /// hands on the answers it finds new when the read may read aloud (see
    /// the type's documentation).
    private func readAnswersAloud(of transcript: ChatSubAgentTranscript, read: UInt64) {
        guard read >= readAloudCursorStart else { return }
        let answers = readAloudCursor.newAssistantTexts(in: transcript)
        guard isSelected, read >= readAloudStart else { return }
        for answer in answers {
            readAloud(answer)
        }
    }

    // MARK: - Keys

    /// What a sub-agent tab shows of a snapshot: two snapshots with the same
    /// key look alike, so the newer one is not published.
    private struct DisplayKey: Equatable {
        let name: String
        let profileName: String?
        let taskID: String?
        let taskAttemptOrdinal: Int?
        let status: DirectSubAgentRuntime.Status
        let pending: Bool
        let configuredModelID: String?
        let thinkingSelection: AgentThinkingSelection?
        let modelID: String?
        let activityKind: DirectSubAgentRuntime.ActivityKind?
        let activity: String?
        /// The reasoning of the thinking phase grows after the paragraph in
        /// progress ended too: the live activity shows it.
        let thought: String?
        let toolName: String?
        let toolTarget: String?
        /// The end of the call flips it while its name and target stay: the
        /// live activity shows the thinking block again.
        let toolIsRunning: Bool
        let cachedPromptTokens: Int?
        let promptTokens: Int?
        let completionTokens: Int?
        let latestOutput: String?
        let latestError: String?
        let createdAt: Date
        /// The duration of an agent that is not pending ends at its latest
        /// update; a pending one shows a live timer instead.
        let finishedAt: Date?

        init(_ snapshot: DirectSubAgentRuntime.AgentSnapshot) {
            name = snapshot.name
            profileName = snapshot.profileName
            taskID = snapshot.taskID
            taskAttemptOrdinal = snapshot.taskAttemptOrdinal
            status = snapshot.status
            pending = snapshot.pending
            configuredModelID = snapshot.configuredModelID
            thinkingSelection = snapshot.thinkingSelection
            modelID = snapshot.modelID
            activityKind = snapshot.currentActivityKind
            activity = snapshot.currentActivity
            thought = snapshot.currentThought
            toolName = snapshot.currentToolName
            toolTarget = snapshot.currentToolTarget
            toolIsRunning = snapshot.currentToolIsRunning
            cachedPromptTokens = snapshot.latestMetrics?.cachedPromptTokenCount
            promptTokens = snapshot.latestMetrics?.promptTokenCount
            completionTokens = snapshot.latestMetrics?.completionTokenCount
            latestOutput = snapshot.latestOutput
            latestError = snapshot.latestError
            createdAt = snapshot.createdAt
            finishedAt = snapshot.pending ? nil : snapshot.updatedAt
        }
    }
}
