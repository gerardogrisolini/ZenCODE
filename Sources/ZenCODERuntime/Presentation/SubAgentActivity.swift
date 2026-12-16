//
//  SubAgentActivity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import ToolCore

/// What a sub-agent is doing right now, as the overviews decide it: the
/// reasoning or the message in progress, and the tool it runs. The texts are
/// the snapshot's, trimmed; each front end truncates and styles them.
public struct SubAgentActivity: Sendable, Equatable {
    /// The model phase `currentActivity` belongs to.
    public enum Phase: Sendable, Equatable {
        /// Reasoning, with the paragraph in progress when there is one.
        case thinking(paragraph: String?)
        /// Writing the given message.
        case message(String)
        /// No activity text.
        case none
    }

    public let phase: Phase
    /// The latest tool call of the turn, `nil` when there is none or the
    /// presentation hides it (`agent.message`). It is the call that runs now
    /// (``toolIsRunning``) or the last one completed.
    public let toolName: String?
    /// The target of the call ``toolName`` names.
    package let toolTarget: String?
    /// Whether the call ``toolName`` names is still running; `false` without
    /// a visible call.
    public let toolIsRunning: Bool
    /// Whether the agent is queued or running.
    public let isPending: Bool

    /// Whether the terminal's overview shows the thinking placeholder: the
    /// agent is pending with nothing else to show, no activity text and no
    /// tool.
    package var showsThinkingPlaceholder: Bool {
        isPending && phase == .none && toolName == nil
    }

    public init(_ snapshot: DirectSubAgentRuntime.AgentSnapshot) {
        let text = snapshot.currentActivity?.nilIfBlank
        switch snapshot.currentActivityKind {
        case .thinking:
            phase = .thinking(paragraph: text)
        case .content, nil:
            phase = text.map { .message($0) } ?? .none
        }
        let visibleToolName = snapshot.currentToolName?.nilIfBlank.flatMap {
            ToolRenderingPolicy.shouldSuppressToolRendering(for: $0) ? nil : $0
        }
        toolName = visibleToolName
        toolTarget = visibleToolName == nil ? nil : snapshot.currentToolTarget?.nilIfBlank
        toolIsRunning = visibleToolName != nil && snapshot.currentToolIsRunning
        isPending = snapshot.pending
    }
}
