//
//  MemoryRecallSmallTalkTests.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  Greetings and bare confirmations skip automatic recall before the store is
//  opened; everything else, short prompts included, still recalls.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct MemoryRecallSmallTalkTests {
    @Test(arguments: [
        "Ciao, come va?", "ciao", "Ciao!", "CIAO", "Ciao,come va?", "Ciao 👋", "ciao a tutti!",
        "Ehi, tutto bene?", "Salve.", "Buongiorno", "Buon giorno, come sta?", "Buondì!", "Buonasera a tutti",
        "Ciao...\ncome stai oggi ?", "Buonanotte, a domani!", "Arrivederci",
        "Hi", "Hello there!", "Hey, how are you?", "Hi all, how\u{2019}s it going today?", "Good morning, everyone!",
        "How are you doing?", "Bye, see you tomorrow", "Hello again! Nice to meet you.",
        "ok", "OK", "Ok.", "okay!", "Sì", "si\u{300}", "si", "procedi", "Procedi.",
        "Continua…", "grazie", "Grazie! 🙏", "Thank you", "yes",
    ])
    func smallTalkIsRecognized(_ prompt: String) {
        #expect(MemoryTurnCoordinator.isSmallTalk(prompt))
    }

    @Test(arguments: [
        // A request, or a topic, beside the greeting.
        "Ciao, come va la migrazione?", "Ciao, come va il build?", "Ciao, sistema il recall", "Hi, fix it",
        "Hello world", "Good morning, status?", "How are you storing the vectors?", "What's up with CI?", "Ciao BM25",
        "Come va il deploy?", "Hey ZenCODE",
        // Confirmations with something more, and words that are also code.
        "ok, procedi", "ok per flock", "sì, ma usa SQLite", "procedi con il commit", "continua la revisione",
        "grazie, ora committa", "yes to all", "continue", "next", "go", "stop", "no",
        // Companions alone do not greet.
        "tutto bene?", "all", "again", "today", "What's up?",
        // Identifiers, commands and symbols.
        "/ok", "/hello", "hello.py", ".hello", "`ciao`", "`ok`", "ok()", "hello-world", "hi_there", "--yes", "ok:",
        "ciao.swift", "#ciao", "@hello", "\"ciao\"", "ok/ko",
        // Short technical prompts.
        "BM25", "flock", "T4", "ZC-12", "CI", "UI", "id", "é", "1", "?", "...", "👋", "",
    ])
    func everythingElseRecalls(_ prompt: String) {
        #expect(!MemoryTurnCoordinator.isSmallTalk(prompt))
    }

    @Test
    func aLongRunOfGreetingsIsNotSplit() {
        #expect(!MemoryTurnCoordinator.isSmallTalk(String(repeating: "ciao ", count: 10_000)))
    }

    @Test("A greeting asks for no embedding and records nothing; a request beside it, a short identifier and memory.search still find the entry")
    func aGreetingSkipsTheRecallBeforeTheStore() async throws {
        let log = TestLog()
        try await RecallDeliveryFixture.run(embedder: RecordingEmbedder(log: log, gate: nil)) { fixture in
            try await fixture.seed(["Summary: ciao come va is the greeting BM25 must not look up"])
            let coordinator = MemoryTurnCoordinator()

            for prompt in ["Ciao, come va?", "ok", "Thank you"] {
                #expect(await fixture.block(for: prompt, coordinator: coordinator) == nil)
            }
            #expect(log.entries().isEmpty)

            let store = try await fixture.store()
            #expect(await store.engine.snapshot().metadata.retrievalCount == 0)
            #expect(try await store.search(query: "ciao", includeArchived: false, limit: 5).map(\.id) == [fixture.id(0)])

            for prompt in ["BM25", "Ciao, come va il greeting BM25?"] {
                let block = try #require(await fixture.block(for: prompt, coordinator: coordinator))
                #expect(block.contains(fixture.id(0)))
            }
            #expect(await store.engine.snapshot().metadata.retrievalCount == 2)
        }
    }
}
