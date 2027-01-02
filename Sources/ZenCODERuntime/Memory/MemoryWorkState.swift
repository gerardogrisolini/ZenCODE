//
//  MemoryWorkState.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Detects memory entries that describe work as uncommitted although Git shows
//  it committed since, so the model knows to verify before trusting them.
//

import FeatureKit
import Foundation
import ToolCore

/// Staleness check for the Git state an entry describes.
///
/// The commits are made by the operator, outside the turn, so an entry saved
/// while the work was still in the working tree keeps saying "not committed"
/// long after it was. The entry is not wrong to have said so, and it often
/// holds durable decisions besides, so it is annotated, never archived.
///
/// The check is conservative and fails closed: a missing note costs the model
/// one `git status` it would have run anyway, while a false note teaches it to
/// distrust correct memory. A note is produced only when all of these hold:
///
/// - the text says so with one of a fixed list of explicit markers
///   (``describesUncommittedWork(_:)``), and nothing else (not "working tree",
///   "in progress" or "WIP");
/// - it cites paths that exist in the checkout, read as ``MemoryCitedPaths``
///   reads them, at most ``maximumPaths`` of them;
/// - the date of its last change is known;
/// - the workspace root is in a Git work tree, none of those paths has a
///   pending change (`git status`: the work may really be uncommitted then),
///   and `HEAD` holds a commit on them dated strictly after the last change of
///   the entry. The note names the oldest such commit.
///
/// Git is only asked, read-only through ``FeatureReadOnlyGit`` (no program
/// chosen by the repository runs), when an entry carries a marker and cites an
/// existing path, each command bounded by ``commandTimeout`` and all of a call
/// by its budget. Any error, timeout or a missing `git` yields no note; nothing
/// throws to the caller.
enum MemoryWorkState {
    /// Paths of one entry handed to Git.
    static let maximumPaths = 20
    /// Time limit of one Git command.
    static let commandTimeout: TimeInterval = 3
    /// Time all the checks of one automatic recall share: past it, the entries
    /// left are not annotated.
    static let recallBudget: Duration = .milliseconds(1_500)
    /// Time all the checks of one `memory.read`, `memory.search` or `memory.get`
    /// call share.
    static let toolBudget: Duration = .seconds(3)
    /// What the log of the cited paths may print before it is judged unusable
    /// (and no note is given).
    private static let maximumGitOutputBytes = 256 * 1_024

    // MARK: - Recognition

    /// Whether `text` says in so many words that work is not committed, in
    /// either language the journal is written in: `non committat…` (any
    /// ending), `non ancora committat…`, `non è committat…`, `non è ancora
    /// committat…`, `non sono committat…`, `not committed`, `not yet committed`
    /// and `uncommitted`, without regard to case.
    static func describesUncommittedWork(_ text: String) -> Bool {
        let normalized = text.precomposedStringWithCanonicalMapping
        return markerExpression.firstMatch(
            in: normalized,
            range: NSRange(normalized.startIndex..., in: normalized)
        ) != nil
    }

    /// Whole words only: `uncommittedness` or `anon committato` are not
    /// markers.
    private static let markerExpression = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_])(?:non\s+(?:ancora\s+|è\s+(?:ancora\s+)?|sono\s+)?committat\p{L}*|not\s+(?:yet\s+)?committed|uncommitted)(?![\p{L}\p{N}_])"#,
        options: [.caseInsensitive]
    )

    /// The date of the last change of an entry, as its tool rendering knows it:
    /// `max(createdAt, updatedAt)`.
    static func lastModified(of entry: MemoryEntry) -> Date {
        max(entry.createdAt, entry.updatedAt)
    }

    /// The date of the last change of an entry as its recalled bullet shows it:
    /// the `Updated:` line when there is one, otherwise `Timestamp:`
    /// (`YYYY-MM-DD HH:mm <TZ identifier>`, the journal's own format and
    /// parser). `nil` when the bullet has neither line or the line is not a
    /// date; an `Updated:` that cannot be read is not replaced by the older
    /// `Timestamp:`, because an earlier date would make the check looser.
    static func lastModified(inBullet bullet: String) -> Date? {
        let metadata = MemoryEntryMetadata(content: bulletContent(bullet))
        guard let stamp = metadata.updated ?? metadata.timestamp else {
            return nil
        }
        return MemoryEntryMetadata.date(fromTimestamp: stamp)
    }

    /// A bullet of the recall block, `- [id: <UUID>] <first line>` followed by
    /// indented lines, as the content lines of the entry, which is the shape
    /// `MemoryEntryMetadata` reads.
    private static func bulletContent(_ bullet: String) -> String {
        var lines = bullet.components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("- [id: "),
           let close = first.firstIndex(of: "]") {
            lines[0] = String(first[first.index(after: close)...])
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Note

    /// The commit a note cites.
    struct FollowingCommit: Equatable {
        /// `%h`: the abbreviated hash.
        let shortHash: String
        /// `YYYY-MM-DD`, the committer date in the committer's own zone.
        let date: String
    }

    /// The one-line note for `commit`.
    static func note(for commit: FollowingCommit) -> String {
        "Described as uncommitted, but its cited paths have no pending changes and were committed after this entry (first: `\(commit.shortHash)`, \(commit.date)): its State and Next may be outdated; verify before relying on them."
    }

    /// The note for one entry whose text is `text` and whose last change is
    /// `lastModified`, or `nil` when any condition of the check fails.
    /// `deadline` bounds the Git commands the check starts. `git` is the git of
    /// the caller's recall or tool call, made at its first check.
    static func note(
        forText text: String,
        lastModified: Date,
        workspaceRoot: URL,
        deadline: ContinuousClock.Instant,
        git: inout FeatureReadOnlyGit?
    ) async -> String? {
        guard describesUncommittedWork(text) else {
            return nil
        }
        let paths = Array(
            MemoryCitedPaths.existing(
                in: text,
                workspaceRoot: workspaceRoot
            )
            .prefix(maximumPaths)
        )
        guard !paths.isEmpty,
              let commit = await firstCommit(
                  after: lastModified,
                  touching: paths,
                  in: workspaceRoot,
                  deadline: deadline,
                  git: &git
              ) else {
            return nil
        }
        return note(for: commit)
    }

    /// The notes of the entries of one tool result, by entry id: an entry gets
    /// one when ``note(forText:lastModified:workspaceRoot:deadline:git:)``
    /// has it. The entries are checked in order and the ones left when the
    /// budget ends are not annotated.
    static func notes(for entries: [MemoryEntry], workspaceRoot: URL) async -> [UUID: String] {
        let deadline = ContinuousClock.now.advanced(by: toolBudget)
        var notes: [UUID: String] = [:]
        var git: FeatureReadOnlyGit?
        for entry in entries where describesUncommittedWork(entry.content) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                break
            }
            if let note = await note(
                forText: entry.content,
                lastModified: lastModified(of: entry),
                workspaceRoot: workspaceRoot,
                deadline: deadline,
                git: &git
            ) {
                notes[entry.id] = note
            }
        }
        return notes
    }

    // MARK: - Git

    /// The oldest commit of `HEAD` on `paths` dated strictly after
    /// `lastModified`, provided the root is in a work tree and `paths` have no
    /// pending change; `nil` otherwise, and on any failure.
    private static func firstCommit(
        after lastModified: Date,
        touching paths: [String],
        in root: URL,
        deadline: ContinuousClock.Instant,
        git: inout FeatureReadOnlyGit?
    ) async -> FollowingCommit? {
        // Outside a work tree `git status` fails, which ends the check there.
        guard let status = await runGit(
            .status,
            ["--porcelain", "--untracked-files=all", "--"] + paths,
            in: root,
            deadline: deadline,
            git: &git
        ), status.allSatisfy(\.isWhitespace) else {
            return nil
        }
        // `--since` only narrows the log; the comparison below is the strict
        // one, on the committer date as `--since` reads it.
        guard let since = Int(exactly: lastModified.timeIntervalSince1970.rounded(.down)),
              let log = await runGit(
            .log,
            ["--format=%h%x09%ct%x09%cI", "--since=@\(max(since, 0))", "HEAD", "--"] + paths,
            in: root,
            deadline: deadline,
            git: &git
        ) else {
            return nil
        }
        return firstCommit(after: lastModified, inLog: log)
    }

    /// The oldest commit of `log` (lines `%h<TAB>%ct<TAB>%cI`, as `git log`
    /// prints them, newest first) whose committer date is strictly after
    /// `lastModified`. Lines of another shape are ignored.
    static func firstCommit(after lastModified: Date, inLog log: String) -> FollowingCommit? {
        var oldest: FollowingCommit?
        var oldestSeconds = Int.max
        for line in log.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3,
                  !fields[0].isEmpty,
                  fields[0].allSatisfy(\.isHexDigit),
                  let seconds = Int(fields[1]),
                  Date(timeIntervalSince1970: TimeInterval(seconds)) > lastModified,
                  let day = isoDay(fields[2]) else {
                continue
            }
            // `<=`: of two commits at the same second, the one listed last is
            // the older in the history.
            if seconds <= oldestSeconds {
                oldest = FollowingCommit(shortHash: String(fields[0]), date: day)
                oldestSeconds = seconds
            }
        }
        return oldest
    }

    /// `YYYY-MM-DD` from the start of a strict ISO 8601 date and time.
    private static func isoDay(_ text: Substring) -> String? {
        let day = text.prefix(10)
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard day.count == 10,
              parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        return String(day)
    }

    /// Standard output of a read-only Git command run in `root`, or `nil` when
    /// it cannot run, does not finish in time, fails, or prints too much.
    /// `git` is made on the first call, within the same time limits.
    private static func runGit(
        _ command: FeatureReadOnlyGit.Command,
        _ arguments: [String],
        in root: URL,
        deadline: ContinuousClock.Instant,
        git: inout FeatureReadOnlyGit?
    ) async -> String? {
        #if os(macOS) || os(Linux)
        /// The limit of the next command, `nil` when too little is left.
        func timeLimit() -> TimeInterval? {
            let remaining = deadline - ContinuousClock.now
            let seconds = Double(remaining.components.seconds)
                + Double(remaining.components.attoseconds) / 1e18
            return seconds > 0.05 && !Task.isCancelled ? min(commandTimeout, seconds) : nil
        }
        do {
            if git == nil {
                guard let timeout = timeLimit() else {
                    return nil
                }
                git = try await FeatureReadOnlyGit(
                    executableURL: GitExecutableResolver.executableURL(),
                    workingDirectory: root,
                    environment: DeveloperToolEnvironment.processEnvironment(),
                    timeout: timeout
                )
            }
            guard let timeout = timeLimit(),
                  let result = try await git?.run(
                      command,
                      arguments,
                      timeout: timeout,
                      maximumOutputBytesPerStream: maximumGitOutputBytes
                  ),
                  !result.timedOut, result.exitCode == 0, !result.stdoutWasTruncated else {
                return nil
            }
            return result.stdout
        } catch {
            return nil
        }
        #else
        _ = command
        _ = arguments
        _ = root
        _ = deadline
        return nil
        #endif
    }
}
