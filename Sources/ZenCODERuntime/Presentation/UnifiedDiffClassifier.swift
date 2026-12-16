//
//  UnifiedDiffClassifier.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

/// The role of one line of a unified diff.
public enum UnifiedDiffLineKind: Sendable, Equatable {
    /// `diff --git`, `index`, `--- a/…`, `+++ b/…`, mode and rename lines.
    case header
    /// `@@ -a,b +c,d @@`
    case hunk
    /// A `+` line.
    case addition
    /// A `-` line.
    case removal
    /// A ` ` line, or an empty line whose leading space was trimmed.
    case context
    /// Anything else, including `\ No newline at end of file`.
    case plain
}

/// Classifies the lines of a unified diff one at a time, in order, and numbers
/// the source lines they carry. The terminal's Markdown renderers, the file
/// artifacts, and the macOS app share it.
///
/// Hunk counts distinguish source such as `+++ value` from file headers.
/// Source positions are meaningful only inside a valid, unexhausted hunk.
public struct UnifiedDiffClassifier: Sendable {
    private var oldRemaining = 0
    private var newRemaining = 0
    private var oldLine = 0
    private var newLine = 0
    /// The source line of the last classified line: the old line of a removal,
    /// the new line of an addition or a context line. `nil` for headers, hunk
    /// headers, the no-final-newline annotation, and any line outside a valid,
    /// unexhausted hunk.
    public private(set) var sourceLineNumber: Int?

    public init() {}

    /// The role of `line`, which follows the lines classified before it.
    public mutating func classify(_ line: String) -> UnifiedDiffLineKind {
        sourceLineNumber = nil
        if line.hasPrefix("@@") {
            self = UnifiedDiffClassifier()
            if let header = Self.hunkHeader(line) {
                oldLine = header.old.start
                newLine = header.new.start
                oldRemaining = header.old.count
                newRemaining = header.new.count
            }
            return .hunk
        }
        if oldRemaining > 0 || newRemaining > 0 {
            // Diff markers are ASCII bytes, not extended grapheme clusters.
            switch line.utf8.first {
            case 0x2B where newRemaining > 0:
                sourceLineNumber = newLine
                newRemaining -= 1
                if newRemaining > 0 { newLine += 1 }
                return .addition
            case 0x2D where oldRemaining > 0:
                sourceLineNumber = oldLine
                oldRemaining -= 1
                if oldRemaining > 0 { oldLine += 1 }
                return .removal
            case 0x20 where oldRemaining > 0 && newRemaining > 0,
                 // An empty context line whose leading space was trimmed.
                 nil where oldRemaining > 0 && newRemaining > 0:
                sourceLineNumber = newLine
                oldRemaining -= 1
                newRemaining -= 1
                if oldRemaining > 0 { oldLine += 1 }
                if newRemaining > 0 { newLine += 1 }
                return .context
            default: break
            }
        }
        // The no-final-newline annotation does not consume either range.
        if line.hasPrefix("\\ ") { return .plain }
        // Unknown/inconsistent input cannot carry source positions forward.
        oldRemaining = 0
        newRemaining = 0
        if line.hasPrefix("+++ ") || line.hasPrefix("--- ")
            || line.hasPrefix("diff ") || line.hasPrefix("index ")
            || line.hasPrefix("new file") || line.hasPrefix("deleted file")
            || line.hasPrefix("rename ") || line.hasPrefix("similarity index")
            || line.hasPrefix("old mode") || line.hasPrefix("new mode") {
            return .header
        }
        switch line.utf8.first {
        case 0x2B: return .addition
        case 0x2D: return .removal
        case 0x20: return .context
        default: return .plain
        }
    }

    /// The source line number of each line of a unified diff (the lines without
    /// their terminators), as ``sourceLineNumber`` reports it after the line is
    /// classified. One element per input line.
    public static func sourceLineNumbers(_ lines: [String]) -> [Int?] {
        var classifier = UnifiedDiffClassifier()
        return lines.map { line in
            _ = classifier.classify(line)
            return classifier.sourceLineNumber
        }
    }

    /// Whether `line` is a well-formed `@@ -a,b +c,d @@` hunk header.
    public static func isHunkHeader(_ line: String) -> Bool {
        hunkHeader(line) != nil
    }

    private static func hunkHeader(
        _ line: String
    ) -> (old: (start: Int, count: Int), new: (start: Int, count: Int))? {
        let parts = line.split(separator: " ")
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@",
              let old = range(parts[1], marker: "-"),
              let new = range(parts[2], marker: "+") else {
            return nil
        }
        return (old, new)
    }

    private static func range(_ range: Substring, marker: Character) -> (start: Int, count: Int)? {
        guard range.first == marker else { return nil }
        let parts = range.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }), let start = Int(parts[0]) else { return nil }
        let count: Int
        if parts.count == 2 {
            guard let parsed = Int(parts[1]) else { return nil }
            count = parsed
        } else {
            count = 1
        }
        guard count == 0 || (start > 0 && !start.addingReportingOverflow(count - 1).overflow) else {
            return nil
        }
        return (start, count)
    }
}
