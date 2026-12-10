import FeatureKit
import Foundation
import Testing
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GithubTools

@Suite
struct GitHubToolCatalogTests {
    static let expectedNames = [
        "github.authStatus", "github.setup", "github.repoGet",
        "github.prList", "github.prGet", "github.prCreate", "github.prUpdate", "github.prMerge", "github.prFiles",
        "github.prComment", "github.prReview", "github.prRequestReviewers",
        "github.issueList", "github.issueGet", "github.issueCreate", "github.issueUpdate", "github.issueComment",
        "github.workflowList", "github.runList", "github.runGet", "github.jobLogs", "github.runRerun",
        "github.runCancel", "github.workflowDispatch", "github.artifactList",
        "github.releaseList", "github.releaseGet", "github.releaseCreate", "github.releaseUpdate",
        "github.api"
    ]

    static let expectedMutating: Set<String> = [
        "github.prCreate", "github.prUpdate", "github.prMerge", "github.prComment", "github.prReview",
        "github.prRequestReviewers", "github.issueCreate", "github.issueUpdate", "github.issueComment",
        "github.runRerun", "github.runCancel", "github.workflowDispatch", "github.releaseCreate", "github.releaseUpdate"
    ]

    @Test
    func catalogExposesExactlyTheExpectedTools() {
        #expect(GitHubToolCatalog.tools.map(\.descriptor.name) == Self.expectedNames)
        #expect(GitHubToolCatalog.specs.map(\.name) == Self.expectedNames)
        #expect(Set(GitHubToolCatalog.specs.filter(\.mutating).map(\.name)) == Self.expectedMutating)
    }

    @Test
    func noToolUsesTheExecutePresentationKind() {
        for tool in GitHubToolCatalog.tools {
            #expect(tool.descriptor.presentation?.kind != .execute, "\(tool.descriptor.name)")
            #expect(tool.descriptor.presentation?.isSemanticallyValid == true, "\(tool.descriptor.name)")
        }
        for spec in GitHubToolCatalog.specs where spec.mutating {
            #expect(spec.kind == .other, "\(spec.name)")
        }
    }

    @Test
    func schemasAreValidAndMutatingToolsDocumentTheConfirmGate() throws {
        for spec in GitHubToolCatalog.specs {
            let schema = try #require(
                try JSONSerialization.jsonObject(with: Data(spec.inputSchema.utf8)) as? [String: Any], "\(spec.name)"
            )
            let properties = try #require(schema["properties"] as? [String: Any], "\(spec.name)")
            for name in spec.required { #expect(properties[name] != nil, "\(spec.name) requires \(name)") }
            let gated = spec.mutating || spec.name == "github.api"
            #expect((properties["confirm"] != nil) == gated, "\(spec.name)")
            #expect(spec.description.contains("confirm=true") == gated, "\(spec.name)")
            #expect(spec.description.contains("explicit approval") == gated, "\(spec.name)")
            #expect(properties["token"] == nil, "\(spec.name)")
        }
    }

    @Test
    func argumentsAcceptSnakeCaseAndStringifiedValues() {
        let args = Fixture.args(#"{"run_id":"42","failedOnly":"true","labels":"bug, help wanted","reviewers":["a"," "],"body":""}"#)
        #expect(args.int("runId") == 42)
        #expect(args.bool("failedOnly") == true)
        #expect(args.strings("labels") == ["bug", "help wanted"])
        #expect(args.strings("reviewers") == ["a"])
        #expect(args.text("body") == "")
        #expect(args.string("body") == nil)
        #expect(Fixture.args("{}").limit == 30)
        #expect(Fixture.args(#"{"limit":500,"page":0}"#).limit == 100)
        #expect(Fixture.args(#"{"limit":500,"page":0}"#).page == 1)
    }
}

@Suite
struct GitHubMutationGateTests {
    @Test
    func mutatingToolsRefuseWithoutConfirmAndSendNothing() async {
        let cases: [(any GitHubTool, String)] = [
            (GitHubPRCreateTool(), #"{"title":"T","head":"f"}"#),
            (GitHubPRMergeTool(), #"{"number":1}"#),
            (GitHubPRMergeTool(), #"{"number":1,"confirm":false}"#),
            (GitHubIssueCommentTool(), #"{"number":1,"body":"hi","confirm":"no"}"#),
            (GitHubRunRerunTool(), #"{"runId":5}"#),
            (GitHubRunCancelTool(), #"{"runId":5}"#),
            (GitHubWorkflowDispatchTool(), #"{"workflow":"ci.yml"}"#),
            (GitHubReleaseCreateTool(), #"{"tag":"v1"}"#),
            (GitHubAPITool(), #"{"method":"DELETE","path":"/repos/octo/demo"}"#),
            (GitHubAPITool(), #"{"method":"post","path":"/graphql","body":{"query":"{viewer{login}}"}}"#)
        ]
        for (tool, arguments) in cases {
            let transport = FakeTransport()
            do {
                _ = try await tool.execute(Fixture.args(arguments), runtime: Fixture.runtime(transport))
                Issue.record("Expected \(type(of: tool)) to refuse without confirm.")
            } catch {
                #expect(error.localizedDescription.contains("requires confirm=true"), "\(type(of: tool))")
                #expect(error.localizedDescription.contains("explicit approval"), "\(type(of: tool))")
            }
            #expect(transport.requests.isEmpty, "\(type(of: tool)) must not touch the network")
        }
    }

    @Test
    func confirmedMutationWithoutTokenExplainsSetupAndSendsNothing() async {
        let transport = FakeTransport()
        do {
            _ = try await GitHubIssueCreateTool().execute(
                Fixture.args(#"{"title":"T","confirm":true}"#), runtime: Fixture.runtime(transport, token: false)
            )
            Issue.record("Expected an authentication error.")
        } catch {
            #expect(error as? GitHubToolsError == .authenticationRequired(tool: "github.issueCreate"))
            #expect(error.localizedDescription.contains("github.setup"))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test
    func jobLogsWithoutTokenExplainsSetupAndSendsNothing() async {
        let transport = FakeTransport()
        await #expect(throws: GitHubToolsError.authenticationRequired(tool: "github.jobLogs")) {
            try await GitHubJobLogsTool().execute(Fixture.args(#"{"jobId":9}"#), runtime: Fixture.runtime(transport, token: false))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test
    func readOnlyToolsWorkAnonymouslyWithoutConfirm() async throws {
        let transport = FakeTransport([.init(body: "[]")])
        let output = try await GitHubPRListTool().execute(GHArgs(), runtime: Fixture.runtime(transport, token: false))
        #expect(output == "Pull requests in octo/demo: none match.")
        #expect(transport.requests.count == 1)
        #expect(transport.requests[0].value(forHTTPHeaderField: "Authorization") == nil)
    }
}

@Suite
struct GitHubToolRequestTests {
    @Test
    func prCreateFillsTheDefaultBaseAndPostsTheBody() async throws {
        let transport = FakeTransport([
            .init(body: #"{"default_branch":"main"}"#),
            .init(status: 201, body: #"{"number":8,"state":"open","title":"T","html_url":"https://github.com/octo/demo/pull/8","user":{"login":"ann"},"head":{"label":"octo:f"},"base":{"ref":"main"}}"#)
        ])
        let output = try await GitHubPRCreateTool().execute(
            Fixture.args(#"{"title":"T","head":"f","body":"Text","draft":true,"confirm":true}"#),
            runtime: Fixture.runtime(transport)
        )
        #expect(output.hasPrefix("Created pull request #8 in octo/demo: https://github.com/octo/demo/pull/8"))
        let post = transport.requests[1]
        #expect(post.httpMethod == "POST")
        #expect(post.url?.path == "/repos/octo/demo/pulls")
        let body = Fixture.bodyObject(post)
        #expect(body["base"] as? String == "main")
        #expect(body["head"] as? String == "f")
        #expect(body["draft"] as? Bool == true)
        #expect(body["confirm"] == nil)
    }

    @Test
    func prMergeSendsMethodTitleAndExpectedSha() async throws {
        let transport = FakeTransport([.init(body: #"{"merged":true,"sha":"deadbeef"}"#)])
        let output = try await GitHubPRMergeTool().execute(
            Fixture.args(#"{"number":4,"method":"SQUASH","commitTitle":"One","sha":"abc","repo":"other/proj","confirm":true}"#),
            runtime: Fixture.runtime(transport)
        )
        #expect(output == "Merged pull request #4 in other/proj (squash): deadbeef")
        let request = transport.requests[0]
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.path == "/repos/other/proj/pulls/4/merge")
        let body = Fixture.bodyObject(request)
        #expect(body["merge_method"] as? String == "squash")
        #expect(body["commit_title"] as? String == "One")
        #expect(body["sha"] as? String == "abc")
    }

    @Test
    func prReviewValidatesAndEncodesInlineComments() async throws {
        let transport = FakeTransport([.init(body: #"{"state":"CHANGES_REQUESTED","html_url":"u"}"#)])
        _ = try await GitHubPRReviewTool().execute(
            Fixture.args(#"{"number":2,"event":"request_changes","body":"Fix","comments":[{"path":"a.swift","line":10,"body":"Here","start_line":8}],"confirm":true}"#),
            runtime: Fixture.runtime(transport)
        )
        let body = Fixture.bodyObject(transport.requests[0])
        #expect(body["event"] as? String == "REQUEST_CHANGES")
        let comment = try #require((body["comments"] as? [[String: Any]])?.first)
        #expect(comment["path"] as? String == "a.swift")
        #expect(comment["line"] as? Int == 10)
        #expect(comment["start_line"] as? Int == 8)
        #expect(comment["side"] as? String == "RIGHT")

        let untouched = FakeTransport()
        await #expect(throws: GitHubToolsError.self) {
            try await GitHubPRReviewTool().execute(
                Fixture.args(#"{"number":2,"event":"COMMENT","comments":[{"path":"a.swift","body":"no line"}],"confirm":true}"#),
                runtime: Fixture.runtime(untouched)
            )
        }
        await #expect(throws: GitHubToolsError.missingArgument("body")) {
            try await GitHubPRReviewTool().execute(
                Fixture.args(#"{"number":2,"event":"REQUEST_CHANGES","confirm":true}"#), runtime: Fixture.runtime(untouched)
            )
        }
        #expect(untouched.requests.isEmpty)
    }

    @Test
    func runListBuildsFiltersAndWorkflowPath() async throws {
        let transport = FakeTransport([.init(
            headers: ["Link": #"<https://api.github.com/x?page=2>; rel="next""#],
            body: #"{"total_count":57,"workflow_runs":[{"id":1,"name":"CI","run_number":3,"status":"completed","conclusion":"failure","head_branch":"main","event":"push","head_sha":"0123456789","created_at":"2026-12-08T09:00:00Z","display_title":"x"}]}"#
        )])
        let output = try await GitHubRunListTool().execute(
            Fixture.args(#"{"workflow":"ci.yml","branch":"main","status":"failure","event":"push","limit":5}"#),
            runtime: Fixture.runtime(transport)
        )
        let url = try #require(transport.requests[0].url)
        #expect(url.path == "/repos/octo/demo/actions/workflows/ci.yml/runs")
        let query = try #require(url.query)
        for item in ["per_page=5", "page=1", "branch=main", "status=failure", "event=push"] { #expect(query.contains(item)) }
        #expect(output.hasPrefix("Workflow runs in octo/demo (1 of 57, page 1):\nrun 1 [completed/failure] CI #3"))
        #expect(output.hasSuffix("More results available: pass page=2."))
    }

    @Test
    func runRerunChoosesTheEndpoint() async throws {
        let transport = FakeTransport([.init(status: 201), .init(status: 201)])
        _ = try await GitHubRunRerunTool().execute(Fixture.args(#"{"runId":7,"failedOnly":true,"confirm":true}"#), runtime: Fixture.runtime(transport))
        _ = try await GitHubRunRerunTool().execute(Fixture.args(#"{"runId":7,"confirm":true}"#), runtime: Fixture.runtime(transport))
        #expect(transport.requests[0].url?.path == "/repos/octo/demo/actions/runs/7/rerun-failed-jobs")
        #expect(transport.requests[1].url?.path == "/repos/octo/demo/actions/runs/7/rerun")
        #expect(transport.requests.allSatisfy { $0.httpMethod == "POST" })
    }

    @Test
    func workflowDispatchSendsRefAndStringInputs() async throws {
        let transport = FakeTransport([.init(status: 204, body: "")])
        _ = try await GitHubWorkflowDispatchTool().execute(
            Fixture.args(#"{"workflow":"release.yml","ref":"v1","inputs":{"dry":true,"count":3,"name":"x"},"confirm":true}"#),
            runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests[0].url?.path == "/repos/octo/demo/actions/workflows/release.yml/dispatches")
        let body = Fixture.bodyObject(transport.requests[0])
        #expect(body["ref"] as? String == "v1")
        #expect(body["inputs"] as? [String: String] == ["dry": "true", "count": "3", "name": "x"])
    }

    @Test
    func jobLogsFollowsTheRedirectAndReturnsABoundedDigest() async throws {
        let log = (1...400).map { "2026-12-08T10:00:00.0000000Z line \($0)" }.joined(separator: "\n")
            + "\n2026-12-08T10:00:01.0000000Z ##[error]boom"
        let transport = FakeTransport([
            .init(status: 302, headers: ["Location": "https://logs.example.net/job/9"], body: ""),
            .init(body: log)
        ])
        let output = try await GitHubJobLogsTool().execute(
            Fixture.args(#"{"jobId":9,"tail":3,"maxBytes":1000}"#), runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests[0].url?.path == "/repos/octo/demo/actions/jobs/9/logs")
        #expect(transport.requests[1].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(output.hasPrefix("Job 9 in octo/demo. Log: 401 lines"))
        #expect(output.contains("401: ##[error]boom"))
        #expect(output.hasSuffix("Last 3 lines:\nline 399\nline 400\n##[error]boom"))
        #expect(output.utf8.count < 1_500)
    }

    @Test
    func releaseUpdateResolvesTheTagToAnId() async throws {
        let transport = FakeTransport([
            .init(body: #"{"id":77,"tag_name":"v1/rc"}"#),
            .init(body: #"{"id":77,"tag_name":"v1/rc","name":"New","published_at":"2026-12-01T08:00:00Z","html_url":"u"}"#)
        ])
        _ = try await GitHubReleaseUpdateTool().execute(
            Fixture.args(#"{"tag":"v1/rc","name":"New","draft":false,"confirm":true}"#), runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests[0].url?.absoluteString == "https://api.github.com/repos/octo/demo/releases/tags/v1%2Frc")
        #expect(transport.requests[1].httpMethod == "PATCH")
        #expect(transport.requests[1].url?.path == "/repos/octo/demo/releases/77")
        let body = Fixture.bodyObject(transport.requests[1])
        #expect(body["name"] as? String == "New")
        #expect(body["draft"] as? Bool == false)
    }

    @Test
    func issueListLeavesPullRequestsOut() async throws {
        let transport = FakeTransport([.init(body: #"""
        [{"number":1,"state":"open","title":"Bug","user":{"login":"a"},"comments":0,"updated_at":"2026-12-01T08:00:00Z"},
         {"number":2,"state":"open","title":"PR","pull_request":{"url":"x"}}]
        """#)])
        let output = try await GitHubIssueListTool().execute(Fixture.args(#"{"labels":["bug","p1"]}"#), runtime: Fixture.runtime(transport))
        #expect(output.contains("#1 [open] Bug"))
        #expect(!output.contains("#2"))
        #expect(output.contains("1 pull requests on this page left out"))
        #expect(transport.requests[0].url?.query?.contains("labels=bug,p1") == true)
    }
}

@Suite
struct GitHubAPIToolTests {
    @Test
    func normalizesPathsPlaceholdersAndInlineQueries() throws {
        let repo = GitHubRepository(owner: "octo", name: "demo")!
        let target = try GitHubAPITool.target(path: "https://api.github.com/repos/{owner}/{repo}/contents/My Dir/a.txt?ref=main&x=a%20b") { repo }
        #expect(target.path == "/repos/octo/demo/contents/My%20Dir/a.txt")
        #expect(target.query.map(\.name) == ["ref", "x"])
        #expect(target.query.map(\.value) == ["main", "a b"])
        #expect(try GitHubAPITool.target(path: "user") { repo }.path == "/user")
        #expect(throws: GitHubToolsError.self) { try GitHubAPITool.target(path: "https://evil.example/steal") { repo } }
    }

    @Test
    func getIsReadOnlyAndTruncatesTheBody() async throws {
        let big = "[" + (1...3_000).map { "{\"n\":\($0)}" }.joined(separator: ",") + "]"
        let transport = FakeTransport([.init(headers: ["X-RateLimit-Remaining": "59"], body: big)])
        let output = try await GitHubAPITool().execute(
            Fixture.args(#"{"path":"/repos/{owner}/{repo}/branches","query":{"per_page":100},"maxBytes":1000}"#),
            runtime: Fixture.runtime(transport, token: false)
        )
        #expect(output.hasPrefix("HTTP 200 GET /repos/octo/demo/branches — rate limit remaining 59\n"))
        #expect(output.contains("[truncated: first 1000 of"))
        #expect(output.utf8.count < 1_200)
        #expect(transport.requests[0].url?.query == "per_page=100")
        #expect(transport.requests[0].httpBody == nil)
    }

    @Test
    func confirmedWriteSendsTheBody() async throws {
        let transport = FakeTransport([.init(status: 201, body: #"{"id":1}"#)])
        let output = try await GitHubAPITool().execute(
            Fixture.args(#"{"method":"POST","path":"/repos/octo/demo/labels","body":{"name":"bug","color":"ff0000"},"confirm":true}"#),
            runtime: Fixture.runtime(transport)
        )
        #expect(output.hasPrefix("HTTP 201 POST /repos/octo/demo/labels"))
        #expect(transport.requests[0].httpMethod == "POST")
        #expect(Fixture.bodyObject(transport.requests[0])["name"] as? String == "bug")
    }

    @Test
    func paginateMergesArraysAndObjectMembers() async throws {
        #expect(GitHubAPITool.merge([Fixture.json("[1]"), Fixture.json("[2,3]")]) == Fixture.json("[1,2,3]"))
        #expect(GitHubAPITool.merge([Fixture.json(#"{"total_count":3,"items":[1]}"#), Fixture.json(#"{"total_count":3,"items":[2,3]}"#)])
            == Fixture.json(#"{"total_count":3,"items":[1,2,3]}"#))

        let next = #"<https://api.github.com/repos/octo/demo/tags?page=2>; rel="next""#
        let transport = FakeTransport([
            .init(headers: ["Link": next], body: #"[{"name":"a"}]"#),
            .init(headers: ["Link": next], body: #"[{"name":"b"}]"#),
            .init(body: #"[{"name":"c"}]"#)
        ])
        let output = try await GitHubAPITool().execute(
            Fixture.args(#"{"path":"/repos/octo/demo/tags","paginate":true,"maxPages":2}"#), runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests.count == 2)
        #expect(output.contains("2 pages, more available"))
        #expect(output.contains("\"a\"") && output.contains("\"b\"") && !output.contains("\"c\""))
    }

    @Test
    func outputNeverContainsTheToken() async throws {
        let transport = FakeTransport([.init(body: #"{"echo":"Bearer \#(Fixture.secret)"}"#)])
        let output = try await GitHubAPITool().execute(Fixture.args(#"{"path":"/user"}"#), runtime: Fixture.runtime(transport))
        #expect(!output.contains(Fixture.secret))
        #expect(output.contains("[redacted]"))
    }
}

@Suite
struct GitHubAuthStatusToolTests {
    @Test
    func reportsLoginSourceScopesAndRateLimitWithoutTheToken() async throws {
        let transport = FakeTransport([
            .init(headers: ["X-OAuth-Scopes": "repo, workflow"], body: #"{"login":"octo","name":"Octo Cat"}"#),
            .init(body: #"{"resources":{"core":{"limit":5000,"remaining":4990,"reset":1796745600}}}"#)
        ])
        let output = try await GitHubAuthStatusTool().execute(GHArgs(), runtime: Fixture.runtime(transport))
        #expect(output.contains("authenticated as @octo (Octo Cat)"))
        #expect(output.contains("Token source: environment variable GH_TOKEN"))
        #expect(output.contains("Scopes: repo, workflow"))
        #expect(output.contains("Rate limit: core 4990/5000"))
        #expect(output.contains("Default repository: octo/demo"))
        #expect(!output.contains(Fixture.secret))
    }

    @Test
    func reportsMissingTokenWithSetupInstructions() async throws {
        let transport = FakeTransport([.init(body: #"{"resources":{"core":{"limit":60,"remaining":58,"reset":1796745600}}}"#)])
        let output = try await GitHubAuthStatusTool().execute(GHArgs(), runtime: Fixture.runtime(transport, token: false, origin: nil))
        #expect(output.contains("no token configured"))
        #expect(output.contains("github.setup"))
        #expect(output.contains("core 58/60"))
        #expect(output.contains("Default repository: none detected"))
        #expect(transport.requests.count == 1)
    }

    @Test
    func reportsARejectedTokenInsteadOfFailing() async throws {
        let transport = FakeTransport([.init(status: 401, body: #"{"message":"Bad credentials"}"#)])
        let output = try await GitHubAuthStatusTool().execute(GHArgs(), runtime: Fixture.runtime(transport))
        #expect(output.contains("the token was rejected (HTTP 401 Bad credentials"))
        #expect(output.contains("Token source: environment variable GH_TOKEN"))
    }
}
