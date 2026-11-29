//
//  FileChangeArtifactDiffTests.swift
//  ZenCODE
//
//  The neutral unified diff and Markdown code block that the terminal's
//  artifacts and the ACP `/changes diff` share.
//

import Foundation
@testable import ZenCODECore
import Testing
import ToolCore

@Suite("File change artifact diff")
struct FileChangeArtifactDiffTests {
    private func artifact(
        status: FileChangeArtifact.Status = .modified,
        old: String? = nil,
        new: String? = nil,
        patch: String? = nil
    ) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: "/work/File.swift",
            displayPath: "File.swift",
            status: status,
            oldText: old,
            newText: new,
            patch: patch
        )
    }

    @Test
    func onlyAnAddedOrDeletedStatusEstablishesTheAbsentSide() {
        #expect(FileChangeArtifactDiff.unifiedDiff(
            for: artifact(status: .added, new: "x\n"), scope: .fullFile
        ) == "@@ -0,0 +1,1 @@\n+x")
        #expect(FileChangeArtifactDiff.unifiedDiff(
            for: artifact(status: .deleted, old: "x\n"), scope: .fullFile
        ) == "@@ -1,1 +0,0 @@\n-x")
        // A modification with one side only is not a file against an empty one.
        #expect(FileChangeArtifactDiff.unifiedDiff(
            for: artifact(status: .modified, old: "x\n"), scope: .fullFile
        ) == nil)
        // Nothing changed: nothing to show.
        #expect(FileChangeArtifactDiff.unifiedDiff(
            for: artifact(old: "same\n", new: "same\n"), scope: .fullFile
        ) == nil)
    }

    @Test
    func aCapturedPatchStaysAuthoritativeWithoutCompleteSnapshots() {
        let patch = "diff --git a/File.swift b/File.swift\n--- a/File.swift\n+++ b/File.swift\n@@ -1 +1 @@\n-a\n+b\n"
        // The patch is returned as the artifacts carry it, without the blank
        // edges the presentation never showed.
        #expect(FileChangeArtifactDiff.unifiedDiff(
            for: artifact(old: "a\n", patch: patch), scope: .fullFile
        ) == patch.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(FileChangeArtifactDiff.unifiedDiff(
            for: artifact(patch: "  \n"), scope: .fullFile
        ) == nil)
    }
}
