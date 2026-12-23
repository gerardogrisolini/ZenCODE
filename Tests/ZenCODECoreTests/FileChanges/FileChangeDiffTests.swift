//
//  FileChangeDiffTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime

/// The diff of file-change artifacts shared by the terminal and the macOS app:
/// one evidence selection and one line algorithm.
@Suite
struct FileChangeDiffTests {
    private static func artifact(
        status: FileChangeArtifact.Status = .modified,
        oldText: String? = nil,
        newText: String? = nil,
        patch: String? = nil
    ) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: "/w/f.txt",
            displayPath: "f.txt",
            status: status,
            oldText: oldText,
            newText: newText,
            patch: patch
        )
    }

    private static func describe(_ rows: [FileChangeDiffRow]) -> [String] {
        rows.map { row in
            let old = row.oldLineNumber.map(String.init) ?? "_"
            let new = row.newLineNumber.map(String.init) ?? "_"
            return "\(row.kind.rawValue)\(old):\(new) \(row.text)\(row.hasLineTerminator ? "" : " [no newline]")"
        }
    }

    @Test
    func rowsNumberBothSidesAndKeepTheFinalLineBreakSignificant() {
        let strict = FileChangeLineDiff.rows(old: "a\nb\nc", new: "a\nB\nc\n")
        #expect(Self.describe(strict) == [
            " 1:1 a", "-2:_ b", "-3:_ c [no newline]", "+_:2 B", "+_:3 c"
        ])

        // A tool call's payload ignores the final line break.
        let lenient = FileChangeLineDiff.rows(old: "a\nb\nc", new: "a\nB\nc\n", comparesFinalLineBreak: false)
        #expect(Self.describe(lenient) == [" 1:1 a", "-2:_ b", "+_:2 B", " 3:3 c"])

        // A final line break is not a blank line; CRLF and CR are line breaks.
        #expect(FileChangeLineDiff.lines(of: "a\r\nb\rc\n") == ["a", "b", "c"])
        #expect(FileChangeLineDiff.lines(of: "") == [])
    }

    @Test
    func lineLimitAndHunkRangesBoundTheRows() {
        let old = (1...10).map { "line \($0)" }.joined(separator: "\n")
        let new = old.replacingOccurrences(of: "line 1\n", with: "first\n")
            .replacingOccurrences(of: "line 10", with: "last")
        let rows = FileChangeLineDiff.rows(old: old, new: new)
        #expect(FileChangeLineDiff.hunkRanges(of: rows, context: 1) == [0..<3, 9..<12])
        #expect(FileChangeLineDiff.hunkRanges(of: rows, context: 8) == [0..<12])
        #expect(FileChangeLineDiff.hunkRanges(of: FileChangeLineDiff.rows(old: old, new: old), context: 3).isEmpty)

        let limited = FileChangeLineDiff.rows(old: "a\nb\nc\nd", new: "a\nb\nc\nX", lineLimit: 3)
        #expect(limited.count == 3 && limited.allSatisfy { $0.kind == .context })
    }

    @Test
    func evidenceNeedsBothTextsOrAnEstablishedAbsentSideOrAPatch() {
        #expect(FileChangeArtifactDiff.evidence(of: Self.artifact(oldText: "a", newText: "b")) == .texts(old: "a", new: "b"))
        #expect(FileChangeArtifactDiff.evidence(of: Self.artifact(status: .added, newText: "b")) == .texts(old: "", new: "b"))
        #expect(FileChangeArtifactDiff.evidence(of: Self.artifact(status: .deleted, oldText: "a")) == .texts(old: "a", new: ""))
        // Missing text is not an empty file: a modification falls back to its patch.
        #expect(FileChangeArtifactDiff.evidence(of: Self.artifact(newText: "b", patch: "@@ -1 +1 @@\n-a\n+b\n"))
            == .patch("@@ -1 +1 @@\n-a\n+b\n"))
        #expect(FileChangeArtifactDiff.evidence(of: Self.artifact(newText: "b", patch: " \n")) == nil)
        #expect(FileChangeArtifactDiff.evidence(of: Self.artifact()) == nil)
    }

    @Test
    func unifiedDiffIsBuiltFromTheStructuredRows() {
        let edit = Self.artifact(oldText: "a\nb\nc", newText: "a\nb\nc\n")
        #expect(FileChangeArtifactDiff.unifiedDiff(for: edit, scope: .fullFile)
            == " a\n b\n-c\n\\ No newline at end of file\n+c".withHunk("-1,3 +1,3"))
        #expect(FileChangeArtifactDiff.unifiedDiff(for: edit, scope: .changedLines(contextLines: 1))
            == " b\n-c\n\\ No newline at end of file\n+c".withHunk("-2,2 +2,2"))

        let added = Self.artifact(status: .added, newText: "x\ny")
        #expect(FileChangeArtifactDiff.unifiedDiff(for: added, scope: .fullFile)
            == "+x\n+y\n\\ No newline at end of file".withHunk("-0,0 +1,2"))

        // Only the changed lines with their context; an unchanged file has no diff.
        let old = (1...10).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let distant = Self.artifact(oldText: old, newText: old.replacingOccurrences(of: "line 5\n", with: "five\n"))
        #expect(FileChangeArtifactDiff.unifiedDiff(for: distant, scope: .changedLines(contextLines: 1))
            == " line 4\n-line 5\n+five\n line 6".withHunk("-4,3 +4,3"))
        #expect(FileChangeArtifactDiff.unifiedDiff(
            for: Self.artifact(oldText: old, newText: old), scope: .changedLines(contextLines: 3)
        ) == nil)

        // A captured patch is presented trimmed.
        let patched = Self.artifact(patch: "\n@@ -1 +1 @@\n-a\n+b\n\n")
        #expect(FileChangeArtifactDiff.unifiedDiff(for: patched, scope: .fullFile) == "@@ -1 +1 @@\n-a\n+b")
    }

    @Test(arguments: [
        ("a\nb\nc\nd\ne\nf\ng\nh\ni\nj\n", "a\nB\nc\nd\ne\nf\ng\nh\ni\nnew\nj\n"),
        // Removals and insertions at the start and at the end.
        ("a\nb\nc\nd\ne\nf\ng\nh\n", "b\nc\nd\ne\nf\ng\n"),
        ("b\nc\nd\ne\nf\ng\n", "a\nb\nc\nd\ne\nf\ng\nh\n"),
        // The final line break: added, removed, missing on both sides.
        ("a\nb", "a\nb\n"),
        ("a\nb\n", "a\nb"),
        ("a\nb", "A\nb"),
        // Source that looks like a file header, and an emptied file.
        ("-- note\nx\n", "++ note\nx\n"),
        ("a\n", ""),
    ])
    func readingTheWholeFileTakesTheCapturedPatchBack(old: String, new: String) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("f.txt")
        try Data(old.utf8).write(to: file)
        let tracker = TurnFileChangeTracker(baseDirectoryURL: directory)
        await tracker.captureBaselineIfNeeded(for: ToolRequest(name: "local.edit", arguments: ["path": .string("f.txt")]))
        try Data(new.utf8).write(to: file)
        let summary = try #require(await tracker.makeSummary())
        let artifact = try #require(FileChangeArtifactMapper.artifacts(from: summary, workingDirectory: directory).first)
        #expect(artifact.newText == nil)

        let complete = try #require(FileChangeArtifactDiff.readingWholeFile(of: artifact))
        #expect(complete.oldText == old)
        #expect(complete.newText == new)

        // A file that changed since is read as it is now; a missing one is not read.
        try Data("other\n".utf8).write(to: file)
        #expect(FileChangeArtifactDiff.readingWholeFile(of: artifact)?.newText == "other\n")
        try FileManager.default.removeItem(at: file)
        #expect(FileChangeArtifactDiff.readingWholeFile(of: artifact) == nil)
    }

    @Test
    func theWholeFileIsOfferedOnlyWhenItRevealsMoreThanTheChangedLines() {
        let old = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let edited = old.replacingOccurrences(of: "line 10\n", with: "ten\n")

        // Lines outside the hunk of the change are left out of the changed lines.
        #expect(FileChangeArtifactDiff.canShowWholeFile(Self.artifact(oldText: old, newText: edited)))
        // A wider context swallows them, and a short file has none to reveal.
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(oldText: old, newText: edited), contextLines: 20))
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(oldText: "a\nb\nc\n", newText: "a\nB\nc\n")))

        // An added or a deleted file is all changed lines.
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(status: .added, newText: old)))
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(status: .deleted, oldText: old)))
        // Nothing changed: there is no diff to widen.
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(oldText: old, newText: old)))

        // A captured patch holds no unchanged lines, and a modification without
        // its complete texts has only that.
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(patch: "@@ -1 +1 @@\n-a\n+b\n")))
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(newText: edited, patch: "@@ -1 +1 @@\n-a\n+b\n")))
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact()))

        let binary = FileChangeArtifact(
            absolutePath: "/w/f.bin",
            displayPath: "f.bin",
            status: .modified,
            isBinary: true,
            oldText: old,
            newText: edited
        )
        #expect(!FileChangeArtifactDiff.canShowWholeFile(binary))

        // The line limit of a presentation that cuts the texts decides on what it shows:
        // cut after line 5, the change at line 2 and its context cover the 6 rows left.
        let early = old.replacingOccurrences(of: "line 2\n", with: "two\n")
        #expect(FileChangeArtifactDiff.canShowWholeFile(Self.artifact(oldText: old, newText: early)))
        #expect(!FileChangeArtifactDiff.canShowWholeFile(Self.artifact(oldText: old, newText: early), lineLimit: 5))
        #expect(FileChangeArtifactDiff.canShowWholeFile(Self.artifact(oldText: old, newText: early), lineLimit: 6))
    }
}

private extension String {
    /// The lines of a hunk behind its `@@` header.
    func withHunk(_ ranges: String) -> String {
        "@@ \(ranges) @@\n" + self
    }
}
