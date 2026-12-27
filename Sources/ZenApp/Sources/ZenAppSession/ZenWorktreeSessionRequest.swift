//
//  ZenWorktreeSessionRequest.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Validates and prepares a worktree before any new session is opened.
//

import Foundation
import Observation
import ZenCODECore

/// New Session with Worktree while the window asks the name of the worktree
/// (``ZenWorkspaceWindow/worktreeRequest``).
@MainActor
@Observable
public final class ZenWorktreeSessionRequest: Identifiable {
    /// The folder whose repository the worktree is made from.
    public nonisolated let repository: URL
    public var name = ""
    public private(set) var isPreparing = false
    public private(set) var errorMessage: String?

    @ObservationIgnored private let prepare: @Sendable (String, URL) async throws -> URL

    public init(
        repository: URL,
        prepare: @escaping @Sendable (String, URL) async throws -> URL = {
            try await AgentWorktreeManager.prepare(name: $0, launchDirectory: $1)
        }
    ) {
        self.repository = repository
        self.prepare = prepare
    }

    /// Prepares the worktree and returns its directory. Blank names do
    /// nothing. Invalid names and Git failures remain in the prompt; no
    /// session is opened unless this returns a directory.
    public func confirm() async -> URL? {
        guard !isPreparing, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let requestedName = name
        isPreparing = true
        errorMessage = nil
        defer { isPreparing = false }
        do {
            return try await prepare(requestedName, repository)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
