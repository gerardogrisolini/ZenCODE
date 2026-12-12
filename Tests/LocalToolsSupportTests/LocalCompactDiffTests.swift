//
//  LocalCompactDiffTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import LocalToolsSupport

@Suite
struct LocalCompactDiffTests {
    private func diff(_ old: String, _ new: String, budget: Int = OperationFileChangeRecorder.maximumTextBytes) throws -> OperationFileChange.CompactDiff {
        try LocalCompactDiff.make(old: old, new: new, maximumBytes: budget)
    }


    @Test func byteExactUnicodeCRLFAndFinalNewlineChangesRemainVisible() throws {
        let newline = try diff("last\n", "last")
        #expect(newline.patch == "@@ -1,1 +1,1 @@\n-last\n+last\n\\ No newline at end of file\n")
        #expect(newline.additions == 1 && newline.deletions == 1)
        let unicode = try diff("caf\u{e9}\n", "cafe\u{301}\n")
        #expect(unicode.additions == 1 && unicode.deletions == 1)
        #expect(unicode.patch.utf8.contains(0xc3))
        #expect(unicode.patch.utf8.contains(0xcc))
        let crlf = try diff("a\r\nb\r\n", "a\r\nc\r\n")
        #expect(crlf.patch.contains(" a\r\n-b\r\n+c\r\n"))
        #expect(try diff("a\r\n", "a\n").additions == 1)
    }


}
