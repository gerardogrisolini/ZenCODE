//
//  TerminalGitStatusSummaryReadingTests.swift
//  ZenCODE
//
//  The git summary of the status bar: untracked files count among the changed
//  files and every line they hold counts as added, as `git diff --numstat`
//  counts a new file, within the limits that bound the work of a refresh.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

@Suite("TerminalGitStatusSummaryReading")
struct TerminalGitStatusSummaryReadingTests {
    private typealias Limits = TerminalGitStatusSummary.UntrackedReadingLimits

    // MARK: - Parsing

    @Test
    func addedLinesOfNewContentsMatchGitNumstat() {
        #expect(TerminalGitStatusSummary.addedLineCount(ofContents: Data()) == 0)
        #expect(TerminalGitStatusSummary.addedLineCount(ofContents: Data("one\ntwo\n".utf8)) == 2)
        #expect(TerminalGitStatusSummary.addedLineCount(ofContents: Data("one\ntwo".utf8)) == 2)
        #expect(TerminalGitStatusSummary.addedLineCount(ofContents: Data("x".utf8)) == 1)
        #expect(TerminalGitStatusSummary.addedLineCount(ofContents: Data("\n\n".utf8)) == 2)
        #expect(TerminalGitStatusSummary.addedLineCount(ofContents: Data([0x61, 0x00, 0x0A, 0x62])) == 0)
    }

    @Test
    func addedLinesDoNotDependOnHowTheContentsAreChunked() {
        let lines = Data("one\ntwo\nthree".utf8)
        for split in 0...lines.count {
            var counter = TerminalGitStatusSummary.AddedLineCounter()
            counter.append(lines.prefix(split))
            counter.append(lines.dropFirst(split))
            #expect(counter.addedLines == 3, "split at \(split)")
            #expect(counter.byteCount == lines.count, "split at \(split)")
        }

        // The NUL byte that tells a binary file is searched in the first 8000
        // bytes of the whole file, not of each chunk.
        let probe = TerminalGitStatusSummary.binaryProbeLength
        var insideProbe = Data(repeating: UInt8(ascii: "a"), count: probe)
        insideProbe[probe - 1] = 0
        var outsideProbe = Data(repeating: UInt8(ascii: "a"), count: probe)
        outsideProbe.append(0)
        for split in [1, probe - 2, probe - 1, probe] {
            var binary = TerminalGitStatusSummary.AddedLineCounter()
            binary.append(insideProbe.prefix(split))
            binary.append(insideProbe.dropFirst(split))
            #expect(binary.isBinary && binary.addedLines == 0, "split at \(split)")

            var plain = TerminalGitStatusSummary.AddedLineCounter()
            plain.append(outsideProbe.prefix(split))
            plain.append(outsideProbe.dropFirst(split))
            #expect(!plain.isBinary && plain.addedLines == 1, "split at \(split)")
        }
    }

    @Test
    func untrackedPathsComeOnlyFromUntrackedEntries() {
        let output = " M Sources/a.swift\0R  new name.swift\0old name.swift\0?? dir/new file.txt\0?? line\nbreak.txt\0A  added.swift\0"
        #expect(
            TerminalGitStatusSummary.untrackedPaths(fromNULTerminatedPorcelain: output)
                == ["dir/new file.txt", "line\nbreak.txt"]
        )
        #expect(TerminalGitStatusSummary.untrackedPaths(fromNULTerminatedPorcelain: "").isEmpty)
    }

    // MARK: - Reading a repository

    @Test
    func untrackedFilesAddEveryLineReadFromASubdirectory() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try await makeRepository(in: root)

        // One tracked line replaced: +1 -1.
        try write("first\nchanged\n", to: repository.appendingPathComponent("tracked.txt"))
        let subdirectory = repository.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        // Untracked: 3 lines, 2 lines without a final newline, a binary file, an empty file.
        try write("a\nb\nc\n", to: subdirectory.appendingPathComponent("new file.txt"))
        try write("top\nlast", to: repository.appendingPathComponent("top.txt"))
        try Data([0x00, 0x01, 0x0A, 0x02]).write(to: subdirectory.appendingPathComponent("blob.bin"))
        try write("", to: repository.appendingPathComponent("empty.txt"))

        let summary = await TerminalGitStatusSummary.read(in: subdirectory, timeout: 30)

        #expect(summary == TerminalGitStatusSummary(changedFileCount: 5, additions: 6, deletions: 1))
    }

    @Test
    func untrackedSymbolicLinksAddTheirTargetAsOneLine() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try await makeRepository(in: root)

        let directory = repository.appendingPathComponent("directory", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let links = [
            ("to-file.txt", "tracked.txt"),
            ("dangling.txt", "missing/target.txt"),
            ("to-directory", "directory"),
        ]
        for (name, destination) in links {
            try FileManager.default.createSymbolicLink(
                atPath: repository.appendingPathComponent(name).path,
                withDestinationPath: destination
            )
        }

        let summary = await TerminalGitStatusSummary.read(in: repository, timeout: 30)

        #expect(summary == TerminalGitStatusSummary(changedFileCount: 3, additions: 3, deletions: 0))
    }

    @Test
    func moreUntrackedFilesThanTheLimitStillCountAsChangedFiles() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try await makeRepository(in: root)

        try write("first\nchanged\n", to: repository.appendingPathComponent("tracked.txt"))
        for name in ["a.txt", "b.txt", "c.txt"] {
            try write("x\ny\n", to: repository.appendingPathComponent(name))
        }

        let limited = await TerminalGitStatusSummary.read(
            in: repository,
            timeout: 30,
            limits: Limits(fileCount: 2, bytesPerFile: 1_024, totalBytes: 1_024)
        )
        let unlimited = await TerminalGitStatusSummary.read(in: repository, timeout: 30)

        // Past the limit the three files stay counted, with no line.
        #expect(limited == TerminalGitStatusSummary(changedFileCount: 4, additions: 1, deletions: 1))
        #expect(unlimited == TerminalGitStatusSummary(changedFileCount: 4, additions: 7, deletions: 1))
    }

    @Test
    func filesBeyondTheByteLimitsStillCountAsChangedFiles() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try await makeRepository(in: root)

        // The files come from git in path order.
        try write("a\nb\n", to: repository.appendingPathComponent("a-small.txt")) // 4 bytes, 2 lines
        try write("1234567\n", to: repository.appendingPathComponent("b-exact.txt")) // 8 bytes, at the file limit
        try write("x\ny\n", to: repository.appendingPathComponent("c-over-total.txt")) // the total is spent
        try write("12345678\n", to: repository.appendingPathComponent("d-over-file.txt")) // 9 bytes

        let summary = await TerminalGitStatusSummary.read(
            in: repository,
            timeout: 30,
            limits: Limits(fileCount: 100, bytesPerFile: 8, totalBytes: 12)
        )

        #expect(summary == TerminalGitStatusSummary(changedFileCount: 4, additions: 3, deletions: 0))
    }

    @Test
    func aCancelledReadReportsNoSummary() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try await makeRepository(in: root)
        try write("new\n", to: repository.appendingPathComponent("new.txt"))

        let task = Task { () -> TerminalGitStatusSummary? in
            // Start only once cancelled, so the outcome never depends on timing.
            while !Task.isCancelled {
                await Task.yield()
            }
            return await TerminalGitStatusSummary.read(in: repository, timeout: 30)
        }
        task.cancel()

        #expect(await task.value == nil)
    }

    // MARK: - Reading the untracked files

    @Test
    func theTotalByteLimitSkipsAFileTooLargeForWhatRemains() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["1.txt", "2.txt", "3.txt", "4.txt"]
        try write("1\n2\n", to: root.appendingPathComponent("1.txt")) // 4 bytes, 2 lines
        try write("3\n4\n", to: root.appendingPathComponent("2.txt")) // 4 bytes, 2 lines
        try write("5\n6\n", to: root.appendingPathComponent("3.txt")) // 4 bytes, 2 remain: skipped
        try write("7\n", to: root.appendingPathComponent("4.txt")) // 2 bytes, fits what remains

        let summary = try TerminalGitStatusSummary.untrackedSummary(
            of: names,
            under: root,
            limits: Limits(fileCount: 10, bytesPerFile: 100, totalBytes: 10),
            deadline: farDeadline
        )

        #expect(summary == TerminalGitStatusSummary(changedFileCount: 4, additions: 5, deletions: 0))
    }

    @Test
    func aFileLargerThanTheFileLimitIsNotRead() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("lines.txt")
        try write(String(repeating: "x\n", count: 5), to: url) // 10 bytes

        let within = try TerminalGitStatusSummary.readAddedLines(
            ofUntrackedFileAt: url,
            maximumBytes: 10,
            deadline: farDeadline
        )
        let beyond = try TerminalGitStatusSummary.readAddedLines(
            ofUntrackedFileAt: url,
            maximumBytes: 9,
            deadline: farDeadline
        )

        #expect(within == TerminalGitStatusSummary.UntrackedFileReading(addedLines: 5, bytesRead: 10))
        #expect(beyond == TerminalGitStatusSummary.UntrackedFileReading(addedLines: 0, bytesRead: 0))
    }

    @Test
    func anExpiredDeadlineKeepsTheFilesCountedWithoutReadingThem() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a\nb\n", to: root.appendingPathComponent("a.txt"))
        try write("c\n", to: root.appendingPathComponent("b.txt"))
        let expired = ContinuousClock.now.advanced(by: .seconds(-1))

        let late = try TerminalGitStatusSummary.untrackedSummary(
            of: ["a.txt", "b.txt"],
            under: root,
            limits: .standard,
            deadline: expired
        )
        let inTime = try TerminalGitStatusSummary.untrackedSummary(
            of: ["a.txt", "b.txt"],
            under: root,
            limits: .standard,
            deadline: farDeadline
        )
        let lateFile = try TerminalGitStatusSummary.readAddedLines(
            ofUntrackedFileAt: root.appendingPathComponent("a.txt"),
            maximumBytes: 100,
            deadline: expired
        )

        #expect(late == TerminalGitStatusSummary(changedFileCount: 2, additions: 0, deletions: 0))
        #expect(inTime == TerminalGitStatusSummary(changedFileCount: 2, additions: 3, deletions: 0))
        #expect(lateFile.addedLines == 0)
    }

    @Test
    func anUnreadableRootKeepsTheFilesCountedWithoutLines() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-git-summary-test-\(UUID().uuidString)", isDirectory: true)

        let withoutRoot = try TerminalGitStatusSummary.untrackedSummary(
            of: ["a.txt", "sub/b.txt"],
            under: nil,
            limits: .standard,
            deadline: farDeadline
        )
        let missingRoot = try TerminalGitStatusSummary.untrackedSummary(
            of: ["a.txt", "sub/b.txt"],
            under: missing,
            limits: .standard,
            deadline: farDeadline
        )

        let expected = TerminalGitStatusSummary(changedFileCount: 2, additions: 0, deletions: 0)
        #expect(withoutRoot == expected)
        #expect(missingRoot == expected)
    }

    @Test
    func cancellationStopsTheReadingOfTheUntrackedFiles() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a\n", to: root.appendingPathComponent("a.txt"))
        let deadline = farDeadline

        let task = Task { () -> Bool in
            // Read only once cancelled, so the outcome never depends on timing.
            while !Task.isCancelled {
                await Task.yield()
            }
            do {
                _ = try TerminalGitStatusSummary.untrackedSummary(
                    of: ["a.txt"],
                    under: root,
                    limits: .standard,
                    deadline: deadline
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        task.cancel()

        #expect(await task.value)
    }

    // MARK: - Fixtures

    private var farDeadline: ContinuousClock.Instant {
        ContinuousClock.now.advanced(by: .seconds(3_600))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-git-summary-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    /// A repository with one committed `tracked.txt` of two lines, inside
    /// `root`. The summary runs git with the environment of the test process,
    /// so the configuration that would change what git lists as untracked or
    /// ignores (the user's global `core.excludesFile`, a template with
    /// `info/exclude` or hooks) is overridden in the repository itself, with
    /// files outside the work tree.
    private func makeRepository(in root: URL) async throws -> URL {
        let repository = root.appendingPathComponent("repository", isDirectory: true)
        let excludes = root.appendingPathComponent("excludes")
        let hooks = root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        try write("", to: excludes)

        try await git(["init", "--quiet", "--template="], in: repository)
        try await git(["config", "--local", "core.excludesFile", excludes.path], in: repository)
        try await git(["config", "--local", "core.hooksPath", hooks.path], in: repository)
        try write("first\nsecond\n", to: repository.appendingPathComponent("tracked.txt"))
        try await git(["add", "tracked.txt"], in: repository)
        try await git(
            [
                "-c", "user.name=ZenCODE Tests", "-c", "user.email=tests@example.com",
                "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "initial",
            ],
            in: repository
        )
        return repository
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL) async throws -> String {
        var environment = DeveloperToolEnvironment.processEnvironment()
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        let result = try await AsyncProcessRunner.run(
            executableURL: GitExecutableResolver.executableURL(),
            arguments: ["-C", directory.path] + arguments,
            environment: environment,
            timeout: 60
        )
        try #require(result.exitCode == 0, "git \(arguments.joined(separator: " ")): \(result.stderr)")
        return result.stdout
    }
}
