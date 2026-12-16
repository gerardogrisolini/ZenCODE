//
//  UnifiedDiffClassifierTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Testing
import ZenCODERuntime

/// The single classifier of unified-diff lines, shared by the terminal's
/// renderers and artifact numbering and by the macOS app.
@Suite
struct UnifiedDiffClassifierTests {
    private static func classify(_ lines: [String]) -> (kinds: [UnifiedDiffLineKind], numbers: [Int?]) {
        var classifier = UnifiedDiffClassifier()
        var kinds: [UnifiedDiffLineKind] = []
        var numbers: [Int?] = []
        for line in lines {
            kinds.append(classifier.classify(line))
            numbers.append(classifier.sourceLineNumber)
        }
        return (kinds, numbers)
    }

    @Test
    func hunkCountsDecideBetweenFileHeadersAndSource() {
        let result = Self.classify([
            "diff --git a/f b/f", "index 1..2 100644", "--- a/f", "+++ b/f",
            "@@ -1,2 +1,2 @@",
            "--- removed", "+++ added", " kept",
            "+++ b/g"
        ])
        #expect(result.kinds == [
            .header, .header, .header, .header,
            .hunk,
            .removal, .addition, .context,
            .header
        ])
        // The old line of a removal, the new line of an addition or a context
        // line, nothing for headers or outside an unexhausted hunk.
        #expect(result.numbers == [nil, nil, nil, nil, nil, 1, 1, 2, nil])
    }

    @Test
    func emptyContextLineKeepsTheHunkAndItsNumbering() {
        let result = Self.classify([
            "@@ -1,3 +1,3 @@", " a", "", "-b", "+c", "\\ No newline at end of file"
        ])
        #expect(result.kinds == [.hunk, .context, .context, .removal, .addition, .plain])
        #expect(result.numbers == [nil, 1, 2, 3, 3, nil])

        // Outside a hunk an empty line is not context and carries no number.
        let outside = Self.classify(["", " x"])
        #expect(outside.kinds == [.plain, .context])
        #expect(outside.numbers == [nil, nil])
    }

    @Test
    func invalidHunkHeadersCarryNoSourcePositions() {
        let overflow = Self.classify(["@@ -2,9223372036854775807 +1 @@", " x"])
        #expect(overflow.kinds == [.hunk, .context])
        #expect(overflow.numbers == [nil, nil])

        #expect(UnifiedDiffClassifier.isHunkHeader("@@ -1,2 +3 @@"))
        #expect(!UnifiedDiffClassifier.isHunkHeader("@@ -0,5 +1 @@"))
        #expect(!UnifiedDiffClassifier.isHunkHeader("@@ nope"))
        #expect(UnifiedDiffClassifier.sourceLineNumbers(["@@ -4 +4 @@", "-x"]) == [nil, 4])
    }
}
