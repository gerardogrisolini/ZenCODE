//
//  MemoryWorkStateGitFixture.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  A throwaway Git repository for the Git-state note of memory entries. The
//  commit dates travel only in the environment of the one `git` process that
//  makes the commit, and the user and the signing options in its arguments, so
//  no test changes the environment of the test process or reads the global Git
//  configuration of the machine.
//

import Foundation
import ToolCore
@testable import ZenCODERuntime

struct MemoryWorkStateGitFixture {
    struct Failure: Error, CustomStringConvertible {
        let arguments: [String]
        let output: String

        var description: String {
            "git \(arguments.joined(separator: " ")) failed: \(output)"
        }
    }

    let directory: URL

    /// A new directory named after a UUID under the temporary directory, with
    /// no repository in it.
    static func temporary() throws -> MemoryWorkStateGitFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-work-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return MemoryWorkStateGitFixture(directory: directory)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func write(_ relativePath: String, _ text: String) throws {
        let url = directory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func initialize() async throws {
        _ = try await git(["init", "-q"])
    }

    /// Stages everything and commits it with author and committer date `date`
    /// (any form Git accepts, e.g. `2026-10-29T10:00:00+0100`); returns the
    /// abbreviated hash Git prints for it.
    @discardableResult
    func commitAll(_ message: String, at date: String) async throws -> String {
        _ = try await git(["add", "-A"])
        _ = try await git(
            ["commit", "-q", "--no-verify", "-m", message],
            environment: ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date]
        )
        return try await git(["log", "-1", "--format=%h"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func git(_ arguments: [String], environment: [String: String] = [:]) async throws -> String {
        var processEnvironment = DeveloperToolEnvironment.processEnvironment()
        // Neither the system nor the user configuration of the machine takes
        // part: signing, hooks and templates would make the fixture depend on it.
        processEnvironment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        processEnvironment["GIT_CONFIG_NOSYSTEM"] = "1"
        processEnvironment.merge(environment) { _, new in new }
        let fullArguments = [
            "-c", "user.name=ZenCODE Tests",
            "-c", "user.email=tests@example.invalid",
            "-c", "commit.gpgsign=false",
            "-c", "init.defaultBranch=main",
        ] + arguments
        let result = try await AsyncProcessRunner.run(
            executableURL: GitExecutableResolver.executableURL(),
            arguments: fullArguments,
            workingDirectory: directory,
            environment: processEnvironment,
            timeout: 60
        )
        guard result.exitCode == 0, !result.timedOut else {
            throw Failure(arguments: arguments, output: result.stderr + result.stdout)
        }
        return result.stdout
    }
}
