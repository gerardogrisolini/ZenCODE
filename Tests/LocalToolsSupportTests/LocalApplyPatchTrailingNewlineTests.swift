//
//  LocalApplyPatchTrailingNewlineTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import FeatureKit
@testable import LocalToolsSupport

/// Unified-diff payloads that end with a line feed, as `git diff` output does.
/// That final line feed terminates the last patch line: it is not an empty
/// context line, so it must not be matched against the file. A bare empty line
/// before it is still an empty context line and is still validated.
///
/// Payloads are built by concatenation so their final line feed is explicit
/// (multi-line literals do not end with one).
@Suite
struct LocalApplyPatchTrailingNewlineTests: LocalApplyPatchFixtures {
    private func write(_ text: String, to file: URL) throws {
        try Data(text.utf8).write(to: file)
    }





    @Test func bareEmptyContextLineBeforeTheFinalLineFeedIsStillValidated() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let matching = root.appendingPathComponent("matching.txt")
        let mismatching = root.appendingPathComponent("mismatching.txt")
        try write("one\ntwo\n\nthree\n", to: matching)
        try write("one\ntwo\nthree\n", to: mismatching)

        // The bare empty line is the empty third line of the file, written
        // without its leading space; the final line feed terminates it.
        func patch(_ path: String) -> String {
            "--- a/\(path)\n+++ b/\(path)\n@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n\n"
        }

        try await applyPatch(patch("matching.txt"), root: root)
        #expect(try String(contentsOf: matching, encoding: .utf8) == "one\nTWO\n\nthree\n")

        let failure = try await failureOfApplying(patch("mismatching.txt"), root: root)
        #expect(failure?.contains("Patch context mismatch in mismatching.txt at line 3") == true)
        #expect(try String(contentsOf: mismatching, encoding: .utf8) == "one\ntwo\nthree\n")
    }
}
