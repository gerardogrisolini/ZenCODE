//
//  SendKeywordTests.swift
//  ZenCODECoreTests
//
//  The send word of voice mode: a whole word at the end of the speech, which
//  is removed from the prompt, and the collector that waits for it.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Voice send keyword")
struct SendKeywordTests {
    @Test("The send keyword is recognized only at the end, as whole words")
    func theSendKeywordIsRecognisedOnlyAtTheEndAsWholeWords() throws {
        let keyword = try #require(VoiceModeSendKeyword(" Vai! "))
        #expect(keyword.text == "Vai!")
        #expect(keyword.words == ["vai"])
        #expect(keyword.textBeforeKeyword(in: "Cerca il file, vai") == "Cerca il file")
        #expect(keyword.textBeforeKeyword(in: "Cerca il file. VAI.") == "Cerca il file.")
        #expect(keyword.textBeforeKeyword(in: "vai") == "")
        #expect(keyword.textBeforeKeyword(in: "Vai a casa") == nil)
        #expect(keyword.textBeforeKeyword(in: "parla del vaiolo") == nil)
        #expect(keyword.textBeforeKeyword(in: "parla del vaiolo vai") == "parla del vaiolo")
        #expect(keyword.textBeforeKeyword(in: "") == nil)
        // Accents and case do not matter; a phrase is matched word by word.
        let accented = try #require(VoiceModeSendKeyword("così"))
        #expect(accented.textBeforeKeyword(in: "fatto COSI") == "fatto")
        let phrase = try #require(VoiceModeSendKeyword("va bene"))
        #expect(phrase.textBeforeKeyword(in: "procedi, va bene") == "procedi")
        #expect(phrase.textBeforeKeyword(in: "procedi bene") == nil)
        #expect(VoiceModeSendKeyword("...") == nil)
        #expect(VoiceModeSendKeyword("") == nil)
        #expect(keyword.utteranceToSend(pending: "prima parte", speech: "seconda parte vai") == "prima parte seconda parte")
        #expect(keyword.utteranceToSend(pending: "prima parte", speech: "seconda parte") == nil)
        #expect(VoiceModeSendKeyword.joined("  ", "solo") == "solo")
    }

    @Test("The keyword collector sends only on the keyword, or a bare answer when one is awaited")
    func theKeywordCollectorSendsOnlyOnTheKeywordOrABareAnswerWhenAwaited() throws {
        var collector = VoiceKeywordCollector(keyword: try #require(VoiceModeSendKeyword("vai")))
        #expect(collector.receive("   ", awaitingShortAnswer: false) == .nothing)
        // The keyword alone with nothing collected sends the typed draft.
        #expect(collector.peek("vai", awaitingShortAnswer: false).sends)
        #expect(collector.receive("vai", awaitingShortAnswer: false) == .send(""))
        #expect(collector.receive("Apri il progetto", awaitingShortAnswer: false) == .collected)
        #expect(!collector.pending.isEmpty)
        #expect(collector.pending == "Apri il progetto")
        #expect(!collector.peek("e poi", awaitingShortAnswer: false).sends)
        #expect(collector.peek("e compila, vai", awaitingShortAnswer: false) == .send("Apri il progetto e compila"))
        // Peeking changed nothing.
        #expect(!collector.pending.isEmpty)
        #expect(collector.receive("e compila, vai", awaitingShortAnswer: false) == .send("Apri il progetto e compila"))
        #expect(collector.pending.isEmpty)

        // A bare yes or no is sent alone at once only while one is awaited
        // and nothing is collected; otherwise it is ordinary text.
        #expect(collector.peek("sì", awaitingShortAnswer: true).sends)
        #expect(collector.receive("sì", awaitingShortAnswer: true) == .answer("sì"))
        #expect(collector.receive("No", awaitingShortAnswer: true) == .answer("No"))
        #expect(collector.receive("sì", awaitingShortAnswer: false) == .collected)
        #expect(collector.receive("no", awaitingShortAnswer: true) == .collected)
        #expect(collector.receive("vai", awaitingShortAnswer: true) == .send("sì no"))
        collector.reset()
        #expect(collector.pending.isEmpty)
        #expect(collector.receive("sì, ma prima vai", awaitingShortAnswer: true) == .send("sì, ma prima"))
    }

    @Test("The word leaves the prompt before the model sees it")
    func theWordLeavesThePromptBeforeTheModelSeesIt() throws {
        var collector = VoiceKeywordCollector(keyword: try #require(VoiceModeSendKeyword("vai")))
        let sent = try #require({
            if case let .send(text) = collector.receive("Cerca il file, vai", awaitingShortAnswer: false) {
                return text
            }
            return nil
        }())
        #expect(sent == "Cerca il file")

        // The draft previews the speech as it comes, the word included; the
        // send takes the typed text and the dictation without it.
        var dictation = TerminalPromptDictation()
        var editor = TerminalPromptEditor()
        editor.buffer = Array("Nota:")
        editor.cursorIndex = editor.buffer.count
        #expect(dictation.show(id: 1, text: "Cerca il file, vai", in: &editor))
        #expect(String(editor.buffer) == "Nota: Cerca il file, vai")
        #expect(dictation.take(id: 1, text: sent, from: &editor) == "Nota: Cerca il file")
        #expect(editor.buffer.isEmpty)
    }
}
