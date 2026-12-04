//
//  TerminalToolLogResults.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 04/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Finds the result of the tool calls of the `/tools logs` records in the
/// transcripts the process holds in memory.
///
/// The system log records a call, never what it returned, and its format is
/// not extended for it. The result of a call of the current session is still
/// in the session's transcript, and the result of a call of a delegated agent
/// still in memory is in the agent's own transcript, so the panel looks the
/// result up there by ``TerminalToolLogRecord/toolCallID``. Nothing is read
/// from disk, and a call of an earlier run, of another session, or of an agent
/// that ended has no result to show: its record says why.
///
/// A search is made on demand, for one record at a time, when the panel opens
/// its detail: the record list never searches anything, and the panel holds the
/// output of the open detail alone
/// (``TerminalToolLogPanelController/shownResult``). The call itself is read
/// from the history the session already holds
/// (`ChatSessionController.toolCallDetail`), which no surface copies for
/// presentation.
///
/// A call id alone is not an identity: ids such as `call_1` repeat across
/// sessions and processes. A record is matched only when its session is the one
/// the runtime logs for the calls of this session:
///
/// - The coordinator's calls: the id of the chat session
///   (`ChatSessionController.sessionID`). The chat session composes the
///   session configuration with it (`AgentCoreSessionConfigurationBuilder`),
///   the runner creates the backend session under it
///   (`AgentCoreSessionRunner.createBackendSession`), and the generation
///   client hands that session's id to `DirectToolExecutor.execute(sessionID:)`
///   (`RemoteToolBatchDispatcher`), which logs it
///   (`ToolExecutionLog.record(sessionID:)`).
/// - A delegated agent's calls: the agent's own session, never the chat
///   session's, which `DirectSubAgentRuntime` names after the agent
///   (``subAgentSessionID(forAgentID:)``). The agent id is unique
///   (`agent_<uuid>`), and the runtime reads a transcript only for an agent of
///   the current chat session
///   (`ChatSessionController.subAgentTranscript(agentID:)`).
///
/// The coordinator's agent id is no help: the writer logs the selected
/// profile's id for it, or `coordinator`.
enum TerminalToolLogResults {
    /// The most scalars of a result the panel keeps: a result is bounded like
    /// every other text of a record, and a long one is cut with an ellipsis.
    /// The bound is the one `SharedChatMentionParser.terminalSafeText` applies
    /// to any text it makes inert (`AgentSharedChat.maximumMessageLength`): a
    /// larger one would be cut there, and marked a second time.
    static let maximumResultScalars = 12_000
    /// The largest result decoded to indent it as JSON; a larger one is shown
    /// as it is.
    static let maximumJSONBytes = 262_144

    // MARK: - Reasons

    /// The call is not in the transcript of the session.
    static let notInTranscriptReason = "not in the transcript of this session"
    /// The call is not in the transcript of the delegated agent, which may have
    /// ended.
    static let notInAgentTranscriptReason = "not in the transcript of the delegated agent, which may have ended"
    /// The call ran in a session this process does not hold.
    static let anotherSessionReason = "the call ran in another session"
    /// The record has no id to look the call up with.
    static let noToolCallIDReason = "the record has no tool call id (the system log may have cut it short)"
    /// The record names no session.
    static let noSessionReason = "the record names no session"
    /// The panel closed before the read of a result answered; the panel never
    /// draws it, since a closed panel draws nothing.
    static let panelClosedReason = "the panel closed before the result was read"
    static let noAgentReason = "the record names no agent"

    // MARK: - Matching

    /// The id of the session `DirectSubAgentRuntime` creates for the delegated
    /// agent `agentID` and logs for its calls (`"\(id)_session"`, in
    /// `DirectSubAgentRuntime+Commands.swift`).
    static func subAgentSessionID(forAgentID agentID: String) -> String {
        "\(agentID)_session"
    }

    /// The one transcript the result of `record`'s call can be in, decided from
    /// the record alone: the keys it carries, the session it ran in, and
    /// whether a delegated agent made the call.
    enum Source: Sendable, Equatable {
        /// The transcript of the current chat session.
        case coordinator(toolCallID: String)
        /// The transcript of the delegated agent `agentID`.
        case subAgent(agentID: String, toolCallID: String)
        /// Nothing to read: the record cannot be matched, and `reason` says why.
        case unavailable(String)
    }

    /// The source of `record`'s call, without reading anything.
    ///
    /// - Parameter sessionID: The id of the current chat session.
    static func source(for record: TerminalToolLogRecord, sessionID: String) -> Source {
        guard let toolCallID = record.toolCallID else { return .unavailable(noToolCallIDReason) }
        guard let recordSessionID = record.sessionID else { return .unavailable(noSessionReason) }
        if record.isSubAgent == true {
            guard let agentID = record.agentID else { return .unavailable(noAgentReason) }
            guard recordSessionID == subAgentSessionID(forAgentID: agentID) else {
                return .unavailable(anotherSessionReason)
            }
            return .subAgent(agentID: agentID, toolCallID: toolCallID)
        }
        guard recordSessionID == sessionID else { return .unavailable(anotherSessionReason) }
        return .coordinator(toolCallID: toolCallID)
    }

    /// The result of `record`'s call, read on demand when the panel opens its
    /// detail: the source is decided from the record alone
    /// (``source(for:sessionID:)``), and only then is that one call read.
    ///
    /// - Parameters:
    ///   - sessionID: The id of the current chat session.
    ///   - toolCallDetail: Reads the result of one call from the history the
    ///     session already holds (`ChatSessionController.toolCallDetail`), with
    ///     the agent that made it; called only for a record that can match, and
    ///     `nil` when no call of that history carries its id.
    @ChatSessionActor
    static func result(
        for record: TerminalToolLogRecord,
        sessionID: String,
        toolCallDetail: @ChatSessionActor (_ callID: String, _ agentID: String?) async -> DirectAgentToolResult?
    ) async -> TerminalToolLogRecord.Result {
        switch source(for: record, sessionID: sessionID) {
        case let .unavailable(reason):
            return .unavailable(reason)
        case let .coordinator(toolCallID):
            guard let result = await toolCallDetail(toolCallID, nil) else {
                return .unavailable(notInTranscriptReason)
            }
            return .found(resultText(for: result.output))
        case let .subAgent(agentID, toolCallID):
            guard let result = await toolCallDetail(toolCallID, agentID) else {
                return .unavailable(notInAgentTranscriptReason)
            }
            return .found(resultText(for: result.output))
        }
    }

    // MARK: - Text

    /// The text of a tool's `output` for the panel: a JSON object or array,
    /// complete, indented as the record's own JSON is (sorted keys); anything
    /// else as it is. Then redacted, bounded to ``maximumResultScalars``, and
    /// made inert like every text of a record
    /// (``TerminalToolLogReader/sanitized(_:limit:redacting:)``), since a
    /// tool's output is arbitrary text.
    static func resultText(for output: String) -> String {
        TerminalToolLogReader.sanitized(indentedJSON(output) ?? output, limit: maximumResultScalars, redacting: true)
    }

    /// `output` indented when it is a complete JSON object or array of a
    /// size worth decoding; `nil` otherwise.
    private static func indentedJSON(_ output: String) -> String? {
        guard output.utf8.count <= maximumJSONBytes else { return nil }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "{" || text.first == "[",
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
            return nil
        }
        switch value {
        case .object, .array:
            return TerminalToolLogReader.prettyJSON(value)
        default:
            return nil
        }
    }
}
