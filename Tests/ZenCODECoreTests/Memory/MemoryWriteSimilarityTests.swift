//
//  MemoryWriteSimilarityTests.swift
//  ZenCODECoreTests (memory)
//
//  The `similar` list of `memory.write`: the lexical rule as it was, plus the
//  semantic rule for the embedding models the cosine threshold was measured on
//  (the "chains" of one fact whose entries share few words but sit close in the
//  embedding space). The static computation runs on hand-built graphs with
//  vectors chosen to give known cosines; the tool runs end to end with a
//  deterministic fake embedder and a throwaway graph.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// Embeds a text as a vector at a known cosine from the first axis, chosen by a
/// marker word of the text: no network, no model, the same vector every time.
private struct ChainEmbeddingProvider: EmbeddingProvider {
    let modelID: String

    /// Cosine to `[1, 0, 0, 0]` of the text that contains the marker.
    static let markers: [(word: String, cosine: Float)] = [
        ("zzbase", 1),
        ("zzclose", 0.91),
        ("zzfar", 0.6),
    ]

    func embed(_ text: String) async throws -> [Float] {
        let lowered = text.lowercased()
        guard let cosine = Self.markers.first(where: { lowered.contains($0.word) })?.cosine else {
            // Orthogonal to the axis the markers are measured from.
            return [0, 0, 1, 0]
        }
        return MemoryWriteSimilarityTests.vector(cosine: cosine)
    }
}

@Suite
struct MemoryWriteSimilarityTests {
    // MARK: - Fixtures

    static let calibratedModel = "qwen/qwen3-embedding-8b"
    private static let localCalibratedModel =
        "Qwen/Qwen3-Embedding-4B-GGUF@f4602530db1d/Qwen3-Embedding-4B-Q4_K_M.gguf"

    /// A vector whose cosine to `[1, 0, 0, 0]` is `cosine` (to the precision a
    /// stored vector keeps).
    static func vector(cosine: Float, dimensions: Int = 4) -> [Float] {
        var values = [Float](repeating: 0, count: dimensions)
        values[0] = cosine
        values[1] = (1 - cosine * cosine).squareRoot()
        return values
    }

    private static func entry(
        _ id: String,
        _ content: String,
        cosine: Float? = nil,
        model: String? = calibratedModel,
        dimensions: Int = 4,
        author: String? = nil,
        active: Bool = true
    ) -> GraphEntry {
        var entry = GraphEntry(
            id: id,
            category: .fact,
            content: content,
            embedding: cosine.map { vector(cosine: $0, dimensions: dimensions) },
            embeddingModel: model,
            author: author
        )
        entry.active = active
        return entry
    }

    /// The entry just written: a vector on the first axis of the calibrated
    /// model, words that no other fixture shares.
    private static func subject(model: String? = calibratedModel) -> GraphEntry {
        entry("subject", "lighthouse keeper logbook harbour", cosine: 1, model: model)
    }

    private static func graph(_ entries: GraphEntry...) -> MemoryGraph {
        var graph = MemoryGraph()
        for entry in entries {
            graph.addMemory(entry)
        }
        return graph
    }

    private static func close(_ value: Float?, to expected: Float, tolerance: Float = 0.005) -> Bool {
        guard let value else { return false }
        return abs(value - expected) <= tolerance
    }

    private static func ids(_ similar: [MemoryGraphStore.SimilarEntry]) -> [String] {
        similar.map(\.entry.id)
    }

    // MARK: - The semantic rule

    @Test(arguments: [
        MemoryWriteSimilarityTests.calibratedModel,
        "qwen/qwen3-embedding-4b",
        MemoryWriteSimilarityTests.localCalibratedModel,
    ])
    func anEntryAboveTheThresholdIsReportedAsSemanticForACalibratedModel(model: String) {
        let subject = Self.subject(model: model)
        let graph = Self.graph(
            subject,
            Self.entry("chain", "mountain cabin firewood winter", cosine: 0.9, model: model)
        )

        let similar = MemoryGraphStore.similarActiveEntries(to: subject, in: graph)

        #expect(Self.ids(similar) == ["chain"])
        #expect(similar.first?.basis == .semantic)
        #expect(Self.close(similar.first?.cosine, to: 0.9))
        // For a semantic entry the similarity is the cosine itself.
        #expect(similar.first?.similarity == similar.first?.cosine)
    }

    @Test
    func theModelMarkerIsMatchedWithoutRegardToCase() {
        let model = "QWEN/QWEN3-EMBEDDING-8B"
        let subject = Self.subject(model: model)
        let graph = Self.graph(
            subject,
            Self.entry("chain", "mountain cabin firewood winter", cosine: 0.9, model: model)
        )

        #expect(Self.ids(MemoryGraphStore.similarActiveEntries(to: subject, in: graph)) == ["chain"])
    }

    @Test
    func aCosineBelowTheThresholdReportsNothing() {
        let subject = Self.subject()
        let graph = Self.graph(
            subject,
            Self.entry("near", "mountain cabin firewood winter", cosine: 0.84),
            Self.entry("far", "desert caravan oasis sandstorm", cosine: 0.5),
            Self.entry("orthogonal", "glacier crevasse rope anchor")
        )

        #expect(MemoryGraphStore.similarActiveEntries(to: subject, in: graph).isEmpty)
    }

    @Test
    func theThresholdAndTheLimitAreParameters() {
        let subject = Self.subject()
        let graph = Self.graph(
            subject,
            Self.entry("near", "mountain cabin firewood winter", cosine: 0.8),
            Self.entry("nearer", "desert caravan oasis sandstorm", cosine: 0.95)
        )

        #expect(Self.ids(MemoryGraphStore.similarActiveEntries(to: subject, in: graph, semanticThreshold: 0.75))
            == ["nearer", "near"])
        #expect(Self.ids(MemoryGraphStore.similarActiveEntries(to: subject, in: graph, semanticThreshold: 0.75, semanticLimit: 1))
            == ["nearer"])
        #expect(MemoryGraphStore.similarActiveEntries(to: subject, in: graph, semanticLimit: 0).isEmpty)
    }

    // MARK: - Models and vectors that do not apply

    @Test
    func anUncalibratedModelKeepsTheListLexicalOnly() {
        let model = "text-embedding-3-small"
        let subject = Self.subject(model: model)
        let overlapping = Self.entry(
            "overlap",
            "lighthouse keeper logbook harbour entry",
            cosine: 0.4,
            model: model
        )
        let graph = Self.graph(
            subject,
            overlapping,
            // Cosine 0.95 on a model the threshold was not measured on.
            Self.entry("chain", "mountain cabin firewood winter", cosine: 0.95, model: model)
        )

        let similar = MemoryGraphStore.similarActiveEntries(to: subject, in: graph)

        #expect(Self.ids(similar) == ["overlap"])
        #expect(similar.first?.basis == .lexical)
        #expect(similar.first?.cosine == nil)
        #expect(MemoryGraphStore.appliesSemanticSimilarity(toModel: model) == false)
        #expect(MemoryGraphStore.appliesSemanticSimilarity(toModel: nil) == false)
    }

    @Test
    func aNewEntryWithoutAVectorKeepsTheListLexicalOnly() {
        let overlapping = Self.entry("overlap", "lighthouse keeper logbook harbour entry", cosine: 1)
        let chain = Self.entry("chain", "mountain cabin firewood winter", cosine: 1)

        for subject in [
            Self.entry("subject", "lighthouse keeper logbook harbour"),
            // An empty vector is no vector.
            GraphEntry(
                id: "subject",
                category: .fact,
                content: "lighthouse keeper logbook harbour",
                embedding: [],
                embeddingModel: Self.calibratedModel
            ),
            // A vector with no model cannot be compared.
            Self.entry("subject", "lighthouse keeper logbook harbour", cosine: 1, model: nil),
        ] {
            let similar = MemoryGraphStore.similarActiveEntries(
                to: subject,
                in: Self.graph(subject, overlapping, chain)
            )
            #expect(Self.ids(similar) == ["overlap"])
            #expect(similar.first?.basis == .lexical)
            #expect(similar.first?.cosine == nil)
        }
    }

    @Test
    func anotherModelAnotherDimensionOrNoVectorIsIgnored() {
        let subject = Self.subject()
        let graph = Self.graph(
            subject,
            // Another model of the same family: compared exactly, not by family.
            Self.entry("other-model", "mountain cabin firewood winter", cosine: 0.95, model: "qwen/qwen3-embedding-4b"),
            // The same model, another number of dimensions.
            Self.entry("other-dimensions", "desert caravan oasis sandstorm", cosine: 0.95, dimensions: 3),
            // The same model, no vector.
            Self.entry("no-vector", "glacier crevasse rope anchor"),
            // A vector that does not say its model.
            Self.entry("no-model", "tundra reindeer sled husky", cosine: 0.95, model: nil),
            Self.entry("match", "orchard apple cider press", cosine: 0.92)
        )

        let similar = MemoryGraphStore.similarActiveEntries(to: subject, in: graph)

        #expect(Self.ids(similar) == ["match"])
    }

    // MARK: - Visibility

    @Test
    func archivedEntriesAreExcluded() {
        let subject = Self.subject()
        let graph = Self.graph(
            subject,
            Self.entry("archived", "mountain cabin firewood winter", cosine: 0.95, active: false),
            Self.entry("active", "desert caravan oasis sandstorm", cosine: 0.9)
        )

        #expect(Self.ids(MemoryGraphStore.similarActiveEntries(to: subject, in: graph)) == ["active"])
    }

    @Test
    func entriesOfAnotherAuthorAreExcludedOnTheRestrictedGraph() {
        let scope = MemoryAuthorScope(
            profileName: "Reviewer",
            graphTarget: .workspace(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        )
        var subject = Self.subject()
        subject.author = scope.author
        let graph = Self.graph(
            subject,
            Self.entry("mine", "mountain cabin firewood winter", cosine: 0.9, author: "reviewer"),
            Self.entry("theirs", "desert caravan oasis sandstorm", cosine: 0.99, author: "Developer"),
            Self.entry("unattributed", "glacier crevasse rope anchor", cosine: 0.99)
        )

        #expect(Self.ids(MemoryGraphStore.similarActiveEntries(to: subject, in: graph.restricted(to: scope))) == ["mine"])
        // Without the restriction the same graph would report all three.
        #expect(MemoryGraphStore.similarActiveEntries(to: subject, in: graph).count == 3)
    }

    // MARK: - Union of the two rules

    @Test
    func anEntryBothLexicalAndSemanticAppearsOnceWithBothValues() throws {
        let subject = Self.subject()
        let graph = Self.graph(
            subject,
            Self.entry("both", "lighthouse keeper logbook harbour revised", cosine: 0.93),
            Self.entry("chain", "mountain cabin firewood winter", cosine: 0.9)
        )

        let similar = MemoryGraphStore.similarActiveEntries(to: subject, in: graph)

        #expect(Self.ids(similar) == ["both", "chain"])
        let both = try #require(similar.first)
        #expect(both.basis == .lexical)
        #expect(both.similarity >= MemoryGraphStore.similarityThreshold)
        #expect(both.similarity <= 1)
        #expect(Self.close(both.cosine, to: 0.93))
        // The semantic-only entry follows the lexical ones.
        #expect(similar.last?.basis == .semantic)
    }

    @Test
    func aLexicalEntryBelowTheCosineThresholdCarriesNoCosine() throws {
        let subject = Self.subject()
        let graph = Self.graph(
            subject,
            Self.entry("overlap", "lighthouse keeper logbook harbour revised", cosine: 0.7)
        )

        let similar = MemoryGraphStore.similarActiveEntries(to: subject, in: graph)

        let only = try #require(similar.first)
        #expect(similar.count == 1)
        #expect(only.basis == .lexical)
        #expect(only.cosine == nil)
    }

    @Test
    func atMostThreeSemanticEntriesAreAddedByDecreasingCosineThenID() {
        let subject = Self.subject()
        let graph = Self.graph(
            subject,
            Self.entry("e", "alpine meadow gentian edelweiss", cosine: 0.87),
            Self.entry("b", "desert caravan oasis sandstorm", cosine: 0.9),
            Self.entry("c", "glacier crevasse rope anchor", cosine: 0.95),
            Self.entry("a", "mountain cabin firewood winter", cosine: 0.9),
            Self.entry("d", "orchard apple cider press", cosine: 0.92)
        )

        let similar = MemoryGraphStore.similarActiveEntries(to: subject, in: graph)

        // 0.95, 0.92, then the tie at 0.90 broken by id; 0.87 is left out.
        #expect(Self.ids(similar) == ["c", "d", "a"])
        #expect(similar.allSatisfy { $0.basis == .semantic })
        #expect(zip(similar, similar.dropFirst()).allSatisfy { ($0.cosine ?? 0) >= ($1.cosine ?? 0) })
    }

    @Test
    func theSemanticLimitIsIndependentOfTheLexicalOne() {
        let subject = Self.subject()
        var entries = [subject]
        // Four near copies of the new entry's words, with no vector: only the
        // lexical rule finds them, and it keeps three.
        for index in 1...4 {
            entries.append(Self.entry("copy\(index)", "lighthouse keeper logbook harbour variant\(index)"))
        }
        // Four entries with other words and a close vector.
        let topics = ["mountain cabin firewood", "desert caravan oasis", "glacier crevasse rope", "orchard apple cider"]
        for (index, topic) in topics.enumerated() {
            entries.append(Self.entry("chain\(index + 1)", topic, cosine: 0.9 + Float(index) * 0.01))
        }
        var graph = MemoryGraph()
        for entry in entries {
            graph.addMemory(entry)
        }

        let similar = MemoryGraphStore.similarActiveEntries(to: subject, in: graph)

        #expect(similar.count == MemoryGraphStore.similarityLimit + MemoryGraphStore.semanticSimilarityLimit)
        let lexical = similar.prefix(MemoryGraphStore.similarityLimit)
        #expect(lexical.allSatisfy { $0.basis == .lexical && $0.entry.id.hasPrefix("copy") })
        // The three closest vectors, the farthest one left out.
        #expect(Self.ids(Array(similar.suffix(3))) == ["chain4", "chain3", "chain2"])
    }

    // MARK: - memory.write end to end

    private static func write(
        _ content: String,
        author: String? = nil,
        target: MemoryGraphTarget,
        service: MemoryService
    ) async throws -> ToolExecutionOutput {
        try await MemoryTool.executeAsync(
            ToolRequest(name: "memory.write", arguments: ["content": .string(content)]),
            context: MemoryToolContext(graphTarget: target, author: author),
            memoryService: service
        )
    }

    private static func similarList(_ output: ToolExecutionOutput) throws -> [[String: JSONValue]] {
        let result = try #require(output.rawResult?.objectValue)
        let list = try #require(result["similar"]?.arrayValue)
        return try list.map { try #require($0.objectValue) }
    }

    private static func entryField(_ output: ToolExecutionOutput, _ key: String) throws -> String {
        let entry = try #require(output.rawResult?.objectValue?["entry"]?.objectValue)
        return try #require(entry[key]?.stringValue)
    }

    private static let introduction =
        "Similar active entries already exist; if one covers the same fact or an earlier state of it, "
        + "consolidate with memory.update and archive the other:"

    @Test
    func theToolReportsAnEarlierStateOfTheSameFact() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(ChainEmbeddingProvider(modelID: Self.calibratedModel)) {
                let service = MemoryService()
                let first = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", target: target, service: service
                )
                #expect(try Self.similarList(first).isEmpty)
                #expect(!first.text.contains("Similar active entries"))

                let second = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", target: target, service: service
                )

                let id = try Self.entryField(first, "id")
                let title = try Self.entryField(first, "title")
                #expect(second.text.contains(Self.introduction))
                #expect(second.text.contains("- \(title) (ID: \(id), semantic 91%)"))
                #expect(!second.text.contains("overlap"))

                let similar = try Self.similarList(second)
                #expect(similar.count == 1)
                let item = try #require(similar.first)
                #expect(Set(item.keys) == ["id", "title", "similarity", "basis", "semanticSimilarity"])
                #expect(item["id"]?.stringValue == id)
                #expect(item["title"]?.stringValue == title)
                #expect(item["basis"]?.stringValue == "semantic")
                let cosine = try #require(item["semanticSimilarity"]?.numberValue)
                #expect(abs(cosine - 0.91) < 0.005)
                #expect(item["similarity"]?.numberValue == cosine)
                // The rest of the result is what it was.
                let result = try #require(second.rawResult?.objectValue)
                #expect(result["written"]?.boolValue == true)
                #expect(result["deduplicated"]?.boolValue == false)
                #expect(result["tagHints"]?.arrayValue != nil)
            }
        }
    }

    @Test
    func theToolListsLexicalEntriesFirstAndTheirCosineWhenTheyHaveOne() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(ChainEmbeddingProvider(modelID: Self.calibratedModel)) {
                let service = MemoryService()
                let first = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", target: target, service: service
                )
                let second = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", target: target, service: service
                )
                // Words of the first entry and its vector: a lexical match that
                // is also a close vector, next to a semantic-only match.
                let third = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase revised", target: target, service: service
                )

                let firstTitle = try Self.entryField(first, "title")
                let firstID = try Self.entryField(first, "id")
                let secondTitle = try Self.entryField(second, "title")
                let secondID = try Self.entryField(second, "id")

                let similar = try Self.similarList(third)
                #expect(similar.map { $0["id"]?.stringValue } == [firstID, secondID])
                #expect(similar.map { $0["basis"]?.stringValue } == ["lexical", "semantic"])
                #expect(similar[0]["semanticSimilarity"]?.numberValue == 1)
                #expect(similar[1]["semanticSimilarity"]?.numberValue != nil)

                let lines = third.text.components(separatedBy: "\n")
                let lexicalLine = try #require(lines.first { $0.hasPrefix("- \(firstTitle) (ID: \(firstID), overlap ") })
                #expect(lexicalLine.hasSuffix("%, semantic 100%)"))
                #expect(lines.contains("- \(secondTitle) (ID: \(secondID), semantic 91%)"))
            }
        }
    }

    @Test
    func withoutAnEmbedderTheToolReportsTheLexicalListAsBefore() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(nil) {
                let service = MemoryService()
                let first = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", target: target, service: service
                )
                _ = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", target: target, service: service
                )
                let third = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase revised", target: target, service: service
                )

                let firstTitle = try Self.entryField(first, "title")
                let firstID = try Self.entryField(first, "id")

                let similar = try Self.similarList(third)
                #expect(similar.count == 1)
                let item = try #require(similar.first)
                #expect(Set(item.keys) == ["id", "title", "similarity", "basis"])
                #expect(item["id"]?.stringValue == firstID)
                #expect(item["basis"]?.stringValue == "lexical")
                #expect(!third.text.contains("semantic"))
                #expect(third.text.contains("- \(firstTitle) (ID: \(firstID), overlap "))
                #expect(third.text.contains("%)"))
            }
        }
    }

    @Test
    func anUncalibratedModelIsNotComparedByTheTool() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(ChainEmbeddingProvider(modelID: "text-embedding-3-small")) {
                let service = MemoryService()
                _ = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", target: target, service: service
                )
                let second = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", target: target, service: service
                )

                #expect(try Self.similarList(second).isEmpty)
                #expect(!second.text.contains("Similar active entries"))
            }
        }
    }

    @Test
    func theToolComparesOnlyWithTheEntriesOfTheWritingProfile() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(ChainEmbeddingProvider(modelID: Self.calibratedModel)) {
                let service = MemoryService()
                let reviewers = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", author: "Reviewer", target: target, service: service
                )

                // Another profile writes a close entry: it does not see the first.
                let developers = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", author: "Developer", target: target, service: service
                )
                #expect(try Self.similarList(developers).isEmpty)

                // The author of the first does.
                let again = try await Self.write(
                    "Summary: desert caravan oasis zzclose", author: "Reviewer", target: target, service: service
                )
                let reviewerID = try Self.entryField(reviewers, "id")
                let similar = try Self.similarList(again)
                #expect(similar.map { $0["id"]?.stringValue } == [reviewerID])
                #expect(similar.first?["basis"]?.stringValue == "semantic")
            }
        }
    }
}
