//
//  LocalApplyPatchCRLFTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import FeatureKit
@testable import LocalToolsSupport

/// `local.applyPatch` with CRLF payloads. Line content is byte-exact: a CRLF
/// patch applies to a CRLF file and keeps it CRLF, while an LF patch does not
/// match a CRLF file (and the reverse). Only structure is CR-tolerant: the
/// `*** Begin Patch` / `*** End Patch` markers, `--- ` / `+++ ` header paths,
/// `\ No newline at end of file`, and blank hunk lines.
///
/// Payloads are built from explicit line arrays joined with `"\r\n"` (never
/// multi-line literals, whose line endings are the source file's). The last
/// element of a joined payload has no `\r`, so unified-diff payloads end with a
/// `\ No newline at end of file` marker, which is skipped, instead of a
/// content line.
@Suite
struct LocalApplyPatchCRLFTests: LocalApplyPatchFixtures {
    private static let noNewlineMarker = "\\ No newline at end of file"

    private func crlf(_ lines: [String]) -> String {
        lines.joined(separator: "\r\n")
    }

    private func lf(_ lines: [String]) -> String {
        lines.joined(separator: "\n")
    }

    private func bytes(_ text: String) -> [UInt8] {
        Array(text.utf8)
    }

    private func entries(in root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: file)
    }

    // MARK: - Unified diff

    @Test func crlfUnifiedDiffAppliesToACrlfFileAndKeepsItCrlf() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("f.txt")
        try write("one\r\ntwo\r\nthree\r\n", to: file)

        try await applyPatch(crlf([
            "--- a/f.txt",
            "+++ b/f.txt",
            "@@ -1,3 +1,4 @@",
            " one",
            "-two",
            "+TWO",
            " three",
            "+four",
            Self.noNewlineMarker
        ]), root: root)

        #expect(try bytes(of: file) == bytes("one\r\nTWO\r\nthree\r\nfour\r\n"))
        #expect(try entries(in: root) == ["f.txt"])
    }

    @Test func blankCrlfContextLineAndNoNewlineMarkerAreRecognized() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("f.txt")
        try write("one\r\n\r\ntwo\r\nthree\r\n", to: file)

        // The empty line of a CRLF file is the bare line `\r` in the patch; the
        // first marker ends in `\r`, the last one (the end of the payload) does not.
        try await applyPatch(crlf([
            "--- a/f.txt",
            "+++ b/f.txt",
            "@@ -1,4 +1,4 @@",
            " one",
            "",
            "-two",
            "+TWO",
            Self.noNewlineMarker,
            " three",
            Self.noNewlineMarker
        ]), root: root)

        #expect(try bytes(of: file) == bytes("one\r\n\r\nTWO\r\nthree\r\n"))
    }

    // MARK: - Begin Patch



    // MARK: - Byte-exact line content

    @Test func lfUnifiedDiffDoesNotMatchACrlfFile() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("f.txt")
        try write("one\r\ntwo\r\n", to: file)

        let failure = try await failureOfApplying(lf([
            "--- a/f.txt",
            "+++ b/f.txt",
            "@@ -1,2 +1,2 @@",
            " one",
            "-two",
            "+TWO"
        ]), root: root)

        #expect(failure?.contains("Patch context mismatch in f.txt at line 1") == true)
        #expect(try bytes(of: file) == bytes("one\r\ntwo\r\n"))
    }
}
