//
//  AgentRunMode.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

public enum AgentRunMode: String, Sendable {
    case acp
    case tui
    case telegram
    case headless
}

public enum AgentResolvedRunMode: Sendable {
    case acp
    case tui
    case telegram
    case headless
}

/// The Git worktree requested with `--worktree NAME`.
///
/// The configuration only records the request: the worktree is created (or
/// reused) by `AgentWorktreeManager` before the arguments are parsed, and its
/// directory reaches the parser as the last `--working-directory`.
public struct AgentWorktree: Sendable, Equatable {
    /// The worktree name, which is also the name of its branch.
    public let name: String
    /// The working directory of the worktree.
    public let directory: URL

    public init(name: String, directory: URL) {
        self.name = name
        self.directory = directory
    }
}
