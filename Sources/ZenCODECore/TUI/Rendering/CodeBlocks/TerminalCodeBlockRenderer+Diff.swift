//
//  TerminalCodeBlockRenderer+Diff.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalCodeBlockRenderer {
    /// The shared hunk-aware classifier of unified-diff lines, also used by the
    /// artifact numbering and both Markdown renderers.
    typealias DiffLineKind = UnifiedDiffLineKind
    typealias DiffState = UnifiedDiffClassifier

    /// Only the transient artifact Markdown carries a gutter. Ordinary `diff`,
    /// `patch`, and source-code fences retain their existing presentation.
    static func isArtifactDiffLanguage(_ language: String?) -> Bool {
        CodeLanguage.isArtifactDiff(terminalSafeLanguage(language))
    }

    static func numberedArtifactDiff(_ diff: String) -> String {
        let normalized = diff.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let content = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
        let sources = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let numbers = UnifiedDiffClassifier.sourceLineNumbers(sources).map { $0.map(String.init) ?? "" }
        let digits = max(1, numbers.map(\.count).max() ?? 0)
        return zip(sources, numbers).map { source, number in
            String(repeating: " ", count: digits - number.count) + number + " │ " + source
        }.joined(separator: "\n")
    }

    static func artifactDiffRow(_ line: String, language: String?) -> (gutter: String, source: String)? {
        guard isArtifactDiffLanguage(language), let separator = line.range(of: " │ ") else {
            return nil
        }
        let number = line[..<separator.lowerBound]
        guard !number.isEmpty, number.utf8.allSatisfy({ $0 == 32 || (48...57).contains($0) }) else {
            return nil
        }
        return (String(line[..<separator.upperBound]), String(line[separator.upperBound...]))
    }

    static func diffSourceLine(_ line: String, language: String?) -> String {
        artifactDiffRow(line, language: language)?.source ?? line
    }

    /// A single fence token retains both diff semantics and the source language
    /// through CommonMark's language-only API, without changing artifact data.
    static func isDiffLanguage(_ language: String?) -> Bool {
        CodeLanguage.isDiff(terminalSafeLanguage(language))
    }

    static func diffSourceLanguage(_ language: String?) -> String? {
        CodeLanguage.diffSourceLanguage(terminalSafeLanguage(language))
    }

    static func diffLineKind(_ line: String) -> DiffLineKind {
        var state = DiffState()
        return state.classify(line)
    }

    /// The tint that fills the whole row of an addition or a removal, the one
    /// the artifact rows carry; `nil` for every other kind of diff line. A
    /// caller painting a code surface falls back to
    /// ``TerminalMarkdownPalette/codeBackground``, while a surface that keeps
    /// the terminal background (the live preview of a file change) paints no
    /// background at all, so the signs of a patch look the same in both.
    static func diffRowTint(
        _ kind: DiffLineKind,
        palette: TerminalMarkdownPalette
    ) -> String? {
        switch kind {
        case .addition: palette.diffAdditionBackground
        case .removal: palette.diffRemovalBackground
        case .header, .hunk, .context, .plain: nil
        }
    }

    static func renderDiffLine(
        _ line: String,
        sourceLanguage: String? = nil,
        kind: DiffLineKind? = nil,
        palette: TerminalMarkdownPalette
    ) -> String {
        let kind = kind ?? diffLineKind(line)
        switch kind {
        case .header:
            return "\(palette.diffHeader)\(terminalSafeSourceLine(line))\(reset)"
        case .hunk:
            return "\(palette.diffHunk)\(terminalSafeSourceLine(line))\(reset)"
        case .plain:
            return terminalSafeSourceLine(line)
        case .addition, .removal, .context:
            // Expand tabs relative to source column zero, not the diff marker.
            // Remove only the ASCII scalar; combining source scalars must stay.
            let source = String(line.unicodeScalars.dropFirst())
            let highlighted = sourceLanguage.map {
                renderLine(source, language: $0, palette: palette)
            } ?? terminalSafeSourceLine(source)
            let marker = String(line.unicodeScalars.prefix(1))
            switch kind {
            case .addition: return "\(palette.diffAddition)\(marker)\(reset)\(highlighted)"
            case .removal: return "\(palette.diffRemoval)\(marker)\(reset)\(highlighted)"
            default: return marker + highlighted
            }
        }
    }
}
