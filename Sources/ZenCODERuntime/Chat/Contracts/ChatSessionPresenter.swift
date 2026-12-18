//
//  ChatSessionPresenter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

/// Semantic output of a chat turn, rendered by each channel in its own format.
///
/// The controller calls these methods in event order and awaits each one, so a
/// presenter may rely on the order of the calls it receives. Every method has
/// a no-op default: a channel implements only what it renders.
public protocol ChatSessionPresenter: Sendable {
    func turnWillStart(_ request: ChatTurnRequest) async
    func presentStatus(_ status: String) async
    func presentDiagnostic(_ diagnostic: String) async
    func presentThought(_ thought: String) async
    func presentAssistantContent(_ content: String) async
    func presentModelLoaded(_ modelID: String) async
    func presentMetrics(_ metrics: DirectAgentGenerationMetrics) async
    func presentContextWindow(_ status: DirectAgentContextWindowStatus) async
    /// The runtime compacted the conversation by itself while the turn ran
    /// (before a request, or to retry after the provider refused one for the
    /// context limit): the older messages, with the attachments they carried,
    /// are now a memory summary. Only a channel that draws it implements it;
    /// it is not a ``ChatSessionNotice``, and a channel that ignores it keeps
    /// its behavior. The ``ChatSessionStateReducer`` logs it as a
    /// ``ChatTurnEntry/Kind/contextCompaction(_:)`` entry.
    func presentContextCompaction(_ compaction: DirectAgentContextCompaction) async
    func presentSubscriptionUsage(_ status: DirectAgentSubscriptionUsageStatus) async
    /// A fragment of a tool call the model is still writing, before its
    /// ``presentToolCallStarted(_:)``. Live presentation only: a channel that
    /// does not draw it ignores it.
    func presentToolCallPreview(_ preview: DirectAgentToolCallPreview) async
    func presentToolCallStarted(_ toolCall: DirectAgentToolCall) async
    func presentToolCallCompleted(_ toolCall: DirectAgentToolCall, result: DirectAgentToolResult) async
    /// The completed tool call has been fully processed: its live file
    /// artifacts were presented and the plan progress it carried was applied.
    func presentToolCallSettled(_ toolCall: DirectAgentToolCall, result: DirectAgentToolResult) async
    /// File artifacts recorded while the turn runs. `agentID` is non-nil when
    /// a delegated agent produced them.
    func presentLiveFileArtifacts(_ turns: [SessionFileArtifactHistory.Turn], agentID: String?) async
    /// A tool call of a delegated sub-agent of the session started or
    /// completed, as the channel renders it (a tool row of its own, a
    /// status refresh after a file mutation). The controller presents it on
    /// the presenter of the turn running now, and itself owns the rest: the
    /// baseline of the files a started call touches, the live artifacts of a
    /// completed one (``presentLiveFileArtifacts(_:agentID:)``), and the
    /// sub-agent overview that follows.
    func presentSubAgentToolEvent(_ event: DirectSubAgentToolEvent) async
    /// Artifacts of the sealed turn that were not presented live.
    func presentSealedFileArtifacts(_ turn: SessionFileArtifactHistory.Turn) async
    /// The reconciled file changes of the whole turn, sent once before the
    /// controller returns or throws.
    func presentFileChangeSummary(_ summary: TurnFileChangeSummary) async
    /// The reconciled file changes of a live voice turn, sent once right after
    /// ``presentFileChangeSummary(_:)`` with the same summary.
    ///
    /// The summary of a typed turn reaches a channel that writes it when the
    /// turn ends through ``ChatTurnResult/fileChangeSummary``, so that channel
    /// does not render ``presentFileChangeSummary(_:)``: it would write the
    /// summary twice. A live voice turn has no result, and this call, made for
    /// a live voice turn only (``ChatTurnRequest/isLiveVoice``), is where such
    /// a channel writes its summary, in the format of a typed turn.
    func presentLiveVoiceFileChangeSummary(_ summary: TurnFileChangeSummary) async
    /// The approved plan a live voice turn completed: the last point of the
    /// active plan was completed by a tool call of the turn.
    ///
    /// A typed turn reports it in ``ChatTurnResult/automaticallyCompletedPlan``,
    /// which the channel writes when the turn ends; a live voice turn has no
    /// result, so the controller presents the plan here, once, after the last
    /// ``modelTurnDidReturn()`` and before the final response
    /// (``presentFinalResponse(_:)``), where a typed turn writes it. Called for
    /// a live voice turn only (``ChatTurnRequest/isLiveVoice``).
    func presentLiveVoiceCompletedPlan(_ plan: TerminalSessionPlan) async
    /// One model request of the turn returned successfully.
    func modelTurnDidReturn() async
    /// The turn's final response, after the purpose-specific finalization:
    /// for a `/plan` turn, the Planner response that replaced the coordinator
    /// output, which the transcript records as the turn's last assistant
    /// content. Called once, only when the turn succeeds, after the last
    /// ``modelTurnDidReturn()`` and before ``turnWillFinish()``; the
    /// transcript closes its last block with `response.text` (a block of
    /// reasoning alone takes the text as its content).
    func presentFinalResponse(_ response: DirectAgentResponse) async
    /// A `/goal` workflow is about to continue with an automatic turn.
    func turnWillContinueAutomatically() async
    /// The turn's model work and file-change seal are done; workflow notices
    /// and the file-change summary follow before the controller returns.
    func turnWillFinish() async
    /// A `/goal` workflow changed state at the end of a turn.
    func presentWorkflowNotice(_ notice: ChatWorkflowNotice) async
    func presentTurnEnded(_ outcome: DirectAgentTurnOutcome) async
    /// The outcome of a session operation, selection command, or shared slash
    /// command (`/sessions`, `/models`, `/think`, `/agents`, `/tools`,
    /// `/skills`, `/help`, `/plan`, `/goal`, `/review`, `/tasks`, `/changes`,
    /// `/undo`, `/artifacts`, `/open`, `/attach`). A text channel writes
    /// ``ChatSessionNoticeText/text(for:)`` on the channel named by
    /// ``ChatSessionNotice/channel``.
    func presentSessionNotice(_ notice: ChatSessionNotice) async
    /// The selection or the saved-session link of the active session changed;
    /// `state` is the complete new state, for channels that mirror it.
    func presentSessionStateChanged(_ state: ChatSessionState) async
    /// The controller switched to the session `sessionID`
    /// (``ChatSessionController/startNewSession(newSessionID:)``, a saved
    /// session being loaded or restored from a checkpoint), once the previous
    /// conversation is discarded: everything presented before belongs to the
    /// previous session.
    func sessionDidChange(sessionID: String) async
    /// The session moved to another subscription account
    /// (``ChatSessionController/applySubscriptionAccountChange()``): the
    /// subscription usage presented before belongs to the previous account.
    func subscriptionAccountDidChange() async
    /// A saved session was restored: `entries` is its transcript rebuilt as
    /// log entries, oldest first, the one rebuild the controller makes. A
    /// turn starts at each ``ChatTurnEntry/Kind/userPrompt(text:attachments:origin:)``.
    /// Called after ``sessionDidChange(sessionID:)``, right before the
    /// controller hands the transcript to the channel hooks
    /// (``ChatIncarnationChange/savedSessionDidRestore(transcript:contextWindow:)``).
    func presentRestoredLog(_ entries: [ChatTurnEntry.Kind]) async
    /// The operator submitted a slash command line that the shared commands
    /// run (`/plan`, `/goal`, `/review`, `/tasks`, and the other commands that
    /// echo their line); a channel that echoes submitted lines writes it now,
    /// before the command's output.
    func presentSubmittedCommand(_ line: String) async
    /// Reserves the next publication of the task-graph overview. The
    /// controller calls it where a publication starts, before it reads the
    /// graph: for the observer as soon as the graph changes (before the
    /// debounce), for `/tasks` and every other publication when its read
    /// begins. It passes the reservation back to
    /// ``presentTaskGraphOverview(_:origin:publication:)``, so a channel can
    /// drop a publication that a later one overtook and can drop at once a
    /// section it was holding back (see ``ChatOverviewPublication``). A channel
    /// that does not order its publications returns `nil` (the default).
    func reserveTaskGraphOverviewPublication() async -> ChatOverviewPublication?
    /// The session's task graph changed, or the operator asked for it with
    /// `/tasks`. `nil` means the session has no task graph. An
    /// ``ChatOverviewOrigin/automatic`` overview may be below the threshold
    /// (``ChatTaskGraphOverview/isSignificant``), which a channel does not
    /// show; an ``ChatOverviewOrigin/explicit`` one is always shown.
    /// `publication` is the reservation this publication started with, `nil`
    /// when the channel reserved nothing: then the overview is presented as it
    /// comes, without ordering it against other publications.
    func presentTaskGraphOverview(
        _ overview: ChatTaskGraphOverview?,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async
    /// Reserves the next publication of the sub-agent overview. The
    /// controller calls it where a publication starts, before it reads the
    /// sub-agent snapshots, and passes the reservation back to
    /// ``presentSubAgentOverview(_:origin:publication:)``, so a channel can
    /// drop a publication that a later one overtook and can drop at once a
    /// section it was holding back (see ``ChatOverviewPublication``). A channel
    /// that does not order its publications returns `nil` (the default).
    func reserveSubAgentOverviewPublication() async -> ChatOverviewPublication?
    /// The session's sub-agents, read when the channel asked the controller
    /// to publish them (see
    /// ``ChatSessionController/publishSubAgentOverviewIfChanged(relatedToolName:presenter:)``
    /// and the refresh that runs while a blocking `agent.*` tool call
    /// executes). An overview without snapshots means there is no sub-agent
    /// to show. `publication` is the reservation this publication started
    /// with, `nil` when the channel reserved nothing: then the overview is
    /// presented as it comes, without ordering it against other publications.
    func presentSubAgentOverview(
        _ overview: ChatSubAgentOverview,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async
}

extension ChatSessionPresenter {
    public func turnWillStart(_ request: ChatTurnRequest) async {}
    public func presentStatus(_ status: String) async {}
    public func presentDiagnostic(_ diagnostic: String) async {}
    public func presentThought(_ thought: String) async {}
    public func presentAssistantContent(_ content: String) async {}
    public func presentModelLoaded(_ modelID: String) async {}
    public func presentMetrics(_ metrics: DirectAgentGenerationMetrics) async {}
    public func presentContextWindow(_ status: DirectAgentContextWindowStatus) async {}
    public func presentContextCompaction(_ compaction: DirectAgentContextCompaction) async {}
    public func presentSubscriptionUsage(_ status: DirectAgentSubscriptionUsageStatus) async {}
    public func subscriptionAccountDidChange() async {}
    public func presentToolCallPreview(_ preview: DirectAgentToolCallPreview) async {}
    public func presentToolCallStarted(_ toolCall: DirectAgentToolCall) async {}
    public func presentToolCallCompleted(_ toolCall: DirectAgentToolCall, result: DirectAgentToolResult) async {}
    public func presentToolCallSettled(_ toolCall: DirectAgentToolCall, result: DirectAgentToolResult) async {}
    public func presentLiveFileArtifacts(_ turns: [SessionFileArtifactHistory.Turn], agentID: String?) async {}
    public func presentSubAgentToolEvent(_ event: DirectSubAgentToolEvent) async {}
    public func presentSealedFileArtifacts(_ turn: SessionFileArtifactHistory.Turn) async {}
    public func presentFileChangeSummary(_ summary: TurnFileChangeSummary) async {}
    public func presentLiveVoiceFileChangeSummary(_ summary: TurnFileChangeSummary) async {}
    public func presentLiveVoiceCompletedPlan(_ plan: TerminalSessionPlan) async {}
    public func modelTurnDidReturn() async {}
    public func presentFinalResponse(_ response: DirectAgentResponse) async {}
    public func turnWillContinueAutomatically() async {}
    public func turnWillFinish() async {}
    public func presentWorkflowNotice(_ notice: ChatWorkflowNotice) async {}
    public func presentTurnEnded(_ outcome: DirectAgentTurnOutcome) async {}
    public func presentSessionNotice(_ notice: ChatSessionNotice) async {}
    public func presentSessionStateChanged(_ state: ChatSessionState) async {}
    public func sessionDidChange(sessionID: String) async {}
    public func presentRestoredLog(_ entries: [ChatTurnEntry.Kind]) async {}
    public func presentSubmittedCommand(_ line: String) async {}
    public func reserveTaskGraphOverviewPublication() async -> ChatOverviewPublication? {
        nil
    }
    public func presentTaskGraphOverview(
        _ overview: ChatTaskGraphOverview?,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async {}
    public func reserveSubAgentOverviewPublication() async -> ChatOverviewPublication? {
        nil
    }
    public func presentSubAgentOverview(
        _ overview: ChatSubAgentOverview,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async {}
}
