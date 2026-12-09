import Foundation
import Testing
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GithubTools

@Suite
struct GitHubClientTests {
    private func client(_ transport: FakeTransport = FakeTransport(), token: Bool = true) -> GitHubClient {
        Fixture.runtime(transport, token: token).client
    }

    @Test
    func buildsAuthenticatedRequestWithQueryAndBody() throws {
        let request = try client().urlRequest(for: GitHubRequest(
            "post", "/repos/octo/demo/issues",
            query: [("labels", "bug,help wanted"), ("q", "a&b=c")],
            body: .object(["title": .string("Hello")])
        ))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString
            == "https://api.github.com/repos/octo/demo/issues?labels=bug,help%20wanted&q=a%26b%3Dc")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "ZenCODE-github-tools")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(Fixture.bodyObject(request)["title"] as? String == "Hello")
    }

    @Test
    func anonymousRequestHasNoAuthorizationHeader() throws {
        let request = try client(token: false).urlRequest(for: GitHubRequest("GET", "/repos/octo/demo"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.httpBody == nil)
    }

    @Test(arguments: ["repos/octo/demo", "//evil.example/x", "/repos/../user", "/repos/octo/demo?x=1", "/a b", "/a\\b", "/a#b"])
    func rejectsPathsThatAreNotPlainAPIPaths(path: String) {
        #expect(throws: GitHubToolsError.self) { try GitHubClient.url(path: path, query: []) }
    }

    @Test
    func redirectToAnotherHostDropsTheToken() async throws {
        let transport = FakeTransport([
            .init(status: 302, headers: ["Location": "https://storage.example.net/logs/1?sig=abc"], body: ""),
            .init(status: 200, body: "line one\nline two")
        ])
        let response = try await client(transport).send(GitHubRequest("GET", "/repos/octo/demo/actions/jobs/1/logs"))
        #expect(response.text == "line one\nline two")
        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)")
        #expect(requests[1].url?.host == "storage.example.net")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[1].value(forHTTPHeaderField: "X-GitHub-Api-Version") == nil)
    }

    @Test
    func redirectToPlainHTTPIsRefused() async {
        let transport = FakeTransport([.init(status: 302, headers: ["Location": "http://storage.example.net/x"], body: "")])
        await #expect(throws: GitHubToolsError.self) {
            try await client(transport).send(GitHubRequest("GET", "/repos/octo/demo/actions/jobs/1/logs"))
        }
        #expect(transport.requests.count == 1)
    }

    @Test
    func apiErrorCarriesStatusMessageAndDetails() async {
        let transport = FakeTransport([.init(
            status: 422,
            body: #"{"message":"Validation Failed","errors":[{"resource":"PullRequest","field":"head","code":"invalid"}]}"#
        )])
        do {
            _ = try await client(transport).send(GitHubRequest("POST", "/repos/octo/demo/pulls"))
            Issue.record("Expected an API error.")
        } catch {
            let text = error.localizedDescription
            #expect(text.contains("HTTP 422"))
            #expect(text.contains("Validation Failed"))
            #expect(text.contains("PullRequest head invalid"))
        }
    }

    @Test
    func anonymousForbiddenErrorExplainsSetup() async {
        let transport = FakeTransport([.init(status: 403, body: #"{"message":"Must have admin rights to Repository."}"#)])
        do {
            _ = try await client(transport, token: false).send(GitHubRequest("GET", "/repos/octo/demo/actions/jobs/1/logs"))
            Issue.record("Expected an API error.")
        } catch {
            let text = error.localizedDescription
            #expect(text.contains("HTTP 403"))
            #expect(text.contains("Must have admin rights"))
            #expect(text.contains("github.setup"))
        }
    }

    @Test
    func rejectedTokenNamesItsSourceButNeverItsValue() async {
        let transport = FakeTransport([.init(
            status: 401, body: #"{"message":"Bad credentials for \#(Fixture.secret)"}"#
        )])
        do {
            _ = try await client(transport).send(GitHubRequest("GET", "/user"))
            Issue.record("Expected an API error.")
        } catch {
            let text = error.localizedDescription
            #expect(text.contains("HTTP 401"))
            #expect(text.contains("GH_TOKEN"))
            #expect(!text.contains(Fixture.secret))
            #expect(text.contains("[redacted]"))
        }
    }

    @Test
    func rateLimitErrorIsExplained() async {
        let transport = FakeTransport([.init(
            status: 403,
            headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1796745600"],
            body: #"{"message":"API rate limit exceeded"}"#
        )])
        do {
            _ = try await client(transport, token: false).send(GitHubRequest("GET", "/repos/octo/demo"))
            Issue.record("Expected an API error.")
        } catch {
            #expect(error.localizedDescription.contains("rate limit exhausted"))
            #expect(error.localizedDescription.contains("60 per hour"))
        }
    }

    @Test
    func parsesNextLinkAndCollectsPages() async throws {
        let link = #"<https://api.github.com/repositories/1/pulls?per_page=2&page=2>; rel="next", <https://api.github.com/repositories/1/pulls?per_page=2&page=3>; rel="last""#
        #expect(GitHubClient.nextLink(in: link)?.absoluteString == "https://api.github.com/repositories/1/pulls?per_page=2&page=2")
        #expect(GitHubClient.nextLink(in: #"<https://api.github.com/x?page=1>; rel="prev""#) == nil)

        let transport = FakeTransport([
            .init(headers: ["Link": link], body: "[1,2]"),
            .init(body: "[3,4]")
        ])
        let result = try await client(transport).collect(GitHubRequest("GET", "/repos/octo/demo/pulls"), limit: 3)
        #expect(result.items.count == 3)
        #expect(result.more)
        #expect(transport.requests[1].value(forHTTPHeaderField: "Authorization") != nil)
    }

    @Test
    func paginationLinkOutsideTheAPIHostIsRefused() async {
        await #expect(throws: GitHubToolsError.self) {
            try await client().sendPage(URL(string: "https://evil.example/next")!)
        }
    }
}
