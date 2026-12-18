//
//  TerminalGitStatusSummary+Reading.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  How the working-tree summary of the status bar is read, shared by the
//  terminal status bar and the macOS app: the same git commands, time limit,
//  and parsing.
//

import Foundation
import ZenCODERuntime

extension TerminalGitStatusSummary {
    /// The time limit of each git command of the summary.
    public static let defaultTimeout: TimeInterval = 2

    /// What one summary reads of the untracked files. The summary is refreshed
    /// after every file mutation, so the work of a refresh is bounded: the
    /// files past a limit still count as changed files, but add no line (the
    /// same as an empty or binary file), never a partial or estimated count.
    struct UntrackedReadingLimits: Equatable, Sendable {
        /// The most untracked files whose lines are read; a working tree with
        /// more lists them all as changed files and adds no line.
        var fileCount: Int
        /// The largest size of a file whose lines are read. A source or text
        /// file is far below it; a larger one is generated or data, and adds
        /// no line.
        var bytesPerFile: Int
        /// The bytes read from every file of one summary. A file larger than
        /// what remains adds no line (a smaller one after it still can).
        var totalBytes: Int

        static let standard = UntrackedReadingLimits(
            fileCount: 10_000,
            bytesPerFile: 8 * 1_024 * 1_024,
            totalBytes: 64 * 1_024 * 1_024
        )
    }

    /// The leading bytes git inspects for a NUL byte to tell a binary file.
    static let binaryProbeLength = 8_000

    /// The bytes read from a file at a time, between two checks of the
    /// deadline and of the cancellation.
    static let readChunkLength = 64 * 1_024

    /// The summary of `workingDirectory`, read off the caller's actor with
    /// `git diff --numstat HEAD --` and `git status --porcelain=v1
    /// --untracked-files=all -z`: changed files (tracked changes against
    /// `HEAD` plus untracked files) with added and deleted lines, where every
    /// line of an untracked file counts as added, as `git diff --numstat`
    /// would count it once the file is added. `nil` outside a git repository,
    /// without git, when the diff fails or times out (`timeout` seconds per
    /// command), or when the calling task is cancelled; a failed status counts
    /// no untracked file, and untracked files whose repository root cannot be
    /// read add no line.
    ///
    /// The lines of the untracked files are read within the same `timeout`
    /// (counted from when the reading starts), at most 8 MiB per file and
    /// 64 MiB overall, and for at most 10,000 files; what the limits leave
    /// unread adds no line but still counts as a changed file.
    @concurrent
    public static func read(
        in workingDirectory: URL,
        timeout: TimeInterval = defaultTimeout
    ) async -> TerminalGitStatusSummary? {
        await read(in: workingDirectory, timeout: timeout, limits: .standard)
    }

    /// `read(in:timeout:)` with the limits of the untracked files reading.
    @concurrent
    static func read(
        in workingDirectory: URL,
        timeout: TimeInterval,
        limits: UntrackedReadingLimits
    ) async -> TerminalGitStatusSummary? {
        #if canImport(Darwin) || canImport(Glibc)
        do {
            let diff = try await AsyncProcessRunner.run(
                executableURL: GitExecutableResolver.executableURL(),
                arguments: ["--no-optional-locks", "diff", "--numstat", "HEAD", "--"],
                workingDirectory: workingDirectory,
                timeout: timeout,
                stdoutLineLimit: 10_000
            )
            guard diff.exitCode == 0, !diff.timedOut else {
                return nil
            }
            let diffSummary = numstatSummary(from: diff.stdout)
            let untracked = try await repositoryUntrackedSummary(
                in: workingDirectory,
                timeout: timeout,
                limits: limits
            )
            // A refresh cancelled while a git command ran must not report.
            try Task.checkCancellation()
            return TerminalGitStatusSummary(
                changedFileCount: diffSummary.changedFileCount + untracked.changedFileCount,
                additions: diffSummary.additions + untracked.additions,
                deletions: diffSummary.deletions
            )
        } catch {
            return nil
        }
        #else
        _ = workingDirectory
        _ = timeout
        _ = limits
        return nil
        #endif
    }

    /// Parses `git diff --numstat` output: one changed file per line with at
    /// least three tab-separated fields; a binary file (`-`) counts as a
    /// changed file with no lines.
    public static func numstatSummary(from output: String) -> TerminalGitStatusSummary {
        var changedFileCount = 0
        var additions = 0
        var deletions = 0
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count >= 3 else {
                continue
            }
            changedFileCount += 1
            additions += Int(fields[0]) ?? 0
            deletions += Int(fields[1]) ?? 0
        }
        return TerminalGitStatusSummary(
            changedFileCount: changedFileCount,
            additions: additions,
            deletions: deletions
        )
    }

    /// Counts the untracked files (`?? ` lines) of `git status --porcelain=v1`.
    public static func untrackedFileCount(fromPorcelain output: String) -> Int {
        output
            .split(separator: "\n", omittingEmptySubsequences: true)
            .filter { $0.hasPrefix("?? ") }
            .count
    }

    /// The untracked paths (`?? ` entries) of `git status --porcelain=v1 -z`,
    /// relative to the repository root and unquoted. The second path of a
    /// rename entry is its own NUL-terminated field without status, so it is
    /// never taken for an untracked file.
    public static func untrackedPaths(fromNULTerminatedPorcelain output: String) -> [String] {
        output
            .split(separator: "\0", omittingEmptySubsequences: true)
            .filter { $0.hasPrefix("?? ") }
            .map { String($0.dropFirst(3)) }
    }

    /// The lines `git diff --numstat` counts as added for the new file at
    /// `url`: a symbolic link adds one line (its target); a regular file adds
    /// its newline-terminated lines plus a last line without newline. An
    /// empty, unreadable, or binary file (a NUL byte in its first 8000 bytes),
    /// a file larger than 8 MiB (the per-file limit of the summary), and any
    /// other item (a nested repository) add none.
    public static func addedLineCount(ofUntrackedFileAt url: URL) -> Int {
        let reading = try? readAddedLines(
            ofUntrackedFileAt: url,
            maximumBytes: UntrackedReadingLimits.standard.bytesPerFile,
            deadline: nil
        )
        return reading?.addedLines ?? 0
    }

    /// The lines `git diff --numstat` counts as added for a new file with
    /// `contents`; `0` when the contents are empty or binary (a NUL byte in
    /// the first 8000 bytes).
    static func addedLineCount(ofContents contents: Data) -> Int {
        var counter = AddedLineCounter()
        counter.append(contents)
        return counter.addedLines
    }

    /// The lines of a new file, counted from consecutive chunks of its
    /// contents so that a large file is never held in memory at once.
    struct AddedLineCounter {
        /// The bytes counted so far.
        private(set) var byteCount = 0
        /// Whether a NUL byte appeared in the first 8000 bytes; the chunks
        /// after it are ignored.
        private(set) var isBinary = false
        private var newlineCount = 0
        private var lastByte: UInt8?

        /// The lines the contents add: none when empty or binary, otherwise
        /// the newlines plus a last line without one.
        var addedLines: Int {
            guard !isBinary, let lastByte else {
                return 0
            }
            return lastByte == UInt8(ascii: "\n") ? newlineCount : newlineCount + 1
        }

        mutating func append(_ chunk: Data) {
            guard !isBinary else {
                return
            }
            chunk.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                guard let last = buffer.last else {
                    return
                }
                if byteCount < TerminalGitStatusSummary.binaryProbeLength,
                   buffer.prefix(TerminalGitStatusSummary.binaryProbeLength - byteCount).contains(0) {
                    isBinary = true
                    return
                }
                for byte in buffer where byte == UInt8(ascii: "\n") {
                    newlineCount += 1
                }
                byteCount += buffer.count
                lastByte = last
            }
        }
    }

    /// What reading one untracked item cost and yielded.
    struct UntrackedFileReading: Equatable {
        var addedLines: Int
        var bytesRead: Int
    }

    /// Reads the lines `git diff --numstat` counts as added for the new item
    /// at `url`, never more than `maximumBytes` bytes of it. An item that is
    /// larger, binary, unreadable, not finished by `deadline`, or not a
    /// regular file or symbolic link adds no line (see
    /// `addedLineCount(ofUntrackedFileAt:)`). Throws only `CancellationError`,
    /// checked before every chunk read.
    static func readAddedLines(
        ofUntrackedFileAt url: URL,
        maximumBytes: Int,
        deadline: ContinuousClock.Instant?
    ) throws -> UntrackedFileReading {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return UntrackedFileReading(addedLines: 0, bytesRead: 0)
        }
        switch attributes[.type] as? FileAttributeType {
        case FileAttributeType.typeSymbolicLink:
            return UntrackedFileReading(addedLines: 1, bytesRead: 0)
        case FileAttributeType.typeRegular:
            break
        default:
            return UntrackedFileReading(addedLines: 0, bytesRead: 0)
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= Int64(max(maximumBytes, 0)),
              let handle = try? FileHandle(forReadingFrom: url) else {
            return UntrackedFileReading(addedLines: 0, bytesRead: 0)
        }
        defer { try? handle.close() }
        var counter = AddedLineCounter()
        while true {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline {
                return UntrackedFileReading(addedLines: 0, bytesRead: counter.byteCount)
            }
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: readChunkLength)
            } catch {
                return UntrackedFileReading(addedLines: 0, bytesRead: counter.byteCount)
            }
            guard let chunk, !chunk.isEmpty else {
                break
            }
            counter.append(chunk)
            // The file grew past the limit since its size was read.
            if counter.isBinary || counter.byteCount > maximumBytes {
                return UntrackedFileReading(addedLines: 0, bytesRead: counter.byteCount)
            }
        }
        return UntrackedFileReading(addedLines: counter.addedLines, bytesRead: counter.byteCount)
    }

    /// The untracked paths as changed files, with the lines of the files that
    /// `limits` and `deadline` leave readable as additions, in order. Without
    /// `rootURL` (the repository root could not be read), more files than
    /// `limits.fileCount`, or past `deadline`, the files still count as
    /// changed files but add no line. Throws only `CancellationError`.
    static func untrackedSummary(
        of paths: [String],
        under rootURL: URL?,
        limits: UntrackedReadingLimits,
        deadline: ContinuousClock.Instant
    ) throws -> TerminalGitStatusSummary {
        var additions = 0
        if let rootURL, paths.count <= limits.fileCount {
            var remainingBytes = limits.totalBytes
            for path in paths {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    break
                }
                let reading = try readAddedLines(
                    ofUntrackedFileAt: rootURL.appendingPathComponent(path),
                    maximumBytes: min(limits.bytesPerFile, remainingBytes),
                    deadline: deadline
                )
                additions += reading.addedLines
                remainingBytes -= reading.bytesRead
            }
        }
        return TerminalGitStatusSummary(changedFileCount: paths.count, additions: additions, deletions: 0)
    }

    /// The untracked files of the repository of `workingDirectory` with their
    /// lines as additions; no file when `git status` fails or times out.
    private static func repositoryUntrackedSummary(
        in workingDirectory: URL,
        timeout: TimeInterval,
        limits: UntrackedReadingLimits
    ) async throws -> TerminalGitStatusSummary {
        let none = TerminalGitStatusSummary(changedFileCount: 0, additions: 0, deletions: 0)
        guard let status = await gitOutput(
            ["status", "--porcelain=v1", "--untracked-files=all", "-z"],
            in: workingDirectory,
            timeout: timeout
        ) else {
            return none
        }
        let paths = untrackedPaths(fromNULTerminatedPorcelain: status)
        guard !paths.isEmpty else {
            return none
        }
        // Porcelain paths are relative to the repository root, which differs
        // from `workingDirectory` when that is a subdirectory. The root is not
        // asked for when no file will be read.
        var rootURL: URL?
        if paths.count <= limits.fileCount,
           let root = await gitOutput(["rev-parse", "--show-toplevel"], in: workingDirectory, timeout: timeout)?
            .trimmingCharacters(in: .newlines),
           !root.isEmpty {
            rootURL = URL(fileURLWithPath: root, isDirectory: true)
        }
        return try untrackedSummary(
            of: paths,
            under: rootURL,
            limits: limits,
            deadline: readingDeadline(timeout: timeout)
        )
    }

    /// The instant the reading of the untracked files ends: `timeout` seconds
    /// from now, the limit of one git command.
    private static func readingDeadline(timeout: TimeInterval) -> ContinuousClock.Instant {
        let seconds = timeout.isNaN ? 0 : min(max(timeout, 0), 86_400)
        return ContinuousClock.now.advanced(by: .seconds(seconds))
    }

    /// The standard output of a git command that exits with `0` in time. The
    /// commands are read-only and run with `--no-optional-locks`, so they never
    /// take `.git/index.lock` against another agent's commit.
    private static func gitOutput(
        _ arguments: [String],
        in workingDirectory: URL,
        timeout: TimeInterval
    ) async -> String? {
        do {
            let result = try await AsyncProcessRunner.run(
                executableURL: GitExecutableResolver.executableURL(),
                arguments: ["--no-optional-locks"] + arguments,
                workingDirectory: workingDirectory,
                timeout: timeout
            )
            guard result.exitCode == 0, !result.timedOut else {
                return nil
            }
            return result.stdout
        } catch {
            return nil
        }
    }
}
