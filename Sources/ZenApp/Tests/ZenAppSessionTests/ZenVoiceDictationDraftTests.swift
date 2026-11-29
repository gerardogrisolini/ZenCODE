//
//  ZenVoiceDictationDraftTests.swift
//  ZenAppSessionTests
//
//  The dictation previewed at the end of a window's draft, as a pure value:
//  the preview after the typed text, its live updates, the send that takes
//  the whole draft, an edit that ends it, the removal on a stop, the ids
//  already ended, and where the composer's cursor goes.
//

import Testing
@testable import ZenAppSession

@Suite("Voice dictation draft")
struct ZenVoiceDictationDraftTests {





    @Test("An older dictation than the one shown, or one already ended, is ignored")
    func staleIDsAreIgnored() {
        var dictation = ZenVoiceDictationDraft(endedThrough: 5)
        var draft = ""
        #expect(dictation.show(id: 5, text: "vecchio", in: &draft) == nil)
        #expect(draft.isEmpty)
        #expect(dictation.show(id: 7, text: "nuovo", in: &draft) == .started)
        #expect(dictation.show(id: 6, text: "vecchio", in: &draft) == nil)
        #expect(dictation.take(id: 6, text: "vecchio", from: &draft) == nil)
        #expect(draft == "nuovo")
    }

}
