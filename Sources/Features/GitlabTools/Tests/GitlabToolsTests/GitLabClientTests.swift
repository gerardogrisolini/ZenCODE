import Foundation
import Testing
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GitlabTools

@Suite
struct GitLabClientTests {
    private func client(
        _ transport: FakeTransport,
        url: String = "https://gitlab.com",
        token: String? = Fixture.secret
    ) throws -> GitLabClient {
        GitLabClient(
            instance: try GitLabInstance.parse(url),
            token: token.map { GitLabToken(value: $0, source: .projectBinding) },
            transport: transport
        )
    }

    @Test
    func buildsURLsBelowTheAPIRootOfTheInstance() throws {
        let company = try GitLabInstance.parse("https://azienda.it:8443/gitlab")
        let url = try GitLabClient.url(
            instance: company,
            path: "\(GitLabProjectRef.path("team/sub/app").apiPath)/merge_requests",
            query: [("state", "opened"), ("search", "a&b = c+d"), ("labels", "bug,help wanted")]
        )
        #expect(url.absoluteString
            == "https://azienda.it:8443/gitlab/api/v4/projects/team%2Fsub%2Fapp/merge_requests?state=opened&search=a%26b%20%3D%20c%2Bd&labels=bug,help%20wanted")
        #expect(try GitLabClient.url(instance: .gitlabCom, path: "/projects/42", query: []).absoluteString
            == "https://gitlab.com/api/v4/projects/42")
        #expect(try GitLabClient.url(instance: company, root: .graphQL, path: "/graphql", query: []).absoluteString
            == "https://azienda.it:8443/gitlab/api/graphql")

        for path in ["projects", "//evil.example/x", "/projects/../../admin", "/a?b", "/a#b", "/a b", "/a\\b", "/./a"] {
            #expect(throws: GitLabToolsError.self, "\(path)") {
                try GitLabClient.url(instance: .gitlabCom, path: path, query: [])
            }
        }
    }

    @Test
    func requestsCarryTheTokenOnlyToTheBoundInstance() async throws {
        let transport = FakeTransport([.init(body: #"{"id":1}"#)])
        let client = try client(transport, url: "https://azienda.it/gitlab")
        _ = try await client.send(GitLabRequest("POST", "/projects/1/issues", body: .object(["title": .string("T")])))
        let request = transport.requests[0]
        #expect(request.url?.absoluteString == "https://azienda.it/gitlab/api/v4/projects/1/issues")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "ZenCODE-gitlab-tools")
        #expect(Fixture.bodyObject(request)["title"] as? String == "T")

        let anonymous = FakeTransport()
        _ = try await self.client(anonymous, token: nil).send(GitLabRequest("GET", "/projects/1"))
        #expect(anonymous.requests[0].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test
    func redirectsToAnotherHostNeverCarryTheToken() async throws {
        let transport = FakeTransport([
            .init(status: 302, headers: ["Location": "https://storage.example/trace.log?sig=abc"]),
            .init(body: "log line")
        ])
        let response = try await client(transport).send(GitLabRequest("GET", "/projects/1/jobs/9/trace", accept: "text/plain"))
        #expect(response.text == "log line")
        #expect(transport.requests.count == 2)
        #expect(transport.requests[0].value(forHTTPHeaderField: "Authorization") != nil)
        #expect(transport.requests[1].url?.host == "storage.example")
        #expect(transport.requests[1].value(forHTTPHeaderField: "Authorization") == nil)

        // Same host but outside the API, and plain HTTP, are also refused the token.
        let outside = FakeTransport([.init(status: 302, headers: ["Location": "https://gitlab.com/uploads/x"]), .init()])
        _ = try await client(outside).send(GitLabRequest("GET", "/projects/1"))
        #expect(outside.requests[1].value(forHTTPHeaderField: "Authorization") == nil)
        let insecure = FakeTransport([.init(status: 302, headers: ["Location": "http://gitlab.com/api/v4/user"])])
        await #expect(throws: GitLabToolsError.self) {
            try await client(insecure).send(GitLabRequest("GET", "/user"))
        }
        #expect(insecure.requests.count == 1)

        // A redirect that stays inside the API keeps the token.
        let inside = FakeTransport([.init(status: 301, headers: ["Location": "/api/v4/projects/2"]), .init()])
        _ = try await client(inside).send(GitLabRequest("GET", "/projects/1"))
        #expect(inside.requests[1].url?.absoluteString == "https://gitlab.com/api/v4/projects/2")
        #expect(inside.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)")
    }

    @Test
    func paginationFollowsLinkHeadersOfTheInstance() async throws {
        let next = "https://gitlab.com/api/v4/projects/1/issues?id_after=20&pagination=keyset&per_page=2"
        let transport = FakeTransport([
            .init(headers: ["Link": "<\(next)>; rel=\"next\", <https://gitlab.com/api/v4/projects/1/issues?page=1>; rel=\"first\""],
                  body: #"[{"iid":1},{"iid":2}]"#),
            .init(body: #"[{"iid":3}]"#)
        ])
        let result = try await client(transport).collect(
            GitLabRequest("GET", "/projects/1/issues", query: [("per_page", "2")]), limit: 10
        )
        #expect(result.items.count == 3)
        #expect(!result.more)
        #expect(transport.requests[1].url?.absoluteString == next)
        #expect(transport.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)")
    }

    @Test
    func paginationFallsBackToXNextPage() async throws {
        // The Link header points to another host (misconfigured external URL):
        // it is ignored and X-Next-Page drives the next request.
        let transport = FakeTransport([
            .init(headers: ["X-Next-Page": "2", "Link": "<https://internal.example/api/v4/projects/1/issues?page=2>; rel=\"next\""],
                  body: #"[{"iid":1}]"#),
            .init(headers: ["X-Next-Page": "3"], body: #"[{"iid":2}]"#),
            .init(headers: ["X-Next-Page": ""], body: #"[{"iid":3}]"#)
        ])
        let result = try await client(transport).collect(
            GitLabRequest("GET", "/projects/1/issues", query: [("state", "opened"), ("page", "1"), ("per_page", "1")]), limit: 10
        )
        #expect(result.items.compactMap { $0.int("iid") } == [1, 2, 3])
        #expect(!result.more)
        #expect(transport.requests.map { $0.url?.host } == ["gitlab.com", "gitlab.com", "gitlab.com"])
        #expect(transport.requests[1].url?.absoluteString == "https://gitlab.com/api/v4/projects/1/issues?state=opened&per_page=1&page=2")
        #expect(transport.requests[2].url?.query?.hasSuffix("page=3") == true)
    }

    @Test
    func collectStopsAtTheLimitAndReportsMore() async throws {
        let transport = FakeTransport([
            .init(headers: ["X-Next-Page": "2"], body: #"[{"iid":1},{"iid":2}]"#),
            .init(headers: ["X-Next-Page": "3"], body: #"[{"iid":3},{"iid":4}]"#)
        ])
        let result = try await client(transport).collect(GitLabRequest("GET", "/projects/1/issues"), limit: 3)
        #expect(result.items.count == 3)
        #expect(result.more)
        #expect(transport.requests.count == 2)

        let capped = FakeTransport(Array(repeating: .init(headers: ["X-Next-Page": "2"], body: #"[{"iid":1}]"#), count: 5))
        let limited = try await client(capped).collect(GitLabRequest("GET", "/projects/1/issues"), limit: 100, maxPages: 2)
        #expect(capped.requests.count == 2)
        #expect(limited.more)
    }

    @Test
    func responseHeadersDescribeTheNextPage() {
        func response(_ headers: [String: String]) -> GitLabResponse {
            GitLabResponse(status: 200, headers: headers, data: Data())
        }
        #expect(response(["x-next-page": " 4 "]).nextPageNumber == "4")
        #expect(response(["x-next-page": ""]).nextPageNumber == nil)
        #expect(response(["x-next-page": "abc"]).nextPageNumber == nil)
        #expect(!response([:]).hasNextPage)
        #expect(response(["link": "<https://gitlab.com/api/v4/x?page=2>; rel=\"next\""]).hasNextPage)
        #expect(GitLabClient.nextLink(in: "<https://gitlab.com/api/v4/x?page=1>; rel=\"prev\"") == nil)
    }

    @Test
    func errorsReportStatusAndTheGitLabMessageInEveryShape() async throws {
        func failure(_ status: Int, _ body: String, token: String? = Fixture.secret, headers: [String: String] = [:]) async -> String {
            let transport = FakeTransport([.init(status: status, headers: headers, body: body)])
            do {
                _ = try await client(transport, token: token).send(GitLabRequest("GET", "/projects/1"))
                return "no error"
            } catch {
                return error.localizedDescription
            }
        }
        let notFound = await failure(404, #"{"message":"404 Project Not Found"}"#)
        #expect(notFound.contains("HTTP 404"))
        #expect(notFound.contains("404 Project Not Found"))
        #expect(notFound.contains("https://gitlab.com"))

        let validation = await failure(400, #"{"message":{"title":["can't be blank"],"source_branch":["is invalid"]}}"#)
        #expect(validation.contains("HTTP 400"))
        #expect(validation.contains("title: can't be blank"))
        #expect(validation.contains("source_branch: is invalid"))

        let list = await failure(409, #"{"message":["Branch cannot be merged"]}"#)
        #expect(list.contains("Branch cannot be merged"))

        let scope = await failure(403, #"{"error":"insufficient_scope","error_description":"The request requires higher privileges"}"#)
        #expect(scope.contains("insufficient_scope"))
        #expect(scope.contains("higher privileges"))
        #expect(scope.contains("scope"))

        let anonymous = await failure(401, #"{"message":"401 Unauthorized"}"#, token: nil)
        #expect(anonymous.contains("HTTP 401"))
        #expect(anonymous.contains("gitlab.setup"))

        let limited = await failure(429, #"{"message":"Retry later"}"#, headers: ["Retry-After": "30"])
        #expect(limited.contains("Retry after 30 seconds"))

        let html = await failure(502, "<html><body>Bad gateway</body></html>")
        #expect(html.contains("HTTP 502"))
        #expect(!html.contains("<html>"))

        let leaking = await failure(401, #"{"message":"bad token \#(Fixture.secret)"}"#)
        #expect(!leaking.contains(Fixture.secret))
        #expect(leaking.contains("[redacted]"))
    }
}
