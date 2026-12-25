//
//  ACPV2FileDiff.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The ACP v2 `diff` content of one file change: `changes`, which names the
/// absolute path and the operation, and a `git_patch` when one is reliable.
///
/// The patch is Git's `--patch` text with absolute paths and no `a/` or `b/`
/// prefix. It is written from the complete texts, byte for byte, or from the
/// captured compact patch, which holds hunks only. In every other case it is
/// omitted and `changes` alone describes the file.
enum ACPV2FileDiff {
    /// The `diff` content of `artifact`; `nil` when the change stays text: an
    /// unknown state, or evidence that only explains why there is no diff.
    static func content(for artifact: FileChangeArtifact) -> [String: Any]? {
        guard artifact.explanation == nil, let operation = operation(of: artifact.status) else {
            return nil
        }
        let change: [String: Any] = [
            "operation": operation,
            "path": artifact.absolutePath,
            "fileType": artifact.isBinary ? "binary" : "text"
        ]
        var content: [String: Any] = ["type": "diff", "changes": [change]]
        if let patch = gitPatch(for: artifact) {
            content["patch"] = ["format": "git_patch", "text": patch]
        }
        return content
    }

    /// The `git_patch` of `artifact`; `nil` for a binary file, and whenever
    /// the evidence does not establish a patch `git apply` accepts.
    static func gitPatch(for artifact: FileChangeArtifact) -> String? {
        guard !artifact.isBinary, artifact.explanation == nil,
              artifact.absolutePath.hasPrefix("/") else {
            return nil
        }
        let hunks: String
        switch (artifact.status, artifact.oldText, artifact.newText) {
        case let (.added, _, new?):
            hunks = self.hunks(old: "", new: new)
        case let (.deleted, old?, _):
            hunks = self.hunks(old: old, new: "")
        case let (.modified, old?, new?):
            hunks = self.hunks(old: old, new: new)
            guard !hunks.isEmpty else { return nil }
        case (.modified, _, _):
            guard let captured = artifact.patch, isHunkText(captured) else { return nil }
            hunks = captured
        default:
            return nil
        }
        return fileHeader(path: artifact.absolutePath, status: artifact.status) + hunks
    }

    /// `path` as Git writes it with `core.quotePath`: unchanged, or quoted
    /// with C escapes when it holds a quote, a backslash, a control character,
    /// or a non-ASCII byte.
    static func quotedPath(_ path: String) -> String {
        var quoted = ""
        var needsQuotes = false
        for byte in path.utf8 {
            let escape: String? = switch byte {
            case 0x07: "\\a"
            case 0x08: "\\b"
            case 0x09: "\\t"
            case 0x0A: "\\n"
            case 0x0B: "\\v"
            case 0x0C: "\\f"
            case 0x0D: "\\r"
            case 0x22: "\\\""
            case 0x5C: "\\\\"
            case 0x20...0x7E: nil
            default: octalEscape(byte)
            }
            if let escape {
                needsQuotes = true
                quoted += escape
            } else {
                quoted.unicodeScalars.append(Unicode.Scalar(byte))
            }
        }
        return needsQuotes ? "\"\(quoted)\"" : path
    }

    private static func octalEscape(_ byte: UInt8) -> String {
        let digits = String(byte, radix: 8)
        return "\\" + String(repeating: "0", count: max(0, 3 - digits.count)) + digits
    }

    private static func operation(of status: FileChangeArtifact.Status) -> String? {
        switch status {
        case .added: "add"
        case .modified: "modify"
        case .deleted: "delete"
        case .unknown: nil
        }
    }

    /// The lines before the hunks. `git apply` reads an added or deleted file
    /// only from its mode line, whose real value the evidence does not keep.
    /// The `---` and `+++` lines are written for an empty file too: the
    /// `diff --git` line alone does not name an absolute path for `git apply`.
    private static func fileHeader(path: String, status: FileChangeArtifact.Status) -> String {
        let quoted = quotedPath(path)
        // Git ends the name with a tab when it holds a space.
        let name = quoted.contains(" ") ? quoted + "\t" : quoted
        var lines = ["diff --git \(quoted) \(quoted)"]
        if status == .added { lines.append("new file mode 100644") }
        if status == .deleted { lines.append("deleted file mode 100644") }
        lines.append("--- \(status == .added ? "/dev/null" : name)")
        lines.append("+++ \(status == .deleted ? "/dev/null" : name)")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The hunks that turn `old` into `new`, empty when they are the same
    /// bytes. Only a line feed ends a line, so a carriage return stays part of
    /// its line and the patch applies to CRLF files too.
    private static func hunks(old: String, new: String) -> String {
        let oldLines = lines(of: old)
        let newLines = lines(of: new)
        // The line diff compares strings, which treats different encodings of
        // one character as equal: it compares a token per distinct line.
        var tokens: [ArraySlice<UInt8>: String] = [:]
        func token(_ line: ArraySlice<UInt8>) -> String {
            if let token = tokens[line] { return token }
            let token = String(tokens.count)
            tokens[line] = token
            return token
        }
        let rows = FileChangeLineDiff.rows(
            oldLines: oldLines.map(token), newLines: newLines.map(token)
        )

        var output: [UInt8] = []
        for hunk in FileChangeLineDiff.hunkRanges(of: rows, context: FileChangeArtifactDiff.defaultContextLines) {
            let slice = rows[hunk]
            let oldCount = slice.count { $0.oldLineNumber != nil }
            let newCount = slice.count { $0.newLineNumber != nil }
            // A side without lines in the hunk is anchored to the line before
            // it, 0 at the start of the file.
            let oldStart = slice.lazy.compactMap(\.oldLineNumber).first
                ?? rows[..<hunk.lowerBound].reversed().lazy.compactMap(\.oldLineNumber).first ?? 0
            let newStart = slice.lazy.compactMap(\.newLineNumber).first
                ?? rows[..<hunk.lowerBound].reversed().lazy.compactMap(\.newLineNumber).first ?? 0
            output += Array("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n".utf8)
            for row in slice {
                let line: ArraySlice<UInt8>
                if let number = row.oldLineNumber {
                    line = oldLines[number - 1]
                } else if let number = row.newLineNumber {
                    line = newLines[number - 1]
                } else {
                    continue
                }
                output += Array(row.kind.rawValue.utf8)
                output += line
                if line.last != 0x0A {
                    output += Array("\n\(FileChangePresentationText.noNewlineAtEndOfFile)\n".utf8)
                }
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// The lines of `text` with their line feeds.
    private static func lines(of text: String) -> [ArraySlice<UInt8>] {
        let bytes = Array(text.utf8)
        var lines: [ArraySlice<UInt8>] = []
        var start = bytes.startIndex
        for index in bytes.indices where bytes[index] == 0x0A {
            lines.append(bytes[start...index])
            start = index + 1
        }
        if start < bytes.endIndex { lines.append(bytes[start...]) }
        return lines
    }

    /// Whether `patch` is complete unified-diff hunks and nothing else, with
    /// line numbers and counts that agree with each other: the shape of a
    /// captured compact patch (`OperationFileChange.CompactDiff`). A patch
    /// with file headers of its own, or a cut one, is not.
    private static func isHunkText(_ patch: String) -> Bool {
        let bytes = Array(patch.utf8)
        guard bytes.last == 0x0A else { return false }
        var oldLeft = 0
        var newLeft = 0
        /// The first old line a following hunk may start at.
        var oldNext = 1
        /// How many lines the hunks so far added to the file.
        var delta = 0
        var hunkCount = 0
        var followsBodyLine = false
        for line in bytes.dropLast().split(separator: 0x0A, omittingEmptySubsequences: false) {
            switch line.first {
            case UInt8(ascii: " ") where oldLeft > 0 && newLeft > 0:
                oldLeft -= 1
                newLeft -= 1
                followsBodyLine = true
            case UInt8(ascii: "-") where oldLeft > 0:
                oldLeft -= 1
                followsBodyLine = true
            case UInt8(ascii: "+") where newLeft > 0:
                newLeft -= 1
                followsBodyLine = true
            case UInt8(ascii: "\\") where followsBodyLine:
                followsBodyLine = false
            case UInt8(ascii: "@") where oldLeft == 0 && newLeft == 0:
                guard let header = hunkHeader(line) else { return false }
                // An empty side names the line before the change.
                let oldFirst = header.old.count == 0 ? header.old.start + 1 : header.old.start
                let newFirst = header.new.count == 0 ? header.new.start + 1 : header.new.start
                guard oldFirst >= oldNext, newFirst - oldFirst == delta else { return false }
                oldNext = oldFirst + header.old.count
                delta += header.new.count - header.old.count
                oldLeft = header.old.count
                newLeft = header.new.count
                followsBodyLine = false
                hunkCount += 1
            default:
                return false
            }
        }
        return hunkCount > 0 && oldLeft == 0 && newLeft == 0
    }

    private typealias HunkSide = (start: Int, count: Int)

    /// The two sides of a `@@ -a[,b] +c[,d] @@` line.
    private static func hunkHeader(_ line: ArraySlice<UInt8>) -> (old: HunkSide, new: HunkSide)? {
        let fields = String(decoding: line, as: UTF8.self).split(separator: " ")
        guard fields.count >= 4, fields[0] == "@@", fields[3] == "@@",
              let old = hunkSide(fields[1], marker: "-"),
              let new = hunkSide(fields[2], marker: "+") else {
            return nil
        }
        return (old, new)
    }

    private static func hunkSide(_ field: Substring, marker: Character) -> HunkSide? {
        guard field.first == marker else { return nil }
        let numbers = field.dropFirst()
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { Int($0) }
        guard (1...2).contains(numbers.count), let start = numbers[0], start >= 0 else { return nil }
        guard numbers.count == 2 else { return (start, 1) }
        guard let count = numbers[1], count >= 0 else { return nil }
        return (start, count)
    }
}
