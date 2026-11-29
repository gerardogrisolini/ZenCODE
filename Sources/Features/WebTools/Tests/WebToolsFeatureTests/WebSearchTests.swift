import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WebToolsFeature
import Testing

private func parameters(
    _ query: String = "swift",
    limit: Int = 10,
    domains: [String] = [],
    timeRange: WebSearchTimeRange? = nil,
    region: String? = nil
) -> WebSearchParameters {
    WebSearchParameters(query: query, limit: limit, domains: domains, timeRange: timeRange, region: region)
}

private func bodyString(of request: URLRequest) -> String {
    request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
}

// MARK: - Request building

@Suite
struct WebSearchRequestBuildingTests {













    @Test
    func searchToolAdvertisesTheNewInputsWithDescriptions() throws {
        let schema = try #require(
            try JSONSerialization.jsonObject(with: Data(WebSearchTool.inputSchema.utf8)) as? [String: Any]
        )
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        #expect(Set(properties.keys) == ["query", "limit", "domains", "timeRange", "region"])
        for (name, property) in properties {
            #expect((property["description"] as? String)?.isEmpty == false, "\(name) needs a description")
        }
        #expect(properties["timeRange"]?["enum"] as? [String] == ["day", "week", "month", "year"])
        #expect(schema["required"] as? [String] == ["query"])
    }
}

// MARK: - Merging, pagination and rendering

@Suite
struct WebSearchPaginationTests {
    private typealias Run = (result: Result<WebSearchOutcome, Error>, requests: [URLRequest])

    private func run(
        _ parameters: WebSearchParameters,
        deadline: ContinuousClock.Instant = ContinuousClock.now + WebToolsSupport.maxSearchDuration,
        responses: [WebSearchPageResponse]
    ) async -> Run {
        struct Unscripted: Error {}
        var requests: [URLRequest] = []
        let result: Result<WebSearchOutcome, Error>
        do {
            let outcome = try await WebToolsSupport.performDuckDuckGoSearch(parameters, timeout: 5, deadline: deadline) { request in
                let index = requests.count
                requests.append(request)
                guard index < responses.count else { throw Unscripted() }
                return responses[index]
            }
            result = .success(outcome)
        } catch {
            result = .failure(error)
        }
        return (result, requests)
    }

    private func ok(_ body: String) -> WebSearchPageResponse {
        WebSearchPageResponse(statusCode: 200, body: body)
    }

    private func botCheckResponse() -> WebSearchPageResponse {
        WebSearchPageResponse(statusCode: 202, body: SearchFixtures.anomalyPage)
    }














}

@Suite
struct WebSearchRenderingTests {
    private func result(_ index: Int, snippet: String = "snippet") -> WebSearchResult {
        WebSearchResult(title: "Title \(index)", url: "https://example.com/\(index)", snippet: snippet)
    }




}
