//
//  AutomaticGitReadTests.swift
//  ZenCODECoreTests (file changes)
//
//  The git reads ZenCODE makes by itself run outside the sandbox: they must not
//  run a program chosen by the configuration of the repository.
//

import FeatureKit
import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct AutomaticGitReadTests {
    @Test
    func theAutomaticReadsRunNoProgramOfTheRepository() async throws {
        let fixture = try MemoryWorkStateGitFixture.temporary()
        defer { fixture.remove() }
        // Programs and markers stay outside the work tree.
        let repository = MemoryWorkStateGitFixture(directory: fixture.directory.appendingPathComponent("repo"))
        let markers = fixture.directory.appendingPathComponent("markers")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repository.directory, withIntermediateDirectories: true)

        func program(_ name: String, at path: String, then body: String) throws -> String {
            try fixture.write(path, "#!/bin/sh\n: > '\(markers.appendingPathComponent(name).path)'\n\(body)\n")
            let url = fixture.directory.appendingPathComponent(path)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url.path
        }
        func takeMarkers() throws -> Set<String> {
            let names = try FileManager.default.contentsOfDirectory(atPath: markers.path)
            for name in names {
                try FileManager.default.removeItem(at: markers.appendingPathComponent(name))
            }
            return Set(names)
        }
        // A new modification date makes git read the file again.
        func touch(_ path: String, secondsAgo: TimeInterval) throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -secondsAgo)],
                ofItemAtPath: repository.directory.appendingPathComponent(path).path
            )
        }

        try await repository.initialize()
        let filter = try program("clean", at: "programs/clean", then: "exec sed 's/raw/clean/'")
        try await repository.git(["config", "filter.redact.clean", filter])
        // `before` and `after` are the two files of the tracker's comparison.
        try repository.write(
            ".git/info/attributes",
            "filtered.txt filter=redact\nbefore filter=redact\nafter filter=redact\n"
        )
        for (path, text) in [("src/plain.txt", "one\n"), ("src/filtered.txt", "raw\n"), ("src/kept.txt", "one\n")] {
            try repository.write(path, text)
            try touch(path, secondsAgo: 3_600)
        }
        try await repository.commitAll("base", at: "2026-10-29T10:00:00+0100")
        try await repository.git(["config", "core.fsmonitor", try program("fsmonitor", at: "programs/fsmonitor", then: "exit 1")])
        try await repository.git(["config", "diff.external", try program("external", at: "programs/external", then: "exit 0")])
        _ = try program("hook", at: "repo/.git/hooks/post-index-change", then: "exit 0")
        _ = try takeMarkers()

        // Without protection git runs every one of them.
        try touch("src/plain.txt", secondsAgo: 1_800)
        try touch("src/filtered.txt", secondsAgo: 1_800)
        try await repository.git(["status", "--porcelain"])
        try fixture.write("pair/before", "a\n")
        try fixture.write("pair/after", "b\n")
        // Exits with 1 for the difference, which the fixture reports as a failure.
        _ = try? await repository.git(["diff", "--no-index", "--", "../pair/before", "../pair/after"])
        #expect(try takeMarkers() == ["clean", "external", "fsmonitor", "hook"])

        // The turn's file changes: a shell changes a plain file and only
        // touches one covered by the filter, which is not listed.
        let tracker = TurnFileChangeTracker(baseDirectoryURL: repository.directory)
        await tracker.prepareInitialWorktreeBaselineIfNeeded()
        try repository.write("src/plain.txt", "one\ntwo\n")
        try touch("src/filtered.txt", secondsAgo: 900)
        let summary = try #require(await tracker.makeSummary())
        #expect(summary.entries.map(\.path) == ["src/plain.txt"])
        #expect(summary.entries.map(\.additions) == [1])
        #expect(summary.entries.map(\.deletions) == [0])
        #expect(try takeMarkers().isEmpty)

        // The tracker compares two files in the current directory: here, this one.
        var git: FeatureReadOnlyGit? = try await tracker.readOnlyGit(in: repository.directory)
        let diff = await tracker.platformDiff(
            before: Data("raw\n".utf8),
            after: Data("raw\nmore\n".utf8),
            displayPath: "f.txt",
            existedBefore: true,
            existsNow: true,
            git: &git
        )
        #expect(diff.stats?.additions == 1)
        #expect(diff.patch?.contains(" raw\n+more") == true)
        #expect(try takeMarkers().isEmpty)

        // The status bar: without its filter the touched file counts as changed.
        try touch("src/filtered.txt", secondsAgo: 600)
        try repository.write("src/new.txt", "new\n")
        let status = await TerminalGitStatusSummary.read(in: repository.directory)
        #expect(status == TerminalGitStatusSummary(changedFileCount: 3, additions: 3, deletions: 1))
        #expect(try takeMarkers().isEmpty)

        // The note of a memory entry whose cited file was committed after it.
        try touch("src/kept.txt", secondsAgo: 300)
        var memoryGit: FeatureReadOnlyGit?
        var notes: [String?] = []
        for path in ["src/kept.txt", "src/filtered.txt"] {
            notes.append(await MemoryWorkState.note(
                forText: "Not committed yet: `\(path)`.",
                lastModified: Date(timeIntervalSince1970: 1_700_000_000),
                workspaceRoot: repository.directory,
                deadline: ContinuousClock.now.advanced(by: .seconds(30)),
                git: &memoryGit
            ))
        }
        #expect(notes[0]?.contains("2026-10-29") == true)
        #expect(notes[1] == nil)
        #expect(try takeMarkers().isEmpty)
    }
}
