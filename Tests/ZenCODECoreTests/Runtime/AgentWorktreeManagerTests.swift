//
//  AgentWorktreeManagerTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

@Suite
struct AgentWorktreeManagerTests {

    @Test
    func prepareReusesTheWorktreeAndRecreatesItFromAnExistingBranch() async throws {
        try await withRepository { repository, _ in
            let first = try await AgentWorktreeManager.prepare(name: "feature", launchDirectory: repository)
            try Data("work in progress\n".utf8).write(to: first.appendingPathComponent("notes.txt"))

            // A subdirectory of the repository resolves to the same worktree.
            let subdirectory = repository.appendingPathComponent("sub", isDirectory: true)
            try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
            let second = try await AgentWorktreeManager.prepare(name: "feature", launchDirectory: subdirectory)
            #expect(second == first)
            #expect(FileManager.default.fileExists(atPath: second.appendingPathComponent("notes.txt").path))
            #expect(try await worktreeCount(of: repository) == 2)

            // Once removed, the worktree is recreated from its existing branch.
            try await git(["add", "-A"], in: first)
            try await commit("notes", in: first)
            try await git(["worktree", "remove", "--force", first.path], in: repository)
            let recreated = try await AgentWorktreeManager.prepare(name: "feature", launchDirectory: repository)
            #expect(recreated == first)
            #expect(try await git(["log", "-1", "--format=%s"], in: recreated) == "notes")
            #expect(try await git(["rev-parse", "--abbrev-ref", "HEAD"], in: recreated) == "feature")
        }
    }

    @Test
    func aConflictingMergeKeepsTheWorktreeAndLeavesNoMergeInProgress() async throws {
        try await withRepository { repository, _ in
            let directory = try await AgentWorktreeManager.prepare(name: "feature", launchDirectory: repository)
            try Data("worktree\n".utf8).write(to: directory.appendingPathComponent("file.txt"))
            try await git(["add", "-A"], in: directory)
            try await commit("worktree change", in: directory)
            try Data("main\n".utf8).write(to: repository.appendingPathComponent("file.txt"))
            try await git(["add", "-A"], in: repository)
            try await commit("main change", in: repository)
            let mainHead = try await git(["rev-parse", "HEAD"], in: repository)
            let worktree = AgentWorktree(name: "feature", directory: directory)
            let inspection = try await AgentWorktreeManager.inspect(worktree)

            let outcome = await AgentWorktreeManager.perform(.merge, worktree: worktree, inspection: inspection)

            #expect(!outcome.succeeded)
            #expect(outcome.lines.count >= 2)
            #expect(outcome.lines.last == "Merge manually: git -C \(inspection.mainRoot.path) merge feature")
            #expect(outcome.lines.contains { $0.contains("CONFLICT") || $0.contains("conflict") })
            #expect(try await !gitSucceeds(["rev-parse", "-q", "--verify", "MERGE_HEAD"], in: repository))
            #expect(try await git(["status", "--porcelain"], in: repository).isEmpty)
            #expect(try await git(["rev-parse", "HEAD"], in: repository) == mainHead)
            #expect(try String(contentsOf: repository.appendingPathComponent("file.txt"), encoding: .utf8) == "main\n")
            #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("file.txt").path))
            #expect(try await gitSucceeds(["rev-parse", "--verify", "--quiet", "refs/heads/feature"], in: repository))
            #expect(try await worktreeCount(of: repository) == 2)
        }
    }

    // MARK: - Support

    /// Runs `body` with a fresh Git repository named `app` on branch `main`
    /// and an isolated support directory, both removed afterwards.
    private func withRepository(
        _ body: (_ repository: URL, _ support: URL) async throws -> Void
    ) async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let repository = try await makeRepository(at: base.appendingPathComponent("app", isDirectory: true))
        let support = base.appendingPathComponent("support", isDirectory: true)
        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            try await body(repository, support)
        }
    }

    /// A repository with one commit of `file.txt` on `main`. The identity is
    /// in its local configuration, shared by its worktrees, so the code under
    /// test commits without identity flags.
    private func makeRepository(at repository: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try await git(["init", "--quiet"], in: repository)
        try await git(["symbolic-ref", "HEAD", "refs/heads/main"], in: repository)
        try await git(["config", "user.name", "ZenCODE Tests"], in: repository)
        try await git(["config", "user.email", "tests@example.com"], in: repository)
        try await git(["config", "commit.gpgsign", "false"], in: repository)
        try Data("initial\n".utf8).write(to: repository.appendingPathComponent("file.txt"))
        try await git(["add", "file.txt"], in: repository)
        try await commit("initial", in: repository)
        return repository
    }

    private func commit(_ message: String, in directory: URL) async throws {
        try await git(
            ["-c", "user.name=ZenCODE Tests", "-c", "user.email=tests@example.com", "commit", "--quiet", "-m", message],
            in: directory
        )
    }

    private func worktreeCount(of repository: URL) async throws -> Int {
        try await git(["worktree", "list", "--porcelain"], in: repository)
            .split(separator: "\n")
            .filter { $0.hasPrefix("worktree ") }
            .count
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL) async throws -> String {
        let result = try await runGit(arguments, in: directory)
        try #require(result.exitCode == 0, "git \(arguments.joined(separator: " ")): \(result.stderr)")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func gitSucceeds(_ arguments: [String], in directory: URL) async throws -> Bool {
        try await runGit(arguments, in: directory).exitCode == 0
    }

    private func runGit(_ arguments: [String], in directory: URL) async throws -> AsyncProcessResult {
        try await AsyncProcessRunner.run(
            executableURL: GitExecutableResolver.executableURL(),
            arguments: ["-C", directory.path] + arguments,
            environment: DeveloperToolEnvironment.processEnvironment(),
            timeout: 60
        )
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-worktree-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
