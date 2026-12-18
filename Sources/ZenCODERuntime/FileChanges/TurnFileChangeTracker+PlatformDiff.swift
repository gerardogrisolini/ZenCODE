//
//  TurnFileChangeTracker+PlatformDiff.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import Synchronization
import ToolCore

#if canImport(Darwin) || canImport(Glibc)
extension TurnFileChangeTracker {
    /// Diffs one before/after pair with a single
    /// `git diff --no-index --numstat --binary`, which prints the numstat line,
    /// a blank separator line, and then the binary-safe patch.
    ///
    /// A missing side is `/dev/null`: `git diff --no-index` rejects a
    /// nonexistent path with exit 1 and empty output, indistinguishable from
    /// "differences found", which left added/deleted files patchless. For the
    /// numstat, `/dev/null` counts exactly like an empty file.
    func platformDiff(
        before: Data?,
        after: Data?,
        displayPath: String,
        existedBefore: Bool,
        existsNow: Bool
    ) async -> FileDiff {
        let beforeData = before ?? Data()
        let afterData = after ?? Data()

        if beforeData == afterData {
            return FileDiff(stats: nil, patch: nil)
        }

        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let beforeURL = temporaryDirectory.appendingPathComponent("before")
        let afterURL = temporaryDirectory.appendingPathComponent("after")

        do {
            try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            if existedBefore {
                try beforeData.write(to: beforeURL)
            }
            if existsNow {
                try afterData.write(to: afterURL)
            }
            defer {
                try? fileManager.removeItem(at: temporaryDirectory)
            }

            let result = try await runGit(
                arguments: [
                    "diff",
                    "--no-index",
                    "--numstat",
                    "--binary",
                    "--",
                    existedBefore ? beforeURL.path : "/dev/null",
                    existsNow ? afterURL.path : "/dev/null"
                ]
            )

            guard !result.timedOut,
                  result.exitCode == 0 || result.exitCode == 1 else {
                return FileDiff(stats: nil, patch: nil)
            }

            let output = Self.splitNumstatAndPatch(result.stdout)
            return FileDiff(
                stats: Self.diffStats(fromNumstat: output.numstat),
                patch: rewrittenPatch(
                    output.patch,
                    displayPath: displayPath,
                    beforePath: existedBefore ? "a/\(displayPath)" : "/dev/null",
                    afterPath: existsNow ? "b/\(displayPath)" : "/dev/null"
                )
            )
        } catch {
            try? fileManager.removeItem(at: temporaryDirectory)
            return FileDiff(stats: nil, patch: nil)
        }
    }

    /// Splits `--numstat --binary` output for one file pair. The numstat is a
    /// single line (git quotes paths with control characters); the patch
    /// follows the blank separator line that git emits between the two.
    static func splitNumstatAndPatch(_ output: String) -> (numstat: String, patch: String) {
        let bytes = output.utf8
        guard let newline = bytes.firstIndex(of: UInt8(ascii: "\n")) else {
            return (output, "")
        }
        var patchStart = bytes.index(after: newline)
        if patchStart < bytes.endIndex, bytes[patchStart] == UInt8(ascii: "\n") {
            patchStart = bytes.index(after: patchStart)
        }
        return (
            String(decoding: bytes[..<newline], as: UTF8.self),
            String(decoding: bytes[patchStart...], as: UTF8.self)
        )
    }

    static func diffStats(fromNumstat numstat: String) -> DiffStats? {
        guard let firstLine = numstat.split(whereSeparator: \.isNewline).first else {
            return nil
        }

        let fields = firstLine.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count >= 2 else {
            return nil
        }

        let additionsField = String(fields[0])
        let deletionsField = String(fields[1])

        if additionsField == "-" || deletionsField == "-" {
            return DiffStats(additions: 0, deletions: 0, isBinary: true)
        }

        return DiffStats(
            additions: Int(additionsField) ?? 0,
            deletions: Int(deletionsField) ?? 0,
            isBinary: false
        )
    }

    /// Every call of the tracker is read-only; `--no-optional-locks` keeps
    /// `git status` from taking `.git/index.lock` against another agent's commit.
    func runGit(arguments: [String]) async throws -> AsyncProcessResult {
        gitInvocationCount += 1
        return try await AsyncProcessRunner.run(
            executableURL: GitExecutableResolver.executableURL(),
            arguments: ["--no-optional-locks"] + arguments,
            environment: DeveloperToolEnvironment.processEnvironment(),
            timeout: 5
        )
    }

    // MARK: - Worktree reconciliation

    /// Reads and stores the current content of every file that is already dirty
    /// (relative to `HEAD`/index) when the turn begins.
    func captureInitialWorktreeBaseline() async {
        guard let repositoryRoot = await repositoryRootPath() else {
            return
        }

        for relativePath in await gitStatusDirtyRelativePaths(repositoryRoot: repositoryRoot) {
            let absolutePath = URL(fileURLWithPath: repositoryRoot)
                .appendingPathComponent(relativePath)
                .standardizedFileURL
                .path
            guard !initialWorktreeDirtyContents.keys.contains(absolutePath) else {
                continue
            }

            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: absolutePath, isDirectory: &isDirectory)
            if exists && isDirectory.boolValue {
                continue
            }
            let content = exists
                ? try? Data(contentsOf: URL(fileURLWithPath: absolutePath))
                : nil
            initialWorktreeDirtyContents[absolutePath] = .some(content)
        }
    }

    /// Adds snapshots for files changed during the turn that were not captured
    /// through per-tool baselines (e.g. changes made by `local.exec`,
    /// sub-agents, or MCP tools). Only runs when the initial worktree baseline
    /// was captured, so changes that predate the turn are never reported.
    func reconcileWorktreeChangesIfNeeded() async {
        guard didCaptureInitialWorktree,
              let repositoryRoot = await repositoryRootPath() else {
            return
        }

        let basePath = baseDirectoryURL.path
        let initiallyDirtyPaths = initialWorktreeDirtyContents.keys.map {
            String($0.dropFirst(repositoryRoot.count + 1))
        }
        // A tool can restore a pre-existing dirty file to HEAD or remove an
        // untracked file; neither path then appears in the current Git status.
        let paths = Set(await gitStatusDirtyRelativePaths(repositoryRoot: repositoryRoot))
            .union(initiallyDirtyPaths)
        for relativePath in paths.sorted() {
            let absolutePath = URL(fileURLWithPath: repositoryRoot)
                .appendingPathComponent(relativePath)
                .standardizedFileURL
                .path
            guard absolutePath == basePath || absolutePath.hasPrefix(basePath + "/") else {
                continue
            }
            guard snapshotsByPath[absolutePath] == nil else {
                continue
            }

            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: absolutePath, isDirectory: &isDirectory)
            if exists && isDirectory.boolValue {
                continue
            }

            let beforeData: Data?
            if let storedContent = initialWorktreeDirtyContents[absolutePath] {
                // File was already dirty at turn start: baseline is its content then.
                beforeData = storedContent
            } else {
                // File was clean at turn start: baseline is the committed HEAD content.
                beforeData = await gitHeadContent(
                    repositoryRoot: repositoryRoot,
                    relativePath: relativePath
                )
            }

            // A delegated start can capture this path while Git is suspended.
            guard snapshotsByPath[absolutePath] == nil else { continue }
            snapshotsByPath[absolutePath] = Snapshot(
                absolutePath: absolutePath,
                displayPath: displayPath(for: absolutePath),
                beforeData: beforeData,
                existedInitially: beforeData != nil
            )
        }
    }

    /// The repository root, looked up with `git rev-parse` once per tracker:
    /// only a successful lookup is cached.
    func repositoryRootPath() async -> String? {
        if let cachedRepositoryRootPath {
            return cachedRepositoryRootPath
        }
        // A tracker lives one turn: the root found once is kept for the process.
        if let knownRoot = Self.knownRepositoryRoots.withLock({ $0[baseDirectoryURL.path] }) {
            cachedRepositoryRootPath = knownRoot
            return knownRoot
        }
        guard let result = try? await runGit(
            arguments: ["-C", baseDirectoryURL.path, "rev-parse", "--show-toplevel"]
        ),
            !result.timedOut,
            result.exitCode == 0 else {
            return nil
        }
        let path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            return nil
        }
        let repositoryRoot = URL(fileURLWithPath: path).standardizedFileURL.path
        cachedRepositoryRootPath = repositoryRoot
        Self.knownRepositoryRoots.withLock { $0[baseDirectoryURL.path] = repositoryRoot }
        return repositoryRoot
    }

    /// Repository roots found in this process, by working directory; only
    /// found roots are kept, so a repository created later is still found.
    static let knownRepositoryRoots = Mutex<[String: String]>([:])

    func gitStatusDirtyRelativePaths(repositoryRoot: String) async -> [String] {
        guard let result = try? await runGit(
            arguments: [
                "-C", repositoryRoot,
                "status", "--porcelain", "-z",
                "--no-renames", "--untracked-files=all"
            ]
        ),
            !result.timedOut,
            result.exitCode == 0 else {
            return []
        }

        var relativePaths: [String] = []
        for token in result.stdoutData.split(separator: 0, omittingEmptySubsequences: true) {
            // Porcelain v1 records are "XY <path>": two status columns, one
            // separator space, then the repository-root-relative path.
            guard token.count > 3 else {
                continue
            }
            let pathBytes = token.dropFirst(3)
            let relativePath = String(decoding: pathBytes, as: UTF8.self)
            if !relativePath.isEmpty {
                relativePaths.append(relativePath)
            }
        }
        return relativePaths
    }

    func gitHeadContent(repositoryRoot: String, relativePath: String) async -> Data? {
        guard let result = try? await runGit(
            arguments: ["-C", repositoryRoot, "show", "HEAD:\(relativePath)"]
        ),
            !result.timedOut,
            result.exitCode == 0 else {
            return nil
        }
        return result.stdoutData
    }
}
#endif
