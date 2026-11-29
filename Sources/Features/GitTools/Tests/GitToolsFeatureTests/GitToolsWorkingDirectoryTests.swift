import Foundation
import FeatureKit
import Testing
@testable import GitToolsFeature

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

/// The process environment with the developer's git configuration masked out:
/// `~/.gitconfig` and the system config (`grep.column`, `status.branch`,
/// `core.quotePath`, commit signing, ...) must not change the asserted strings,
/// and commits must work without a global identity.
private let hermeticGitEnvironment: [String: String] = {
    var environment = ProcessInfo.processInfo.environment
    environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["GIT_AUTHOR_NAME"] = "GitTools Tests"
    environment["GIT_AUTHOR_EMAIL"] = "git-tools@example.invalid"
    environment["GIT_COMMITTER_NAME"] = "GitTools Tests"
    environment["GIT_COMMITTER_EMAIL"] = "git-tools@example.invalid"
    return environment
}()

private func makeContext(workingDirectory: URL) -> FeatureContext {
    FeatureContext(workingDirectory: workingDirectory, environment: hermeticGitEnvironment)
}

/// A throwaway git repository under a UUID-named temporary directory with one
/// commit, so the tools never touch the ZenCODE checkout.
private struct TemporaryRepository {
    let root: URL
    let file: URL

    init() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-tools-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("tracked.txt")
        try "one\ntwo\nthree\n".write(to: file, atomically: true, encoding: .utf8)
        try await git(["init", "-q"])
        // Portable branch naming (`git init -b` needs git 2.28+).
        try await git(["symbolic-ref", "HEAD", "refs/heads/main"])
        try await git(["add", "--", "tracked.txt"])
        try await git(["commit", "-q", "-m", "initial commit"])
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func git(_ arguments: [String]) async throws -> FeatureProcessResult {
        let result = try await FeatureProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["git", "-c", "user.name=GitTools Tests", "-c", "user.email=git-tools@example.invalid",
                        "-c", "commit.gpgsign=false"] + arguments,
            workingDirectory: root,
            environment: GitToolsSupport.gitEnvironment(hermeticGitEnvironment),
            timeout: 60
        )
        try #require(result.exitCode == 0, "git \(arguments) failed: \(result.stderr)")
        return result
    }

    /// A context whose session working directory is an unrelated temp dir, so
    /// a tool that ignores the requested directory cannot accidentally succeed.
    func unrelatedContext() throws -> FeatureContext {
        let other = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-tools-tests-other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        return makeContext(workingDirectory: other)
    }
}

@Suite("GitTools working directory resolution")
struct GitToolsWorkingDirectoryTests {
    @Test func pathAloneSelectsRepositoryForStatusAndLog() async throws {
        let repository = try await TemporaryRepository()
        defer { repository.remove() }
        let context = try repository.unrelatedContext()
        defer { try? FileManager.default.removeItem(at: context.workingDirectory) }

        let status = try decode(GitStatusTool.Input.self, #"{"path":"\#(repository.root.path)"}"#)
        let statusOutput = try await GitStatusTool().run(status, context: context)
        #expect(statusOutput.hasPrefix("exit_code: 0"))
        #expect(statusOutput.contains("## main"))

        let log = try decode(GitLogTool.Input.self, #"{"path":"\#(repository.root.path)","limit":5}"#)
        let logOutput = try await GitLogTool().run(log, context: context)
        #expect(logOutput.hasPrefix("exit_code: 0"))
        #expect(logOutput.contains("initial commit"))
    }

    @Test func relativePathResolvesAgainstSessionWorkingDirectory() async throws {
        let repository = try await TemporaryRepository()
        defer { repository.remove() }
        let context = FeatureContext(
            workingDirectory: repository.root.deletingLastPathComponent(),
            environment: hermeticGitEnvironment
        )
        let input = try decode(GitStatusTool.Input.self, #"{"path":"\#(repository.root.lastPathComponent)"}"#)
        let resolved = try GitToolsSupport.gitWorkingDirectory(input: input, context: context)
        #expect(resolved.standardizedFileURL.path == repository.root.standardizedFileURL.path)
    }

    @Test func workingDirectoryWinsOverPath() async throws {
        let repository = try await TemporaryRepository()
        defer { repository.remove() }
        let context = try repository.unrelatedContext()
        defer { try? FileManager.default.removeItem(at: context.workingDirectory) }

        let input = try decode(
            GitStatusTool.Input.self,
            #"{"path":"\#(context.workingDirectory.path)","workingDirectory":"\#(repository.root.path)"}"#
        )
        let resolved = try GitToolsSupport.gitWorkingDirectory(input: input, context: context)
        #expect(resolved.standardizedFileURL.path == repository.root.standardizedFileURL.path)
        let output = try await GitStatusTool().run(input, context: context)
        #expect(output.contains("## main"))
    }


    @Test func nonexistentWorkingDirectoryFailsInsteadOfRunningInHostDirectory() throws {
        let context = FeatureContext(workingDirectory: FileManager.default.temporaryDirectory)
        let missing = "git-tools-missing-\(UUID().uuidString)"
        let viaWorkingDirectory = try decode(GitLogTool.Input.self, #"{"workingDirectory":"\#(missing)"}"#)
        #expect(throws: GitToolsFeatureError.self) {
            try GitToolsSupport.gitWorkingDirectory(input: viaWorkingDirectory, context: context)
        }
        let viaPath = try decode(GitLogTool.Input.self, #"{"path":"\#(missing)"}"#)
        #expect(throws: GitToolsFeatureError.self) {
            try GitToolsSupport.gitWorkingDirectory(input: viaPath, context: context)
        }
    }

    @Test func pathspecToolsKeepPathAsFileTarget() async throws {
        let repository = try await TemporaryRepository()
        defer { repository.remove() }
        let context = makeContext(workingDirectory: repository.root)

        // `path` names the file, not the directory: the repository still comes from the session.
        let diff = try decode(GitDiffTool.Input.self, #"{"path":"tracked.txt"}"#)
        #expect(try GitDiffTool.arguments(for: diff) == ["diff", "--", "tracked.txt"])
        let resolved = try GitToolsSupport.gitWorkingDirectory(input: diff, context: context)
        #expect(resolved.standardizedFileURL.path == repository.root.standardizedFileURL.path)

        let blame = try decode(GitBlameTool.Input.self, #"{"path":"tracked.txt","startLine":2,"endLine":3}"#)
        let output = try await GitBlameTool().run(blame, context: context)
        #expect(output.hasPrefix("exit_code: 0"))
        #expect(output.contains("two"))
        #expect(output.contains("three"))
        #expect(!output.contains("one"))
    }





}

@Suite("GitTools rendering helpers")
struct GitToolsRenderingTests {


}
