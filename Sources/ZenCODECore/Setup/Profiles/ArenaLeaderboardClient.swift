//
//  ArenaLeaderboardClient.swift
//  ZenCODE
//
//  Downloads the Arena agent leaderboard that "Assign from Arena ranking" uses.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// One `overall` row of the Arena agent leaderboard.
struct ArenaLeaderboardEntry: Equatable, Sendable {
    /// The Arena model name, with the thinking level in a final parenthesis
    /// when the row is for one, such as `claude-opus-4-5-20251101 (high)`.
    let modelName: String
    /// Who makes the model, such as `openai`.
    let organization: String?
    let score: Double
    /// `score_ci_lower`…`score_ci_upper`: the margin of error of the score.
    let scoreInterval: ClosedRange<Double>?
    let rank: Int
    /// `leaderboard_publish_date` as the server writes it.
    let publishDate: String?
    /// `cost_per_task_p50`: what a task costs at the median.
    let costPerTask: Double?
}

/// Why the Arena leaderboard could not be used. The description is what the
/// setup shows after `Arena ranking unavailable:`.
enum ArenaLeaderboardError: LocalizedError, Equatable {
    case httpStatus(Int)
    case invalidURL
    case invalidJSON
    case emptyLeaderboard

    var errorDescription: String? {
        switch self {
        case let .httpStatus(status):
            return "the Arena leaderboard server answered HTTP \(status)"
        case .invalidURL:
            return "the Arena leaderboard request URL could not be built"
        case .invalidJSON:
            return "the Arena leaderboard response is not valid JSON"
        case .emptyLeaderboard:
            return "the Arena agent leaderboard has no ranked models"
        }
    }
}

/// Reads the public Arena agent leaderboard from the Hugging Face datasets
/// server. The request is a plain GET with no credentials, and nothing is
/// cached: every call downloads the leaderboard again.
///
/// The data is the Arena agent leaderboard (arena.ai), licensed CC BY 4.0.
struct ArenaLeaderboardClient: Sendable {
    /// Rows asked for in each request; the offset advances by this much
    /// whatever the filter keeps.
    static let pageLength = 100
    /// A leaderboard longer than this many pages is read only up to there.
    static let maximumPages = 10
    private static let timeout = Duration.seconds(30)

    private let transport: RemoteTransportCore

    init(transport: RemoteTransportCore = RemoteTransportCore()) {
        self.transport = transport
    }

    /// The `overall` rows of the whole leaderboard, in server order. Throws an
    /// ``ArenaLeaderboardError`` for a request URL that cannot be built, a
    /// non-2xx answer, a body that is not the expected JSON, or a leaderboard
    /// with no usable row; a transport failure is rethrown as it is.
    func fetchAgentLeaderboard() async throws -> [ArenaLeaderboardEntry] {
        try await Self.collectLeaderboard { [transport] url in
            let response = try await transport.sendRequest(
                RemoteHTTPStreamingRequest(url: url, timeout: Self.timeout)
            )
            return (status: response.status, body: response.body)
        }
    }

    /// The paging loop of ``fetchAgentLeaderboard()``, with the HTTP request
    /// replaced by `fetchPage` so it can run without a network.
    ///
    /// It reads from offset 0 and goes on while the next offset, which grows
    /// by ``pageLength`` per page and not by the rows kept, is below the
    /// `num_rows_total` of the last page, up to ``maximumPages`` pages.
    static func collectLeaderboard(
        fetchPage: (URL) async throws -> (status: Int, body: Data)
    ) async throws -> [ArenaLeaderboardEntry] {
        var entries: [ArenaLeaderboardEntry] = []
        for offset in stride(from: 0, to: maximumPages * pageLength, by: pageLength) {
            let response = try await fetchPage(try pageURL(offset: offset))
            guard (200..<300).contains(response.status) else {
                throw ArenaLeaderboardError.httpStatus(response.status)
            }
            let page = try Self.entries(fromPage: response.body)
            entries.append(contentsOf: page.entries)
            guard offset + pageLength < page.total else { break }
        }
        guard !entries.isEmpty else {
            throw ArenaLeaderboardError.emptyLeaderboard
        }
        return entries
    }

    /// The URL of the page of ``pageLength`` rows that starts at `offset`.
    /// Throws ``ArenaLeaderboardError/invalidURL`` if it cannot be built.
    static func pageURL(offset: Int) throws -> URL {
        guard let url = URL(
            string: "https://datasets-server.huggingface.co/rows"
                + "?dataset=lmarena-ai/leaderboard-dataset&config=agent&split=latest"
                + "&offset=\(offset)&length=\(pageLength)"
        ) else {
            throw ArenaLeaderboardError.invalidURL
        }
        return url
    }

    // MARK: - Decoding

    /// Decodes one page of the datasets server `rows` answer.
    ///
    /// `total` is the `num_rows_total` of the whole split, which counts every
    /// row and not only the ones kept. Of `rows[].row` only the ones with
    /// `category` equal to `overall` and with a `model_name` and a `score` are
    /// kept, in order; the others, and the elements of `rows` that are not
    /// objects, are skipped without an error. The secondary columns (`rank`,
    /// the organization, the interval of the score, the publish date and the
    /// cost) never drop a row: one that is missing, `null` or of an unexpected
    /// type reads as 0 for the rank and as `nil` for the others, and so does an
    /// interval without both ends in order. A body that is not JSON, or that has no `rows` array or no
    /// `num_rows_total`, throws ``ArenaLeaderboardError/invalidJSON``.
    static func entries(
        fromPage data: Data
    ) throws -> (entries: [ArenaLeaderboardEntry], total: Int) {
        let page: Page
        do {
            page = try JSONDecoder().decode(Page.self, from: data)
        } catch {
            throw ArenaLeaderboardError.invalidJSON
        }
        let entries = page.rows.compactMap { $0.fields?.entry }
        return (entries: entries, total: page.total)
    }

    private struct Page: Decodable {
        private enum CodingKeys: String, CodingKey {
            case rows
            case total = "num_rows_total"
        }

        let rows: [Row]
        let total: Int
    }

    /// `rows[]`: an element that is not an object, or whose `row` is not an
    /// object or has a determining column of an unexpected type, has no fields
    /// and is skipped.
    private struct Row: Decodable {
        private enum CodingKeys: String, CodingKey {
            case fields = "row"
        }

        let fields: Fields?

        init(from decoder: any Decoder) throws {
            fields = try? decoder.container(keyedBy: CodingKeys.self)
                .decode(Fields.self, forKey: .fields)
        }
    }

    /// The columns of a leaderboard row that matter here. The determining ones
    /// (`category`, `model_name` and `score`) are strict: one of an unexpected
    /// type makes the row unreadable, which skips it. The secondary ones are
    /// read each on its own, and one of an unexpected type reads as missing.
    private struct Fields: Decodable {
        private enum CodingKeys: String, CodingKey {
            case modelName = "model_name"
            case organization
            case score
            case scoreLower = "score_ci_lower"
            case scoreUpper = "score_ci_upper"
            case rank
            case category
            case publishDate = "leaderboard_publish_date"
            case costPerTask = "cost_per_task_p50"
        }

        let modelName: String?
        let organization: String?
        let score: Double?
        let scoreLower: Double?
        let scoreUpper: Double?
        /// Read as a number so that `3` and `3.0` both work.
        let rank: Double?
        let category: String?
        let publishDate: String?
        let costPerTask: Double?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            modelName = try container.decodeIfPresent(String.self, forKey: .modelName)
            score = try container.decodeIfPresent(Double.self, forKey: .score)
            category = try container.decodeIfPresent(String.self, forKey: .category)
            organization = try? container.decodeIfPresent(String.self, forKey: .organization)
            scoreLower = try? container.decodeIfPresent(Double.self, forKey: .scoreLower)
            scoreUpper = try? container.decodeIfPresent(Double.self, forKey: .scoreUpper)
            rank = try? container.decodeIfPresent(Double.self, forKey: .rank)
            publishDate = try? container.decodeIfPresent(String.self, forKey: .publishDate)
            costPerTask = try? container.decodeIfPresent(Double.self, forKey: .costPerTask)
        }

        /// The row as an entry: only `overall` rows with a model name and a
        /// score. A row with no readable rank gets 0, which nothing reads.
        var entry: ArenaLeaderboardEntry? {
            guard category == "overall",
                  let modelName = modelName?.nilIfBlank,
                  let score else {
                return nil
            }
            var scoreInterval: ClosedRange<Double>?
            if let scoreLower, let scoreUpper, scoreLower <= scoreUpper {
                scoreInterval = scoreLower...scoreUpper
            }
            return ArenaLeaderboardEntry(
                modelName: modelName,
                organization: organization?.nilIfBlank,
                score: score,
                scoreInterval: scoreInterval,
                rank: rank.flatMap { Int(exactly: $0) } ?? 0,
                publishDate: publishDate?.nilIfBlank,
                costPerTask: costPerTask
            )
        }
    }
}
