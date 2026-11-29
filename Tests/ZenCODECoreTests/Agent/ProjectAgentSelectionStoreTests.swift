//
//  ProjectAgentSelectionStoreTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Runs `body` with a throwaway support directory and a throwaway workspace,
/// so a test never reads or writes the real `~/.zencode`.
enum ProjectAgentSelectionTestSupport {
    static func withTemporaryProject<T>(
        _ body: (_ supportDirectory: URL, _ workspace: URL) throws -> T
    ) throws -> T {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-project-agents-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try AppStorageDirectory.withSupportDirectoryURL(support) {
            try body(support, workspace)
        }
    }

    static func withTemporaryProjectAsync<T>(
        _ body: (_ supportDirectory: URL, _ workspace: URL) async throws -> T
    ) async throws -> T {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-project-agents-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try await AppStorageDirectory.withSupportDirectoryURL(support) {
            try await body(support, workspace)
        }
    }

    /// System profile: its ID is its role.
    static let developer = AgentProfile(id: "developer", name: "Developer", role: .developer)
    /// Custom profiles: any other ID.
    static let reviewer = AgentProfile(id: "AAAAAAAA-0000-0000-0000-000000000002", name: "Reviewer", role: .reviewer)
    static let reporter = AgentProfile(id: "AAAAAAAA-0000-0000-0000-000000000003", name: "Reporter", role: .reporter)
    static var profiles: [AgentProfile] { [developer, reviewer, reporter] }
    /// What a project without a saved selection sees: the system profiles.
    static var systemProfiles: [AgentProfile] { [developer] }
}
