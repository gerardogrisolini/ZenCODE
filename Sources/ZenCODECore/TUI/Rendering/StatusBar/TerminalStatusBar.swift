//
//  TerminalStatusBar.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ZenCODERuntime

public struct TerminalGitStatusSummary: Equatable, Sendable {
    public let changedFileCount: Int
    public let additions: Int
    public let deletions: Int

    public init(changedFileCount: Int, additions: Int, deletions: Int) {
        self.changedFileCount = changedFileCount
        self.additions = additions
        self.deletions = deletions
    }
}

/// Owns the terminal overlay state and serializes every redraw through actor isolation.
public actor TerminalStatusBar {
    struct InputPanelState: Equatable, Sendable {
        let text: String
        let cursorIndex: Int
        let modeText: String
        let helpText: String
        let compactHelpText: String?
        /// Picker selection must survive clipping even when the chat dock has
        /// degraded to a badge in this same row.
        var prioritizesModeText = false
        let suggestionLines: [String]
        /// Relative to `suggestionLines`; nil preserves legacy prefix clipping.
        let suggestionSelectedIndex: Int?
    }

    /// The process-wide resize broker owns SIGWINCH. Keeping only its
    /// subscription here lets the status bar share the signal with blocking
    /// menus and prompts without installing a competing signal source.
    struct ResizeSignalSourceBox: @unchecked Sendable {
        let subscription: TerminalResizeCoordinator.Subscription
    }

    struct State: Sendable {
        var isStarted = false
        var row = 0
        var columns = 0
        var isProcessing = false
        /// Instant when the current request started; drives the live elapsed-time
        /// fragment while processing. Updated display piggybacks on the spinner
        /// tick, so it adds no extra render traffic.
        var processingStartInstant: ContinuousClock.Instant?
        var spinnerIndex = 0
        var spinnerTask: Task<Void, Never>?
        var spinnerGeneration = 0
        var resizeSignalSource: ResizeSignalSourceBox?
        var resizeTask: Task<Void, Never>?
        var resizeGeneration = 0
        var isResizePending = false
        var needsViewportRebuild = false
        var inputPanelRevision: UInt64 = 0
        var inputPanelState: InputPanelState?
        var sharedChatReaderDock: TerminalSharedChatReaderDock?
        /// Identity of the observation that installed the dock. A completion
        /// from a retired stream may clear only its own overlay.
        var sharedChatReaderObservationID: UUID?
        var localExecAccessMode: AgentLocalExecAccessMode = .standard
        /// What voice mode of this terminal session is doing; drives the
        /// status bar's indicator. It survives agent and session switches, so
        /// ``reset`` keeps it.
        var voiceModeState = VoiceModeSessionState.off
        var latestAgentName: String?
        var latestModelID: String?
        var latestThinkingSelection: AgentThinkingSelection?
        var latestMetrics: DirectAgentGenerationMetrics?
        var shouldReplaceMetricsOnNextUpdate = false
        var latestContextWindow: DirectAgentContextWindowStatus?
        var latestSubscriptionUsage: DirectAgentSubscriptionUsageStatus?
        var latestGitStatusSummary: TerminalGitStatusSummary?
        var gitStatusRefreshGeneration: UInt64 = 0
        /// Cache of the last status-only render sequence written to the terminal.
        /// When the next `renderStatusLocked` produces an identical sequence, the
        /// write is skipped to avoid redundant redraw traffic (spinner ticks, which
        /// always change the frame, are unaffected; this catches identical metric /
        /// git / context-window updates).
        var lastStatusRender: String?
        /// While `true` the whole bottom layout (the shared-chat dock, the
        /// input panel and the status) reserves no row and draws nothing,
        /// while every update still lands in this state; see
        /// ``TerminalStatusBar/setFooterHidden(_:)``.
        var isFooterHidden = false
        /// The screen holds the empty footer of the hidden layout for the
        /// geometry committed last. Only a new geometry, or a new session of
        /// the screen, commits it again.
        var isHiddenFooterCommitted = false
        /// A resize was handled while the footer was hidden: showing it again
        /// checks the expanded reader against the new geometry, as the resize
        /// itself would have.
        var resizedWhileFooterHidden = false
    }

    nonisolated let isEnabled: Bool
    let output: FileHandle?
    let primaryScreen: TerminalPrimaryScreen
    /// Injectable write sink used in place of `output?.writeString` when set.
    /// Production code leaves this nil; tests supply a closure to observe output.
    var outputSink: (@Sendable (String) -> Void)?
    /// A one-way notification into the terminal runtime FIFO. It is deliberately
    /// not a callback into the input actor: resize commits the visual collapse
    /// first, then the FIFO serializes ownership of the reader/input states.
    var sharedChatReaderCollapseHandler: (@Sendable (UUID?) async -> Void)?
    var state = State()
    var outputBatchDepth = 0
    var batchedOutput = ""

    static let spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    static let inputPanelChromeRows = 3
    static let minimumScrollableRows = 2
    static let standaloneStatusRows = 3
    static let attachedStatusRows = 2

    public init(isEnabled: Bool) {
        self.isEnabled = isEnabled
        let output = Self.openControllingTerminal()
        self.output = output
        self.primaryScreen = TerminalPrimaryScreen { text in
            // Production sink only: one atomic DECSET 2026 frame per physical
            // write. The injected-sink init below stays marker-free.
            TerminalSynchronizedOutput.write(text, output: output, sink: nil)
        }
    }

    /// Internal initializer for tests: accepts a write sink closure instead of
    /// opening the controlling terminal. When `outputSink` is set, all writes go
    /// through the closure, allowing tests to assert on emitted sequences.
    init(isEnabled: Bool, cursorReports: TerminalCursorReport = TerminalCursorReport(),
         resizeGeneration: @escaping @Sendable () -> UInt64 = { 0 },
         outputSink: @escaping @Sendable (String) -> Void) {
        self.isEnabled = isEnabled
        self.output = nil
        self.outputSink = outputSink
        self.primaryScreen = TerminalPrimaryScreen(reports: cursorReports,
            resizeGeneration: resizeGeneration, output: outputSink)
    }

    @discardableResult
    public func start() -> Bool {
        withOutputBatch {
            guard isEnabled, !state.isStarted, (output != nil || outputSink != nil) else {
                return state.isStarted
            }
            guard configureTerminalLocked(state: &state) else {
                return false
            }
            state.isStarted = true
            primaryScreen.prepareSession()
            if let output { primaryScreen.activate(fileDescriptor: output.fileDescriptor) }
            writeLocked("\u{1B}[?25l")
            startResizeSignalSourceLocked(state: &state)
            TerminalResizeCoordinator.shared.publishLayout()
            if state.isProcessing {
                startSpinnerTaskLocked(state: &state)
            }
            renderLocked(state: &state)
            return true
        }
    }

    public func stop() {
        withOutputBatch {
            guard state.isStarted else {
                return
            }
            stopSpinnerTaskLocked(state: &state)
            stopResizeSignalSourceLocked(state: &state)
            primaryScreen.stop()
            TerminalResizeCoordinator.shared.publishLayout()
            state.lastStatusRender = nil
            state.isHiddenFooterCommitted = false
            state.isStarted = false
        }
    }

    /// Hides, or shows again, the whole bottom layout: the shared-chat dock
    /// (compact or expanded), the input panel (draft, suggestions and mode
    /// row) and the status. A `/subagent` or `/artifacts` panel hides it from
    /// its opening to its teardown, so that the panel takes every row of the
    /// screen.
    ///
    /// While it is hidden the layout reserves no row
    /// (``reservedRowsForOverlay()`` answers `0`) and draws nothing: the
    /// screen commits an empty footer once, and again only for a new
    /// geometry, so that the panel's frame follows a resize. Every update (the
    /// draft, the dock, the metrics, the spinner, git, a resize) still lands
    /// in the state, and showing the layout again draws it whole from that
    /// state, for the geometry of the moment. The status-only cache is
    /// dropped at both transitions: it describes rows that are not, or no
    /// longer, on screen.
    ///
    /// An expanded reader is never committed while the layout is hidden
    /// (``expandSharedChatReader(entries:unreadCount:selection:observationID:availableTranscriptGapRows:)``
    /// answers `false`). When a resize was handled meanwhile, showing the
    /// layout again collapses an expanded reader that the new geometry leaves
    /// without a payload row and notifies the collapse handler
    /// (``setSharedChatReaderCollapseHandler(_:)``), as the resize would have
    /// done with the layout visible.
    func setFooterHidden(_ isHidden: Bool) async {
        var collapsedObservationID: UUID?
        var collapseHandler: (@Sendable (UUID?) async -> Void)?
        withOutputBatch {
            guard state.isFooterHidden != isHidden else { return }
            state.isFooterHidden = isHidden
            state.isHiddenFooterCommitted = false
            state.lastStatusRender = nil
            if !isHidden, state.resizedWhileFooterHidden {
                state.resizedWhileFooterHidden = false
                if let observationID = collapseUnpaintableSharedChatReaderLocked(state: &state) {
                    collapsedObservationID = observationID
                    collapseHandler = sharedChatReaderCollapseHandler
                }
            }
            guard state.isStarted else { return }
            renderLocked(state: &state)
        }
        if let collapsedObservationID {
            await collapseHandler?(collapsedObservationID)
        }
    }

    public func updateInputPanel(
        text: String,
        cursorIndex: Int,
        modeText: String,
        helpText: String,
        compactHelpText: String? = nil,
        prioritizesModeText: Bool = false,
        suggestionLines: [String] = [],
        suggestionSelectedIndex: Int? = nil,
        revision: UInt64? = nil
    ) {
        withOutputBatch {
            guard acceptInputPanelRevision(revision, state: &state) else {
                return
            }
            let boundedCursorIndex = min(max(0, cursorIndex), text.count)
            primaryScreen.rememberInput(text: text, cursorIndex: boundedCursorIndex)
            let suggestionWindow = Self.inputPanelSuggestionWindow(
                lines: suggestionLines,
                selectedIndex: suggestionSelectedIndex,
                maximumLineCount: 6
            )
            let nextInputPanelState = InputPanelState(
                text: text,
                cursorIndex: boundedCursorIndex,
                modeText: modeText,
                helpText: helpText,
                compactHelpText: compactHelpText,
                prioritizesModeText: prioritizesModeText,
                suggestionLines: suggestionWindow.lines,
                suggestionSelectedIndex: suggestionWindow.selectedIndex
            )
            guard state.inputPanelState != nextInputPanelState else {
                return
            }

            state.inputPanelState = nextInputPanelState
            guard state.isStarted else {
                return
            }
            renderLocked(state: &state)
        }
    }

    /// Shows or refreshes the shared-chat reader inside the existing bottom panel.
    /// No raw-input loop, terminal ownership, or alternate screen is involved.
    func setSharedChatReader(
        entries: [TerminalSharedChatReaderEntry],
        unreadCount: Int,
        isExpanded: Bool,
        selection: TerminalSharedChatReaderDock.Selection = .preserve,
        observationID: UUID? = nil,
        availableTranscriptGapRows: Int = 0
    ) {
        withOutputBatch {
            if entries.isEmpty, !isExpanded {
                // A closed reader with no history has no visible state. An open
                // empty reader is retained so Ctrl+Y can still paint its compact
                // "0 messages" header and toggle it closed again.
                state.sharedChatReaderDock = nil
            } else {
                var dock = state.sharedChatReaderDock ?? TerminalSharedChatReaderDock()
                dock.replace(entries: entries, unreadCount: unreadCount, selection: selection)
                dock.isExpanded = isExpanded
                state.sharedChatReaderDock = dock
            }
            if let observationID {
                state.sharedChatReaderObservationID = observationID
            }
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }

    /// Removes the overlay when its observation is no longer active.
    func removeSharedChatReader() {
        removeSharedChatReader(ownedBy: nil)
    }

    /// Removes a dock only when it still belongs to the terminating observer.
    /// This makes stream completion safe to handle directly from its producer,
    /// while a replacement attachment is concurrently installing its compact
    /// dock on this actor.
    func removeSharedChatReader(ownedBy observationID: UUID?) {
        withOutputBatch {
            if let observationID,
               state.sharedChatReaderObservationID != observationID {
                return
            }
            guard state.sharedChatReaderDock != nil || state.sharedChatReaderObservationID != nil else { return }
            state.sharedChatReaderDock = nil
            state.sharedChatReaderObservationID = nil
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }

    /// Authoritatively returns the active observation's reader to its compact
    /// dock. Unlike removal this retains the entries, unread count and compact
    /// header; unlike the resize producer it is safe to run after a suspended
    /// refresh has attempted a stale re-expansion.
    ///
    /// This intentionally does not call `sharedChatReaderCollapseHandler`.
    /// That handler is producer-to-FIFO delivery only, and notifying from the
    /// FIFO reconciliation would create a callback cycle.
    func collapseSharedChatReader(ownedBy observationID: UUID) {
        withOutputBatch {
            guard state.sharedChatReaderObservationID == observationID,
                  var dock = state.sharedChatReaderDock,
                  dock.isExpanded else {
                return
            }
            dock.isExpanded = false
            state.sharedChatReaderDock = dock
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }

    /// Installs the one-way delivery used when a productive resize makes the
    /// expanded reader impossible to display. The handler should enqueue work
    /// only; calling this actor back from it would create a resize callback loop.
    func setSharedChatReaderCollapseHandler(
        _ handler: (@Sendable (UUID?) async -> Void)?
    ) {
        sharedChatReaderCollapseHandler = handler
    }

    /// Expands the docked reader as one indivisible status-bar transaction.
    ///
    /// Viewport validation, state commit and repaint happen in a single actor
    /// operation with no suspension point between them, so a concurrent
    /// SIGWINCH resize is observed either entirely before or entirely after the
    /// commit and can no longer land between a separate "can expand" check and
    /// the write that depended on it.
    ///
    /// Returns `true` when opening committed a visible reader state. With
    /// messages, at least one payload row must be paintable before unread state
    /// may be consumed. With no messages, the compact `0 messages` header (or
    /// its minimum-height mode-row fallback) is itself the visible open state.
    @discardableResult
    func expandSharedChatReader(
        entries: [TerminalSharedChatReaderEntry],
        unreadCount: Int,
        selection: TerminalSharedChatReaderDock.Selection = .preserve,
        observationID: UUID? = nil,
        availableTranscriptGapRows: Int = 0
    ) -> Bool {
        withOutputBatch {
            let previousDock = state.sharedChatReaderDock
            let previousObservationID = state.sharedChatReaderObservationID
            var dock = previousDock ?? TerminalSharedChatReaderDock()
            dock.replace(entries: entries, unreadCount: unreadCount, selection: selection)
            dock.isExpanded = true
            state.sharedChatReaderDock = dock
            if let observationID {
                state.sharedChatReaderObservationID = observationID
            }
            // Measure the candidate layout rather than a previous one: this is
            // the geometry the commit below would paint. A pending resize is a
            // known-stale measurement whose render is suppressed. A populated
            // reader therefore needs payload space; an empty reader only needs
            // the input panel where its compact open state is rendered. A
            // hidden bottom layout shows neither.
            let payloadRows = min(
                sharedChatReaderViewportRowsLocked(state: &state),
                dock.rows(width: statusBoxContentWidthLocked(state: &state)).count
            )
            let hasVisibleOpenState = entries.isEmpty
                ? state.inputPanelState != nil
                : payloadRows >= 1
            guard state.isStarted, !state.isResizePending, !state.isFooterHidden, hasVisibleOpenState else {
                state.sharedChatReaderDock = previousDock
                state.sharedChatReaderObservationID = previousObservationID
                return false
            }
            repaintSharedChatLayoutLocked(state: &state)
            return true
        }
    }

    func navigateSharedChatReader(_ action: TerminalSharedChatReaderAction) {
        withOutputBatch {
            guard var dock = state.sharedChatReaderDock else { return }
            let width = statusBoxContentWidthLocked(state: &state)
            dock.navigate(action, viewportRows: sharedChatReaderViewportRowsLocked(state: &state), width: width)
            state.sharedChatReaderDock = dock
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }

    public func clearInputPanel(revision: UInt64? = nil) {
        withOutputBatch {
            guard acceptInputPanelRevision(revision, state: &state) else {
                return
            }
            guard state.inputPanelState != nil else {
                return
            }
            state.inputPanelState = nil
            guard state.isStarted else {
                return
            }
            renderLocked(state: &state)
        }
    }

    func acceptInputPanelRevision(
        _ revision: UInt64?,
        state: inout State
    ) -> Bool {
        guard let revision else {
            state.inputPanelRevision &+= 1
            return true
        }
        guard revision >= state.inputPanelRevision else {
            return false
        }
        state.inputPanelRevision = revision
        return true
    }

    func beginRequest() {
        state.shouldReplaceMetricsOnNextUpdate = true
    }

    public func reset() {
        state.latestMetrics = nil
        state.shouldReplaceMetricsOnNextUpdate = false
        state.latestContextWindow = nil
        state.latestAgentName = nil
        state.latestModelID = nil
        state.latestThinkingSelection = nil
        state.isProcessing = false
        state.processingStartInstant = nil
        state.spinnerIndex = 0
        stopSpinnerTaskLocked(state: &state)
        guard state.isStarted else {
            return
        }
        renderStatusLocked(state: &state)
    }

    public func setProcessing(_ isProcessing: Bool) {
        guard state.isProcessing != isProcessing else {
            return
        }
        state.isProcessing = isProcessing
        state.spinnerIndex = 0
        if isProcessing {
            state.processingStartInstant = ContinuousClock.now
            startSpinnerTaskLocked(state: &state)
        } else {
            state.processingStartInstant = nil
            stopSpinnerTaskLocked(state: &state)
        }
        guard state.isStarted else {
            return
        }
        renderStatusLocked(state: &state)
    }

    public func update(localExecAccessMode: AgentLocalExecAccessMode) {
        guard state.localExecAccessMode != localExecAccessMode else {
            return
        }
        state.localExecAccessMode = localExecAccessMode
        guard state.isStarted else {
            return
        }
        renderStatusLocked(state: &state)
    }

    /// Updates the voice-mode indicator, the first fragment after the
    /// full-access dot (see
    /// ``TerminalStatusBar/voiceStatusFragment(voiceMode:)``);
    /// ``VoiceModeSessionState/off`` hides it.
    public func update(voiceMode voiceModeState: VoiceModeSessionState) {
        guard state.voiceModeState != voiceModeState else {
            return
        }
        state.voiceModeState = voiceModeState
        guard state.isStarted else {
            return
        }
        renderStatusLocked(state: &state)
    }

    /// Turns the voice-mode indicator on as a listening session or off, for a
    /// caller that knows only whether voice mode is on.
    public func update(voiceModeOn isOn: Bool) {
        update(
            voiceMode: isOn
                ? VoiceModeSessionState(isOn: true, isPaused: false, isSpeaking: false)
                : .off
        )
    }

    /// Updates the selected agent's name shown right before the model.
    /// Blank names are treated as no agent.
    @discardableResult
    public func update(agentName: String?) -> Bool {
        let normalizedName = agentName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let agentName = normalizedName?.isEmpty == false ? normalizedName : nil
        guard state.latestAgentName != agentName else {
            return state.isStarted
        }
        state.latestAgentName = agentName
        guard state.isStarted else {
            return false
        }
        renderStatusLocked(state: &state)
        return true
    }

    @discardableResult
    public func update(modelID: String) -> Bool {
        guard state.latestModelID != modelID else {
            return state.isStarted
        }
        state.latestModelID = modelID
        guard state.isStarted else {
            return false
        }
        renderStatusLocked(state: &state)
        return true
    }

    @discardableResult
    public func update(thinkingSelection: AgentThinkingSelection?) -> Bool {
        guard state.latestThinkingSelection != thinkingSelection else {
            return state.isStarted
        }
        state.latestThinkingSelection = thinkingSelection
        guard state.isStarted else {
            return false
        }
        renderStatusLocked(state: &state)
        return true
    }

    @discardableResult
    public func update(metrics: DirectAgentGenerationMetrics) -> Bool {
        if metrics.isLiveProgress {
            // An in-flight throughput update is not the first metrics event of
            // the request: the previous counters stay visible until the
            // round's final snapshot, which still replaces them.
            state.latestMetrics = mergedMetrics(
                current: state.latestMetrics,
                update: metrics
            )
        } else {
            let currentMetrics = state.shouldReplaceMetricsOnNextUpdate ? nil : state.latestMetrics
            state.shouldReplaceMetricsOnNextUpdate = false
            state.latestMetrics = mergedMetrics(
                current: currentMetrics,
                update: metrics
            )
        }
        guard state.isStarted else {
            return false
        }
        renderStatusLocked(state: &state)
        return true
    }

    @discardableResult
    public func update(contextWindow: DirectAgentContextWindowStatus) -> Bool {
        state.latestContextWindow = contextWindow
        guard state.isStarted else {
            return false
        }
        renderStatusLocked(state: &state)
        return true
    }

    @discardableResult
    public func update(subscriptionUsage: DirectAgentSubscriptionUsageStatus) -> Bool {
        guard subscriptionUsage.hasValues else {
            return false
        }
        state.latestSubscriptionUsage = subscriptionUsage
        guard state.isStarted else {
            return false
        }
        renderStatusLocked(state: &state)
        return true
    }

    @discardableResult
    public func update(gitStatusSummary: TerminalGitStatusSummary?) -> Bool {
        guard state.latestGitStatusSummary != gitStatusSummary else {
            return state.isStarted
        }
        state.latestGitStatusSummary = gitStatusSummary
        guard state.isStarted else {
            return false
        }
        renderStatusLocked(state: &state)
        return true
    }

    func beginGitStatusRefresh() -> UInt64 {
        state.gitStatusRefreshGeneration &+= 1
        return state.gitStatusRefreshGeneration
    }

    @discardableResult
    func update(
        gitStatusSummary: TerminalGitStatusSummary?,
        refreshGeneration: UInt64
    ) -> Bool {
        guard refreshGeneration == state.gitStatusRefreshGeneration else {
            return false
        }
        return update(gitStatusSummary: gitStatusSummary)
    }

    public func currentContextWindowStatus() -> DirectAgentContextWindowStatus? {
        if let latestContextWindow = state.latestContextWindow {
            return latestContextWindow
        }
        guard let latestModelID = state.latestModelID else {
            return nil
        }
        return DirectAgentContextWindowStatus(
            usedTokens: state.latestMetrics?.totalTokenCount,
            maxTokens: nil,
            modelID: latestModelID,
            isApproximate: true
        )
    }

    /// Rows the bottom layout reserves now; `0` while it is hidden
    /// (``setFooterHidden(_:)``).
    public func reservedRowsForOverlay() -> Int {
        guard state.isStarted, state.row > 0, state.columns > 0 else {
            return 0
        }
        return reservedBottomRowsLocked(state: &state)
    }

    /// Returns the number of physical rows in the active scrolling region.
    ///
    /// A transcript block may be replaced in place only when it fits in this
    /// region. Once it has scrolled beyond the top margin, a cursor-up/erase
    /// rewrite cannot distinguish its remaining rows from the transcript and
    /// could continue into this overlay.
    ///
    /// The primary screen always keeps its last row out of the region, so a
    /// hidden bottom layout (``setFooterHidden(_:)``), which reserves no row,
    /// leaves one row fewer than the whole screen.
    func scrollableOutputRowCapacity() -> Int? {
        guard state.isStarted, state.row > 0, state.columns > 0 else {
            return nil
        }
        return max(0, state.row - max(1, reservedBottomRowsLocked(state: &state)))
    }

}
