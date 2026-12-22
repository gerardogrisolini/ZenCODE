//
//  ArenaLeaderboardClientTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore

/// The reading of the Arena agent leaderboard: what one page of the datasets
/// server keeps, and how the pages are asked for and joined. The pages are
/// synthetic JSON and the HTTP request is replaced by a closure, so nothing
/// here reaches the network.
@Suite
struct ArenaLeaderboardClientTests {
    // MARK: Fixtures

    private static func row(
        name: String? = "model-a",
        score: String? = "1500.5",
        rank: String? = "1",
        category: String? = "overall",
        date: String? = "\"2025-12-01\"",
        cost: String? = "0.25"
    ) -> String {
        let fields: [(String, String?)] = [
            ("model_name", name.map { "\"\($0)\"" }),
            ("score", score),
            ("rank", rank),
            ("category", category.map { "\"\($0)\"" }),
            ("leaderboard_publish_date", date),
            ("cost_per_task_p50", cost)
        ]
        let body = fields.compactMap { key, value in value.map { "\"\(key)\": \($0)" } }
        return rowElement("{\(body.joined(separator: ", "))}")
    }

    /// One element of `rows` whose `row` is the given raw JSON.
    private static func rowElement(_ rawRow: String) -> String {
        "{\"row_idx\": 0, \"row\": \(rawRow), \"truncated_cells\": []}"
    }

    /// What `row(name:)` gives with the default columns, except the ones given.
    private static func entry(
        _ name: String,
        rank: Int = 1,
        date: String? = "2025-12-01",
        cost: Double? = 0.25
    ) -> ArenaLeaderboardEntry {
        ArenaLeaderboardEntry(
            modelName: name,
            organization: nil,
            score: 1500.5,
            scoreInterval: nil,
            rank: rank,
            publishDate: date,
            costPerTask: cost
        )
    }

    private static func page(total: Int, rows: [String]) -> Data {
        Data("{\"rows\": [\(rows.joined(separator: ", "))], \"num_rows_total\": \(total)}".utf8)
    }

    private static func ok(_ data: Data) -> (status: Int, body: Data) {
        (status: 200, body: data)
    }

    // MARK: One page

    @Test
    func aValidPageGivesItsOverallRowsAndTheTotal() throws {
        let data = Self.page(total: 250, rows: [
            Self.row(name: "model-a", score: "1500.5", rank: "1", date: "\"2025-12-01\"", cost: "0.25"),
            Self.row(name: "model-b (high)", score: "1400", rank: "2", date: "\"2025-11-30\"", cost: "1")
        ])

        let page = try ArenaLeaderboardClient.entries(fromPage: data)

        #expect(page.total == 250)
        #expect(page.entries == [
            ArenaLeaderboardEntry(
                modelName: "model-a",
                organization: nil,
                score: 1500.5,
                scoreInterval: nil,
                rank: 1,
                publishDate: "2025-12-01",
                costPerTask: 0.25
            ),
            ArenaLeaderboardEntry(
                modelName: "model-b (high)",
                organization: nil,
                score: 1400,
                scoreInterval: nil,
                rank: 2,
                publishDate: "2025-11-30",
                costPerTask: 1
            )
        ])
    }

    @Test
    func aScoreKeepsItsSignAndItsFraction() throws {
        let data = Self.page(total: 4, rows: [
            Self.row(name: "fraction", score: "1234.5678"),
            Self.row(name: "negative", score: "-37.125"),
            Self.row(name: "small", score: "0.0009765625"),
            Self.row(name: "zero", score: "0")
        ])

        let entries = try ArenaLeaderboardClient.entries(fromPage: data).entries

        #expect(entries.map(\.score) == [1234.5678, -37.125, 0.0009765625, 0])
    }

    @Test
    func onlyTheOverallCategoryIsKept() throws {
        let data = Self.page(total: 4, rows: [
            Self.row(name: "kept", category: "overall"),
            Self.row(name: "coding", category: "coding"),
            Self.row(name: "case", category: "Overall"),
            Self.row(name: "no-category", category: nil)
        ])

        let page = try ArenaLeaderboardClient.entries(fromPage: data)

        #expect(page.entries.map(\.modelName) == ["kept"])
        // The total counts every row of the split, not the ones kept.
        #expect(page.total == 4)
    }

    @Test
    func rowsWithoutAModelNameOrAScoreAreSkippedWithoutAnError() throws {
        let data = Self.page(total: 7, rows: [
            Self.row(name: nil),
            Self.row(name: "   "),
            Self.row(name: "no-score", score: nil),
            Self.row(name: "text-score", score: "\"high\""),
            "{\"row_idx\": 4}",
            "{\"row_idx\": 5, \"row\": 12}",
            Self.row(name: " kept ")
        ])

        let page = try ArenaLeaderboardClient.entries(fromPage: data)

        #expect(page.entries.map(\.modelName) == ["kept"])
    }

    @Test
    func theOptionalColumnsMayBeMissingOrNull() throws {
        let data = Self.page(total: 3, rows: [
            Self.row(name: "bare", rank: nil, date: nil, cost: nil),
            Self.row(name: "nulls", rank: "null", date: "null", cost: "null"),
            Self.row(name: "float-rank", rank: "3.0", date: "\"  \"")
        ])

        let entries = try ArenaLeaderboardClient.entries(fromPage: data).entries

        #expect(entries.map(\.modelName) == ["bare", "nulls", "float-rank"])
        #expect(entries.map(\.rank) == [0, 0, 3])
        #expect(entries.map(\.publishDate) == [nil, nil, nil])
        #expect(entries.map(\.costPerTask) == [nil, nil, 0.25])
    }

    @Test
    func aSecondaryColumnOfTheWrongTypeKeepsTheRowAndItsOtherColumns() throws {
        let data = Self.page(total: 11, rows: [
            Self.row(name: "text-rank", rank: "\"3\""),
            Self.row(name: "bool-rank", rank: "true"),
            Self.row(name: "list-rank", rank: "[1]"),
            Self.row(name: "object-rank", rank: "{\"n\": 1}"),
            Self.row(name: "fraction-rank", rank: "2.5"),
            Self.row(name: "huge-rank", rank: "1e30"),
            Self.row(name: "number-date", date: "20251201"),
            Self.row(name: "list-date", date: "[\"2025-12-01\"]"),
            Self.row(name: "text-cost", cost: "\"cheap\""),
            Self.row(name: "object-cost", cost: "{}"),
            Self.row(name: "all-wrong", rank: "[]", date: "false", cost: "\"free\"")
        ])

        let entries = try ArenaLeaderboardClient.entries(fromPage: data).entries

        #expect(entries == [
            Self.entry("text-rank", rank: 0),
            Self.entry("bool-rank", rank: 0),
            Self.entry("list-rank", rank: 0),
            Self.entry("object-rank", rank: 0),
            Self.entry("fraction-rank", rank: 0),
            Self.entry("huge-rank", rank: 0),
            Self.entry("number-date", date: nil),
            Self.entry("list-date", date: nil),
            Self.entry("text-cost", cost: nil),
            Self.entry("object-cost", cost: nil),
            Self.entry("all-wrong", rank: 0, date: nil, cost: nil)
        ])
    }

    @Test
    func theOrganizationAndTheIntervalOfTheScoreAreRead() throws {
        func row(_ columns: String) -> String {
            Self.rowElement(#"{"model_name": "m", "score": 0.13, "category": "overall", \#(columns)}"#)
        }
        let data = Self.page(total: 5, rows: [
            row(#""organization": "openai", "score_ci_lower": 0.12, "score_ci_upper": 0.14"#),
            row(#""organization": " ", "score_ci_lower": 0.12"#),
            row(#""organization": null, "score_ci_lower": null, "score_ci_upper": 0.14"#),
            row(#""organization": 7, "score_ci_lower": "low", "score_ci_upper": 0.14"#),
            row(#""score_ci_lower": 0.14, "score_ci_upper": 0.12"#)
        ])

        let entries = try ArenaLeaderboardClient.entries(fromPage: data).entries

        #expect(entries.map(\.organization) == ["openai", nil, nil, nil, nil])
        #expect(entries.map(\.scoreInterval) == [0.12...0.14, nil, nil, nil, nil])
    }

    @Test
    func aRowWithOnlyTheDeterminingColumnsIsKept() throws {
        let data = Self.page(total: 1, rows: [
            Self.rowElement(#"{"model_name": "bare", "score": 1500.5, "category": "overall"}"#)
        ])

        let entries = try ArenaLeaderboardClient.entries(fromPage: data).entries

        #expect(entries == [Self.entry("bare", rank: 0, date: nil, cost: nil)])
    }

    @Test(arguments: [
        #"{"model_name": 7, "score": 1500, "category": "overall"}"#,
        #"{"model_name": ["m"], "score": 1500, "category": "overall"}"#,
        #"{"model_name": null, "score": 1500, "category": "overall"}"#,
        #"{"score": 1500, "category": "overall"}"#,
        #"{"model_name": "m", "score": "1500", "category": "overall"}"#,
        #"{"model_name": "m", "score": null, "category": "overall"}"#,
        #"{"model_name": "m", "score": {}, "category": "overall"}"#,
        #"{"model_name": "m", "category": "overall"}"#,
        #"{"model_name": "m", "score": 1500, "category": 1}"#,
        #"{"model_name": "m", "score": 1500, "category": ["overall"]}"#,
        #"{"model_name": "m", "score": 1500, "category": null}"#,
        #"{"model_name": "m", "score": 1500}"#
    ])
    func aDeterminingColumnThatIsMissingOrOfTheWrongTypeStillSkipsTheRow(fields: String) throws {
        let data = Self.page(total: 3, rows: [
            Self.row(name: "first"),
            Self.rowElement(fields),
            Self.row(name: "last")
        ])

        let page = try ArenaLeaderboardClient.entries(fromPage: data)

        #expect(page.entries.map(\.modelName) == ["first", "last"])
    }

    @Test(arguments: [
        "null",
        "12",
        "1.5",
        "true",
        "\"text\"",
        "[]",
        "[1, 2]",
        #"[{"row": {"model_name": "nested", "score": 1, "category": "overall"}}]"#,
        "{}",
        #"{"row": null}"#,
        #"{"row": 12}"#,
        #"{"row": true}"#,
        #"{"row": "text"}"#,
        #"{"row": []}"#
    ])
    func anElementOfRowsThatIsNotARowObjectIsSkippedAndTheOthersAreKept(element: String) throws {
        let data = Self.page(total: 3, rows: [
            Self.row(name: "first"),
            element,
            Self.row(name: "last")
        ])

        let page = try ArenaLeaderboardClient.entries(fromPage: data)

        #expect(page.entries.map(\.modelName) == ["first", "last"])
        #expect(page.total == 3)
    }

    @Test(arguments: [
        "not json",
        "",
        "[]",
        "{}",
        "{\"rows\": []}",
        "{\"num_rows_total\": 3}",
        "{\"rows\": {}, \"num_rows_total\": 3}",
        "{\"rows\": [], \"num_rows_total\": \"3\"}"
    ])
    func aBodyThatIsNotTheExpectedJSONThrows(body: String) {
        #expect(throws: ArenaLeaderboardError.invalidJSON) {
            try ArenaLeaderboardClient.entries(fromPage: Data(body.utf8))
        }
    }

    @Test
    func aPageWithZeroRowsIsEmptyAndNotAnError() throws {
        let page = try ArenaLeaderboardClient.entries(fromPage: Self.page(total: 0, rows: []))

        #expect(page.entries.isEmpty)
        #expect(page.total == 0)
    }

    // MARK: All pages

    @Test
    func thePageURLIsTheDocumentedOneForEachOffset() throws {
        let base = "https://datasets-server.huggingface.co/rows"
            + "?dataset=lmarena-ai/leaderboard-dataset&config=agent&split=latest"

        #expect(try ArenaLeaderboardClient.pageURL(offset: 0).absoluteString == base + "&offset=0&length=100")
        #expect(try ArenaLeaderboardClient.pageURL(offset: 900).absoluteString == base + "&offset=900&length=100")
    }

    @Test
    func theFirstRequestIsTheDocumentedGETAndTheOffsetGrowsByThePageLength() async throws {
        var urls: [String] = []

        let entries = try await ArenaLeaderboardClient.collectLeaderboard { url in
            urls.append(url.absoluteString)
            return Self.ok(Self.page(total: 250, rows: [Self.row(name: "model-\(urls.count)")]))
        }

        let base = "https://datasets-server.huggingface.co/rows"
            + "?dataset=lmarena-ai/leaderboard-dataset&config=agent&split=latest"
        #expect(urls == [
            base + "&offset=0&length=100",
            base + "&offset=100&length=100",
            base + "&offset=200&length=100"
        ])
        #expect(entries.map(\.modelName) == ["model-1", "model-2", "model-3"])
    }

    @Test
    func theOffsetDoesNotDependOnTheRowsTheFilterKept() async throws {
        var offsets: [String] = []

        _ = try await ArenaLeaderboardClient.collectLeaderboard { url in
            offsets.append(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "offset" }?.value ?? "")
            // Every row of the page is dropped except the first page's one.
            return Self.ok(Self.page(total: 201, rows: [
                Self.row(name: offsets.count == 1 ? "kept" : "dropped", category: offsets.count == 1 ? "overall" : "coding")
            ]))
        }

        #expect(offsets == ["0", "100", "200"])
    }

    @Test
    func aSinglePageEndsTheLoopWhenTheTotalIsReached() async throws {
        var requests = 0

        let entries = try await ArenaLeaderboardClient.collectLeaderboard { _ in
            requests += 1
            return Self.ok(Self.page(total: 100, rows: [Self.row()]))
        }

        #expect(requests == 1)
        #expect(entries.count == 1)
    }

    @Test
    func atMostTenPagesAreRead() async throws {
        var requests = 0

        let entries = try await ArenaLeaderboardClient.collectLeaderboard { _ in
            requests += 1
            return Self.ok(Self.page(total: 100_000, rows: [Self.row()]))
        }

        #expect(requests == ArenaLeaderboardClient.maximumPages)
        #expect(requests == 10)
        #expect(entries.count == 10)
    }

    @Test(arguments: [301, 404, 429, 503])
    func aNon2xxAnswerThrowsItsCode(status: Int) async {
        var requests = 0

        await #expect(throws: ArenaLeaderboardError.httpStatus(status)) {
            try await ArenaLeaderboardClient.collectLeaderboard { _ in
                requests += 1
                return (status: status, body: Self.page(total: 1, rows: [Self.row()]))
            }
        }

        #expect(requests == 1)
        #expect(ArenaLeaderboardError.httpStatus(status).localizedDescription.contains("\(status)"))
    }

    @Test
    func aLaterPageThatFailsFailsTheWholeDownload() async {
        var requests = 0

        await #expect(throws: ArenaLeaderboardError.httpStatus(500)) {
            try await ArenaLeaderboardClient.collectLeaderboard { _ in
                requests += 1
                guard requests == 1 else { return (status: 500, body: Data()) }
                return Self.ok(Self.page(total: 300, rows: [Self.row()]))
            }
        }
    }

    @Test
    func aLeaderboardWithoutUsableRowsIsAnError() async {
        await #expect(throws: ArenaLeaderboardError.emptyLeaderboard) {
            try await ArenaLeaderboardClient.collectLeaderboard { _ in
                Self.ok(Self.page(total: 0, rows: []))
            }
        }
        await #expect(throws: ArenaLeaderboardError.emptyLeaderboard) {
            try await ArenaLeaderboardClient.collectLeaderboard { _ in
                Self.ok(Self.page(total: 1, rows: [Self.row(category: "coding")]))
            }
        }
    }

    @Test
    func aBodyThatIsNotJSONFailsTheDownload() async {
        await #expect(throws: ArenaLeaderboardError.invalidJSON) {
            try await ArenaLeaderboardClient.collectLeaderboard { _ in
                Self.ok(Data("<html>".utf8))
            }
        }
    }

    @Test
    func aTransportFailureIsRethrownAsItIs() async {
        struct Offline: Error, Equatable {}

        await #expect(throws: Offline()) {
            try await ArenaLeaderboardClient.collectLeaderboard { _ in
                throw Offline()
            }
        }
    }

    @Test
    func aLeaderboardWhoseRowsHaveUnreadableMetadataIsNotEmpty() async throws {
        let entries = try await ArenaLeaderboardClient.collectLeaderboard { _ in
            Self.ok(Self.page(total: 2, rows: [
                Self.row(name: "a", rank: "\"1\"", date: "7", cost: "[]"),
                Self.row(name: "b", rank: "null", date: "null", cost: "null")
            ]))
        }

        #expect(entries == [
            Self.entry("a", rank: 0, date: nil, cost: nil),
            Self.entry("b", rank: 0, date: nil, cost: nil)
        ])
    }

    @Test
    func theErrorsHaveADescriptionThatSaysWhy() {
        #expect(ArenaLeaderboardError.httpStatus(503).errorDescription?.contains("503") == true)
        #expect(ArenaLeaderboardError.invalidJSON.errorDescription?.contains("JSON") == true)
        // A URL that cannot be built is not reported as a body that is not JSON.
        #expect(ArenaLeaderboardError.invalidURL != ArenaLeaderboardError.invalidJSON)
        #expect(ArenaLeaderboardError.invalidURL.errorDescription?.contains("URL") == true)
        #expect(ArenaLeaderboardError.invalidURL.errorDescription?.contains("JSON") == false)
        #expect(ArenaLeaderboardError.emptyLeaderboard.errorDescription?.isEmpty == false)
    }
}
