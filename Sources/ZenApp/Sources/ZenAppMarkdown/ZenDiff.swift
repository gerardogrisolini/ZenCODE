//
//  ZenDiff.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Unified-diff line classification for code blocks, on the classifier the
//  terminal renderer shares (`UnifiedDiffClassifier`).
//

import Foundation
import ZenCODECore

/// The role of one line of a unified diff.
public typealias ZenDiffLineKind = UnifiedDiffLineKind

/// One classified diff line.
public struct ZenDiffLine: Equatable, Sendable {
    /// The line role.
    public var kind: ZenDiffLineKind
    /// The line text, without its newline.
    public var text: String

    /// Creates a classified line.
    public init(kind: ZenDiffLineKind, text: String) {
        self.kind = kind
        self.text = text
    }

    /// The change marker and the source after it, of an addition, a removal,
    /// or a context line that starts with a space; `nil` for any other line.
    var parts: (marker: String, source: String)? {
        switch kind {
        case .addition, .removal:
            break
        case .context:
            guard text.hasPrefix(" ") else { return nil }
        case .hunk, .header, .plain:
            return nil
        }
        // The marker is one ASCII scalar: a combining scalar after it stays
        // with the source.
        guard let marker = text.unicodeScalars.first else { return nil }
        return (String(marker), String(text.unicodeScalars.dropFirst()))
    }
}

/// Unified-diff detection and classification.
public enum ZenDiff {
    /// Whether a fence language marks a diff: `diff`, `patch`, `diff-<language>`,
    /// or an artifact diff (see ``CodeLanguage/isDiff(_:)``).
    public static func isDiffLanguage(_ language: String?) -> Bool {
        CodeLanguage.isDiff(language)
    }

    /// Whether `code` is a unified diff even without a `diff` fence: it has a
    /// `diff --git` line, a well-formed `@@ -a,b +c,d @@` hunk header, or a
    /// `--- ` file header immediately followed by `+++ `.
    public static func looksLikeUnifiedDiff(_ code: String) -> Bool {
        var previousWasOldFileHeader = false
        for line in lines(of: code) {
            if line.hasPrefix("diff --git ") {
                return true
            }
            if line.hasPrefix("@@ "), UnifiedDiffClassifier.isHunkHeader(line) {
                return true
            }
            if previousWasOldFileHeader, line.hasPrefix("+++ ") {
                return true
            }
            previousWasOldFileHeader = line.hasPrefix("--- ")
        }
        return false
    }

    /// Classifies every line of `code`. Hunk line counts are tracked, so
    /// inside a hunk `+++ x` is an addition and `--- x` a removal rather than
    /// file headers.
    public static func classify(_ code: String) -> [ZenDiffLine] {
        var state = UnifiedDiffClassifier()
        return lines(of: code).map { line in
            ZenDiffLine(kind: state.classify(line), text: line)
        }
    }

    /// The lines of `code`, with `\r\n` and `\r` normalized.
    static func lines(of code: String) -> [String] {
        code.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }
}
