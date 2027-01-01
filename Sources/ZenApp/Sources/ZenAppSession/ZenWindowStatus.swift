//
//  ZenWindowStatus.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The status bar of a window, and a line waiting in its queue.
//

import Foundation
import ZenCODECore

/// What the status bar of a window shows, as the terminal's status bar.
public struct ZenWindowStatus: Equatable, Sendable {
    /// A turn is generating (`ChatTurnState.isGenerating`).
    public var isGenerating: Bool = false
    /// When the turn that generates, or generated last, started.
    public var turnStartedAt: Date?
    /// The model of the next turn, named as the terminal names it: the
    /// provider's model id, or the launch model.
    public var modelID: String?
    /// The thinking level of the next turn.
    public var thinking: AgentThinkingSelection?
    /// The selected agent's name.
    public var agentName: String?
    /// The running metrics of the turn.
    public var metrics: DirectAgentGenerationMetrics?
    /// The context window of the session: the one the runtime reports once a
    /// turn has run, until then the one the settings configure for the model
    /// (no tokens used), so the status bar shows `0.0k / <max>` from the start.
    public var contextWindow: DirectAgentContextWindowStatus?
    /// The subscription usage of the account.
    public var subscriptionUsage: DirectAgentSubscriptionUsageStatus?
    /// The working-tree summary; `nil` outside a git repository.
    public var gitStatus: TerminalGitStatusSummary?
    /// The window's workspace.
    public var workspace: URL
    /// The app's access mode, the same on every window's runner and in every
    /// window (``ZenAppRuntime/localExecAccessMode``).
    public var localExecAccessMode: AgentLocalExecAccessMode

    public init(workspace: URL, localExecAccessMode: AgentLocalExecAccessMode = .standard) {
        self.workspace = workspace
        self.localExecAccessMode = localExecAccessMode
    }
}

/// What the welcome view of an empty session shows about the next turn, as
/// the terminal's startup summary: the selected agent, the active tools, and
/// the active skills. Read with the status bar.
public struct ZenStartupSummary: Equatable, Sendable {
    /// The selected agent's display name; `nil` without an agent.
    public var agentName: String?
    /// The tool groups the session exposes.
    public var activeTools: ChatActiveToolsSummary
    /// The skills the session selected.
    public var activeSkills: [PromptSkill]

    public init(
        agentName: String? = nil,
        activeTools: ChatActiveToolsSummary = ChatActiveToolsSummary(groups: []),
        activeSkills: [PromptSkill] = []
    ) {
        self.agentName = agentName
        self.activeTools = activeTools
        self.activeSkills = activeSkills
    }
}

/// A prompt waiting in a window's queue until the running line ends.
public struct ZenQueuedLine: Identifiable, Equatable, Sendable {
    public let id: UUID = UUID()
    public let text: String
    /// Who sent it: it runs as theirs.
    var origin: ZenLineOrigin

    init(text: String, origin: ZenLineOrigin) {
        self.text = text
        self.origin = origin
    }
}

/// Why a window or the app could not launch.
public enum ZenAppLaunchFailure: Error, Sendable, Equatable {
    /// The settings could not be read: setup has not run.
    case notConfigured(String)
    /// ZenCODE is configured, but the keychain does not give it the API keys and
    /// sign-ins: the description of the error, which says what to do.
    case secretsUnavailable(String)
    /// An argument of the launch is wrong (an unknown agent, a missing or
    /// invalid value): the description of the error, shown without the setup
    /// hint of ``notConfigured(_:)``.
    case invalidArguments(String)
    /// The configuration was read, but the app could not start.
    case startFailed(String)

    /// The text the app shows.
    public var message: String {
        switch self {
        case let .notConfigured(message), let .startFailed(message):
            message
        case let .invalidArguments(description), let .secretsUnavailable(description):
            "ZenCODE: \(description)"
        }
    }

    /// The text of ``notConfigured(_:)``, before the error description.
    public static let notConfiguredMessage =
        "ZenCODE is not configured. Run `zen --setup` in a terminal to complete the setup, then start the app again."
}
