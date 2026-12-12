//
//  AgentCoreSessionRunner+ToolCallHistory.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The reader of the tool-call history a runner may own.
//

extension AgentCoreSessionRunner {
    /// The tool calls of `sessionID` this runner's executors recorded in this
    /// process, the oldest first, at most
    /// ``ToolCallHistory/maximumEntriesPerSession``: the session's own and
    /// those of its delegated agents, nested or closed alike, never another
    /// session's. Always empty for a runner that does not record
    /// (``toolCallHistoryStore`` is `nil`): only the terminal's runner does.
    /// Read from memory at once, without a backend: it starts no backend and no
    /// discovery, and it is available while a turn runs.
    package nonisolated func toolCallHistory(sessionID: String) -> [ToolCallHistoryEntry] {
        toolCallHistoryStore?.entries(sessionID: sessionID) ?? []
    }
}
