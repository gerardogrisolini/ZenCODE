import Foundation
import Testing
import ZenAppSession
import ZenCODECore

@testable import ZenCODEApp

@Suite("Transcript search")
struct ZenTranscriptSearchTests {
    private func item(_ id: String, text: String) -> ZenTranscriptItem {
        ZenTranscriptItem(id: id, turnID: 1, content: .assistantText(text, isStreaming: false))
    }

    private func row(_ id: String, text: String) -> ZenConversationRow {
        ZenConversationRow(item: item(id, text: text), showsSeparator: false)
    }

    @Test("visible rows and the live block match case-insensitively")
    func matchesVisibleContent() {
        var search = ZenTranscriptSearchState()
        search.update(rows: [
            row("one", text: "Build the project"),
            row("two", text: "Nothing relevant"),
        ])
        search.update(liveItems: [item("live", text: "Another BUILD result")])
        search.query = "build"
        search.present()
        #expect(search.matchIDs == ["one", "live"])
        #expect(search.selectedMatchID == "one")
        #expect(search.statusText == "1 of 2")

        search.update(liveItems: [])
        #expect(search.matchIDs == ["one"])
        #expect(search.statusText == "1 of 1")
    }

    @Test("next and previous wrap around the results")
    func navigationWraps() {
        var search = ZenTranscriptSearchState()
        search.query = "answer"
        search.update(rows: [
            row("one", text: "answer one"),
            row("two", text: "answer two"),
            row("three", text: "answer three"),
        ], liveItems: [])
        search.present()
        search.move(by: -1)
        #expect(search.selectedMatchID == "three")
        search.move(by: 1)
        #expect(search.selectedMatchID == "one")
        search.move(by: 1)
        #expect(search.selectedMatchID == "two")

        // A refresh keeps the selected row when it still matches.
        search.update(rows: [
            row("one", text: "answer one changed"),
            row("two", text: "answer two changed"),
        ], liveItems: [])
        #expect(search.selectedMatchID == "two")
    }


}
