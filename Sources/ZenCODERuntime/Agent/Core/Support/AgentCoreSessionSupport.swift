//
//  AgentCoreSessionSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

struct AgentCoreSessionSnapshotRecovery {
    let snapshot: AgentRuntimeSessionSnapshot
    let shouldRestoreBackend: Bool
}

/// Records a turn from its events, for the session snapshot of a turn the
/// backend cannot report itself (`recoveredSessionSnapshot`).
///
/// A round is recorded the way a backend stores it: one assistant message
/// with its text and every tool call, followed by one message per result. A
/// history with one assistant message per call would be longer than the
/// backend's, so a turn the backend holds in full would look missing from it
/// (`includesLikelyTurn(from:)`) and the backend session would be rebuilt
/// from this copy, without what only the backend keeps of a message (the DS4
/// `ds4_` keys its KV prefix depends on). A live backend records its written
/// turns in this same shape (`RealtimeGenerationClient.TextTurn`) and is
/// never rebuilt from this copy while it holds the session.
///
/// The events carry no round boundary: calls with no text between them are
/// one round here, also when the model issued them in successive rounds
/// without writing anything. The recorded history is then shorter than the
/// backend's, never longer.
actor AgentCorePromptTurnRecorder {
    private let initialSnapshot: AgentRuntimeSessionSnapshot
    private var history: [AgentRuntimeMessage]
    private var assistantContent = ""
    private var assistantReasoning = ""
    private var assistantToolCalls: [AgentRuntimeToolCall] = []
    /// Index in `history` of the assistant message of the round whose tool
    /// calls are completing: the other calls of the round join that message.
    /// `nil` before the first completion and once the model writes again.
    private var openRoundIndex: Int?

    init(
        initialSnapshot: AgentRuntimeSessionSnapshot,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        turnAddition: String? = nil
    ) {
        self.initialSnapshot = initialSnapshot
        self.history = initialSnapshot.history

        let normalizedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedPrompt.isEmpty || !attachments.isEmpty {
            history.append(
                AgentRuntimeMessage(
                    role: .user,
                    content: normalizedPrompt,
                    attachments: attachments,
                    // What the backend records on the same prompt, so the
                    // recorded turn matches the backend's own snapshot.
                    turnAddition: turnAddition
                )
            )
        }
    }

    func record(_ event: DirectAgentEvent) {
        switch event {
        case let .thought(delta):
            openRoundIndex = nil
            assistantReasoning.append(delta)
        case let .content(delta):
            openRoundIndex = nil
            assistantContent.append(delta)
        case let .toolCallStarted(toolCall):
            recordToolCall(toolCall)
        case let .toolCallCompleted(toolCall, result):
            recordToolCall(toolCall)
            flushAssistantIfNeeded()
            history.append(AgentRuntimeMessage(result: result, of: toolCall))
        case .status,
             .engineStarting,
             .diagnostic,
             .modelLoaded,
             .metrics,
             .contextWindow,
             .contextCompacted,
             .subscriptionUsage,
             .sessionSnapshot,
             .toolCallPreview,
             .turnEnded:
            break
        }
    }

    func snapshot() -> AgentRuntimeSessionSnapshot {
        var snapshotHistory = history
        if let assistantMessage = pendingAssistantMessage() {
            snapshotHistory.append(assistantMessage)
        }
        return initialSnapshot.replacingHistory(snapshotHistory)
    }

    private func recordToolCall(_ toolCall: DirectAgentToolCall) {
        let runtimeToolCall = AgentRuntimeToolCall(toolCall)
        if let openRoundIndex {
            // A further call of the round already in `history`: no text came
            // between its results and this call.
            let round = history[openRoundIndex]
            if !round.toolCalls.contains(runtimeToolCall) {
                history[openRoundIndex] = round.replacing(
                    toolCalls: round.toolCalls + [runtimeToolCall]
                )
            }
            return
        }
        guard !assistantToolCalls.contains(runtimeToolCall) else {
            return
        }
        assistantToolCalls.append(runtimeToolCall)
    }

    private func flushAssistantIfNeeded() {
        guard let assistantMessage = pendingAssistantMessage() else {
            return
        }
        history.append(assistantMessage)
        openRoundIndex = history.count - 1
        assistantContent = ""
        assistantReasoning = ""
        assistantToolCalls = []
    }

    private func pendingAssistantMessage() -> AgentRuntimeMessage? {
        let hasContent = !assistantContent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        let hasReasoning = !assistantReasoning
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        guard hasContent || hasReasoning || !assistantToolCalls.isEmpty else {
            return nil
        }
        return AgentRuntimeMessage(
            role: .assistant,
            content: assistantContent,
            reasoningContent: assistantReasoning,
            toolCalls: assistantToolCalls
        )
    }
}

extension AgentRuntimeToolCall {
    /// The call as an assistant message of the history records it.
    init(_ toolCall: DirectAgentToolCall) {
        self.init(id: toolCall.id, name: toolCall.name, argumentsJSON: toolCall.argumentsJSON)
    }
}

extension AgentRuntimeMessage {
    /// The message that records in the history the result of `toolCall`.
    init(result: DirectAgentToolResult, of toolCall: DirectAgentToolCall) {
        self.init(
            role: .tool,
            content: result.modelOutput,
            attachments: result.attachments,
            toolCallID: toolCall.id,
            toolName: toolCall.name,
            turnAddition: result.liveChatPrompt
        )
    }
}

extension AgentRuntimeSessionSnapshot {
    package init(configuration: AgentCoreSessionConfiguration) {
        self.init(
            sessionID: configuration.sessionID,
            modelID: configuration.modelID,
            workingDirectoryPath: configuration.workingDirectoryPath,
            systemPrompt: configuration.systemPrompt,
            dynamicContext: configuration.dynamicContext,
            cacheKey: configuration.cacheKey,
            history: configuration.history,
            allowedToolNames: configuration.allowedToolNames,
            thinkingSelection: configuration.thinkingSelection,
            preserveThinking: configuration.preserveThinking
        )
    }

    func isLikelyNewerThan(_ other: AgentRuntimeSessionSnapshot) -> Bool {
        sessionID == other.sessionID && history.count > other.history.count
    }

    func includesLikelyTurn(from recordedSnapshot: AgentRuntimeSessionSnapshot) -> Bool {
        guard sessionID == recordedSnapshot.sessionID else {
            return false
        }
        if history.count >= recordedSnapshot.history.count {
            return true
        }

        let tail = recordedSnapshot.history.suffix(
            min(3, recordedSnapshot.history.count)
        )
        return !tail.isEmpty && tail.allSatisfy { history.contains($0) }
    }
}

extension AgentCoreSessionConfiguration {
    /// The configuration with the session state of `snapshot` (history,
    /// prompts, tools, thinking, working directory). The model, like the
    /// profile and the model settings, stays the configuration's own: a
    /// backend reports the id it speaks on the wire (DS4 reports
    /// `deepseek-v4.1-flash` for the manifest model `ds4:ds41f-q2`), and
    /// adopting it would make the next turn's configuration fail
    /// `matchesRuntime`, so the session would be recreated every turn and
    /// lose its provider state (the DS4 KV prefix).
    func replacingRuntimeState(
        with snapshot: AgentRuntimeSessionSnapshot
    ) -> AgentCoreSessionConfiguration {
        AgentCoreSessionConfiguration(
            sessionID: snapshot.sessionID,
            modelID: modelID,
            agentID: agentID,
            agentName: agentName,
            agentRole: agentRole,
            workingDirectory: URL(fileURLWithPath: snapshot.workingDirectoryPath),
            systemPrompt: snapshot.systemPrompt,
            dynamicContext: snapshot.dynamicContext,
            cacheKey: snapshot.cacheKey,
            sessionRevision: sessionRevision,
            history: snapshot.history,
            allowedToolNames: snapshot.allowedToolNames,
            configuredContextWindowLimit: configuredContextWindowLimit,
            generationParameterOverrides: generationParameterOverrides,
            maxToolRounds: maxToolRounds,
            maxOutputTokens: maxOutputTokens,
            appMode: appMode,
            thinkingSelection: snapshot.thinkingSelection,
            preserveThinking: snapshot.preserveThinking,
            responseLanguageSection: responseLanguageSection
        )
    }
}
