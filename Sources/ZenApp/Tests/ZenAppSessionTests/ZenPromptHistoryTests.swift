//
//  ZenPromptHistoryTests.swift
//  ZenAppSessionTests
//

import Foundation
import Testing
@testable import ZenAppSession

@Suite
struct ZenPromptHistoryTests {
    @Test("Recording trims, skips blanks and repeats in a row")
    func recording() {
        var history = ZenPromptHistory()
        history.record("  one ")
        history.record("")
        history.record("one")
        history.record("two")
        history.record("one")
        #expect(history.entries == ["one", "two", "one"])
    }



}
