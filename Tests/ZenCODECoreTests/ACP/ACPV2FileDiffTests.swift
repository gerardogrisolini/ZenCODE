//
//  ACPV2FileDiffTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The `git_patch` of an ACP v2 diff, checked with Git itself: every patch is
//  applied to the old file and must give the new one byte for byte.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

@Suite
struct ACPV2FileDiffTests {
    /// One file change: `nil` is the missing side of an added or deleted file.
    struct Change: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var fileName = "file.txt"
        let old: String?
        let new: String?

        var status: FileChangeArtifact.Status {
            old == nil ? .added : new == nil ? .deleted : .modified
        }
    }

    private static let unusualName = "sp ace/caffè \"quoted\" \\ 日本.txt"

    private static let changes: [Change] = [
        Change(
            testDescription: "two hunks",
            old: "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n14\n",
            new: "1\ntwo\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n14\n15\n"
        ),
        Change(testDescription: "added", old: nil, new: "x\ny\n"),
        Change(testDescription: "deleted", old: "x\ny\n", new: nil),
        Change(testDescription: "added empty", old: nil, new: ""),
        Change(testDescription: "deleted empty", old: "", new: nil),
        Change(testDescription: "filled", old: "", new: "a\n"),
        Change(testDescription: "emptied", old: "a\n", new: ""),
        Change(testDescription: "added without final newline", old: nil, new: "x\ny"),
        Change(testDescription: "gains the final newline", old: "x", new: "x\n"),
        Change(testDescription: "loses the final newline", old: "a\nb\n", new: "a\nb"),
        Change(testDescription: "changed without final newline", old: "a\nb", new: "a\nc"),
        Change(testDescription: "unchanged line without final newline", old: "a\nz", new: "b\nz"),
        Change(testDescription: "deleted without final newline", old: "a", new: nil),
        Change(testDescription: "CRLF", old: "a\r\nb\r\n", new: "a\r\nc\r\n"),
        // Equal as Swift strings, different bytes on disk.
        Change(testDescription: "normalization only", old: "caf\u{E9}\nx\n", new: "cafe\u{301}\nx\n"),
        Change(testDescription: "lines that look like headers", old: "-- a\n++ b\n@@ c\n", new: "@@ c\n-- d\n"),
        Change(testDescription: "unusual path modified", fileName: unusualName, old: "a\n", new: "b\n"),
        Change(testDescription: "unusual path added", fileName: unusualName, old: nil, new: "b\n"),
        Change(testDescription: "unusual path deleted", fileName: unusualName, old: "a\n", new: nil),
        Change(testDescription: "unusual path added empty", fileName: unusualName, old: nil, new: ""),
        Change(testDescription: "path with a space only", fileName: "a b.txt", old: "a\n", new: "b\n")
    ]

    @Test(arguments: changes)
    func gitAppliesTheGeneratedPatch(_ change: Change) async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(change.fileName)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if let old = change.old {
            try Data(old.utf8).write(to: file)
        }

        let patch = try #require(ACPV2FileDiff.gitPatch(for: FileChangeArtifact(
            absolutePath: file.path, displayPath: change.fileName, status: change.status,
            oldText: change.old, newText: change.new
        )))
        try await Self.apply(patch, in: directory)

        if let new = change.new {
            #expect(try Data(contentsOf: file) == Data(new.utf8))
        } else {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    /// The captured patch of a large file holds hunks only, in the format
    /// `LocalCompactDiff` writes.
    @Test
    func gitAppliesACompactPatchUnderTheFileHeaders() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("large file.txt")
        let old = (1...30).map(String.init).joined(separator: "\n")
        try Data(old.utf8).write(to: file)
        let hunks = """
        @@ -1,5 +1,4 @@
         1
        -2
         3
         4
         5
        @@ -27,4 +26,5 @@
         27
         28
         29
        -30
        \\ No newline at end of file
        +thirty
        +31
        \\ No newline at end of file

        """

        let patch = try #require(ACPV2FileDiff.gitPatch(for: FileChangeArtifact(
            absolutePath: file.path, displayPath: "large file.txt", status: .modified, patch: hunks
        )))
        #expect(patch.hasSuffix(hunks))
        try await Self.apply(patch, in: directory)

        let new = (["1"] + (3...29).map(String.init) + ["thirty", "31"]).joined(separator: "\n")
        #expect(try Data(contentsOf: file) == Data(new.utf8))
    }

    /// Hunks as `LocalCompactDiff` writes them, with the file they change.
    @Test(arguments: [
        ("a\r\nb\r\nc\r\n", "@@ -1,3 +1,4 @@\n a\r\n-b\r\n+B\r\n c\r\n+d\r\n", "a\r\nB\r\nc\r\nd\r\n"),
        ("a\nb\n", "@@ -1,2 +1,3 @@\n+z\n a\n b\n", "z\na\nb\n"),
        ("a\nb\n", "@@ -1,2 +0,0 @@\n-a\n-b\n", ""),
        ("", "@@ -0,0 +1,2 @@\n+a\n+b\n\\ No newline at end of file\n", "a\nb")
    ])
    func gitAppliesTheHunksOfACompactDiff(old: String, hunks: String, new: String) async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("file.txt")
        try Data(old.utf8).write(to: file)

        let patch = try #require(ACPV2FileDiff.gitPatch(for: FileChangeArtifact(
            absolutePath: file.path, displayPath: "file.txt", status: .modified, patch: hunks
        )))
        try await Self.apply(patch, in: directory)

        #expect(try Data(contentsOf: file) == Data(new.utf8))
    }

    @Test(arguments: [
        "",
        // File headers of its own, with relative names.
        "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1 +1 @@\n-a\n+b\n",
        // Fewer lines than the header counts.
        "@@ -1,3 +1,3 @@\n a\n-b\n+c\n",
        // More lines than the header counts.
        "@@ -1,1 +1,1 @@\n-a\n+b\n+c\n",
        // A second hunk whose new line does not follow from the first one.
        "@@ -1,1 +1,2 @@\n-a\n+b\n+c\n@@ -9,1 +9,1 @@\n-d\n+e\n",
        // Overlapping hunks.
        "@@ -5,1 +5,1 @@\n-a\n+b\n@@ -2,1 +2,1 @@\n-d\n+e\n",
        // A cut patch.
        "@@ -1,1 +1,1 @@\n-a\n+b"
    ])
    func anUnreliableCapturedPatchIsOmitted(_ captured: String) throws {
        let artifact = FileChangeArtifact(
            absolutePath: "/w/f", displayPath: "f", status: .modified, patch: captured
        )

        let content = try #require(ACPV2FileDiff.content(for: artifact))

        #expect(ACPV2FileDiff.gitPatch(for: artifact) == nil)
        #expect(content["patch"] == nil)
        #expect((content["changes"] as? [[String: Any]])?.first?["operation"] as? String == "modify")
    }

    @Test
    func aBinaryOrUnchangedFileHasChangesAndNoPatch() throws {
        let binary = try #require(ACPV2FileDiff.content(for: FileChangeArtifact(
            absolutePath: "/w/f", displayPath: "f", status: .added, isBinary: true
        )))
        let unchanged = try #require(ACPV2FileDiff.content(for: FileChangeArtifact(
            absolutePath: "/w/f", displayPath: "f", status: .modified, oldText: "a\n", newText: "a\n"
        )))

        #expect(binary["patch"] == nil)
        #expect((binary["changes"] as? [[String: Any]])?.first?["fileType"] as? String == "binary")
        #expect(unchanged["patch"] == nil)
    }

    @Test
    func anUnknownOrExplainedChangeStaysText() {
        #expect(ACPV2FileDiff.content(for: FileChangeArtifact(
            absolutePath: "/w/f", displayPath: "f", status: .unknown
        )) == nil)
        #expect(ACPV2FileDiff.content(for: FileChangeArtifact(
            absolutePath: "/w/f", displayPath: "f", status: .modified,
            patch: "@@ -1 +1 @@\n-a\n+b\n", explanation: "Diff truncated."
        )) == nil)
    }

    @Test
    func pathsAreQuotedAsGitQuotesThem() {
        #expect(ACPV2FileDiff.quotedPath("/w/a b.txt") == "/w/a b.txt")
        #expect(ACPV2FileDiff.quotedPath("/w/caffè.txt") == #""/w/caff\303\250.txt""#)
        #expect(ACPV2FileDiff.quotedPath("/w/\"a\"\\b\t\u{7F}\u{1}") == #""/w/\"a\"\\b\t\177\001""#)
    }

    /// A directory without symbolic links in its path, which `git apply`
    /// refuses to write through.
    private static func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-acp-v2-diff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let resolved = try #require(realpath(directory.path, nil))
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    /// Applies `patch`, whose paths are absolute: nothing to strip (`-p0`),
    /// and no working tree around them (`--unsafe-paths`).
    private static func apply(_ patch: String, in directory: URL) async throws {
        let patchFile = directory.appendingPathComponent("\(UUID().uuidString).patch")
        try Data(patch.utf8).write(to: patchFile)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "apply", "-p0", "--unsafe-paths", patchFile.path]
        process.currentDirectoryURL = directory
        process.environment = [
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
            "HOME": directory.path,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CEILING_DIRECTORIES": directory.deletingLastPathComponent().path
        ]
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 0, "\(message)\n\(patch)")
    }
}
