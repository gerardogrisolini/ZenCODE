import FeatureKit
import Foundation
import Testing
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GitlabTools

@Suite
struct GitLabToolCatalogTests {
    static let expectedNames = [
        "gitlab.authStatus", "gitlab.setup", "gitlab.projectGet",
        "gitlab.mrList", "gitlab.mrGet", "gitlab.mrChanges", "gitlab.mrCreate", "gitlab.mrUpdate", "gitlab.mrMerge",
        "gitlab.mrComment", "gitlab.mrApprove", "gitlab.mrDiscussions",
        "gitlab.issueList", "gitlab.issueGet", "gitlab.issueCreate", "gitlab.issueUpdate", "gitlab.issueComment",
        "gitlab.pipelineList", "gitlab.pipelineGet", "gitlab.jobLogs", "gitlab.pipelineCreate", "gitlab.pipelineRetry",
        "gitlab.pipelineCancel", "gitlab.jobRetry", "gitlab.jobCancel", "gitlab.jobPlay", "gitlab.jobArtifacts",
        "gitlab.releaseList", "gitlab.releaseGet", "gitlab.releaseCreate", "gitlab.releaseUpdate",
        "gitlab.api"
    ]

    static let expectedMutating: Set<String> = [
        "gitlab.mrCreate", "gitlab.mrUpdate", "gitlab.mrMerge", "gitlab.mrComment", "gitlab.mrApprove",
        "gitlab.issueCreate", "gitlab.issueUpdate", "gitlab.issueComment",
        "gitlab.pipelineCreate", "gitlab.pipelineRetry", "gitlab.pipelineCancel",
        "gitlab.jobRetry", "gitlab.jobCancel", "gitlab.jobPlay",
        "gitlab.releaseCreate", "gitlab.releaseUpdate"
    ]

    @Test
    func catalogExposesExactlyTheExpectedTools() {
        #expect(GitLabToolCatalog.tools.map(\.descriptor.name) == Self.expectedNames)
        #expect(GitLabToolCatalog.specs.map(\.name) == Self.expectedNames)
        #expect(Set(GitLabToolCatalog.specs.filter(\.mutating).map(\.name)) == Self.expectedMutating)
        for name in Self.expectedNames {
            #expect(name.hasPrefix("gitlab."), "\(name)")
            #expect(name.split(separator: ".").count == 2, "\(name)")
        }
    }

    @Test
    func noToolUsesTheExecutePresentationKind() {
        let allowed: [ToolPresentationKind] = [.read, .search, .inspect, .manage, .other]
        for tool in GitLabToolCatalog.tools {
            let kind = tool.descriptor.presentation?.kind
            #expect(kind != .execute, "\(tool.descriptor.name)")
            #expect(kind.map(allowed.contains) == true, "\(tool.descriptor.name)")
            #expect(tool.descriptor.presentation?.isSemanticallyValid == true, "\(tool.descriptor.name)")
        }
        for spec in GitLabToolCatalog.specs where spec.mutating {
            #expect(spec.kind == .other, "\(spec.name)")
        }
    }

    @Test
    func schemasAreValidAndMutatingToolsDocumentTheConfirmGate() throws {
        for spec in GitLabToolCatalog.specs {
            let schema = try #require(
                try JSONSerialization.jsonObject(with: Data(spec.inputSchema.utf8)) as? [String: Any], "\(spec.name)"
            )
            let properties = try #require(schema["properties"] as? [String: Any], "\(spec.name)")
            for name in spec.required { #expect(properties[name] != nil, "\(spec.name) requires \(name)") }
            let gated = spec.mutating || spec.name == "gitlab.api"
            #expect((properties["confirm"] != nil) == gated, "\(spec.name)")
            #expect(spec.description.contains("confirm=true") == gated, "\(spec.name)")
            #expect(spec.description.contains("explicit approval") == gated, "\(spec.name)")
            #expect(spec.description.contains("cooperative") == gated, "\(spec.name)")
            // The token is never an argument of any tool.
            for forbidden in ["token", "privateToken", "accessToken", "password"] {
                #expect(properties[forbidden] == nil, "\(spec.name)")
            }
            let usesProject = !["gitlab.authStatus", "gitlab.setup"].contains(spec.name)
            #expect((properties["project"] != nil) == usesProject, "\(spec.name)")
        }
    }

    @Test
    func argumentsAcceptSnakeCaseAndStringifiedValues() throws {
        let args = Fixture.args(#"{"pipeline_id":"42","autoMerge":"true","labels":"bug, help wanted","reviewers":["a"," "],"description":""}"#)
        #expect(args.int("pipelineId") == 42)
        #expect(args.bool("autoMerge") == true)
        #expect(args.strings("labels") == ["bug", "help wanted"])
        #expect(args.strings("reviewers") == ["a"])
        #expect(args.text("description") == "")
        #expect(args.string("description") == nil)
        #expect(Fixture.args("{}").limit == 30)
        #expect(Fixture.args(#"{"limit":500,"page":0}"#).limit == 100)
        #expect(Fixture.args(#"{"limit":500,"page":0}"#).page == 1)
        #expect(try Fixture.args(#"{"number":7}"#).requireIID() == 7)
        #expect(try Fixture.args(#"{"iid":"8","number":7}"#).requireIID() == 8)
    }
}

@Suite
struct GitLabMutationGateTests {
    static let cases: [(any GitLabTool, String)] = [
        (GitLabMRCreateTool(), #"{"title":"T","source":"f"}"#),
        (GitLabMRUpdateTool(), #"{"iid":1,"state":"close"}"#),
        (GitLabMRMergeTool(), #"{"iid":1}"#),
        (GitLabMRMergeTool(), #"{"iid":1,"confirm":false}"#),
        (GitLabMRCommentTool(), #"{"iid":1,"body":"hi","confirm":"no"}"#),
        (GitLabMRApproveTool(), #"{"iid":1}"#),
        (GitLabMRApproveTool(), #"{"iid":1,"action":"unapprove","confirm":null}"#),
        (GitLabIssueCreateTool(), #"{"title":"T"}"#),
        (GitLabIssueUpdateTool(), #"{"iid":1,"state":"close"}"#),
        (GitLabIssueCommentTool(), #"{"iid":1,"body":"hi"}"#),
        (GitLabPipelineCreateTool(), #"{"ref":"main"}"#),
        (GitLabPipelineRetryTool(), #"{"pipelineId":5}"#),
        (GitLabPipelineCancelTool(), #"{"pipelineId":5}"#),
        (GitLabJobRetryTool(), #"{"jobId":5}"#),
        (GitLabJobCancelTool(), #"{"jobId":5}"#),
        (GitLabJobPlayTool(), #"{"jobId":5}"#),
        (GitLabReleaseCreateTool(), #"{"tag":"v1"}"#),
        (GitLabReleaseUpdateTool(), #"{"tag":"v1","name":"x"}"#),
        (GitLabAPITool(), #"{"method":"DELETE","path":"/projects/1"}"#),
        (GitLabAPITool(), #"{"method":"PUT","path":"/projects/{project}","body":{"name":"x"}}"#),
        (GitLabAPITool(), #"{"method":"patch","path":"/projects/1"}"#),
        (GitLabAPITool(), #"{"method":"post","path":"/graphql","body":{"query":"{currentUser{username}}"}}"#),
        (GitLabAPITool(), #"{"method":"POST","path":"/api/graphql","confirm":"false","body":{"query":"mutation{x}"}}"#)
    ]

    @Test
    func mutatingToolsRefuseWithoutConfirmAndSendNothing() async {
        // Every mutating tool of the catalog is exercised.
        let covered = Set(Self.cases.map { type(of: $0.0).spec.name })
        #expect(covered == GitLabToolCatalogTests.expectedMutating.union(["gitlab.api"]))

        for (tool, arguments) in Self.cases {
            let name = type(of: tool).spec.name
            let transport = FakeTransport()
            do {
                _ = try await tool.execute(Fixture.args(arguments), runtime: Fixture.runtime(transport))
                Issue.record("\(name) should have refused \(arguments)")
            } catch let error as GitLabToolsError {
                guard case .confirmationRequired = error else {
                    Issue.record("\(name): unexpected error \(error)")
                    continue
                }
                #expect(error.localizedDescription.contains("confirm=true"), "\(name)")
                #expect(error.localizedDescription.contains("Nothing was sent"), "\(name)")
            } catch {
                Issue.record("\(name): unexpected error \(error)")
            }
            #expect(transport.requests.isEmpty, "\(name) sent a request without confirm")
        }
    }

    @Test
    func confirmedMutationsStillNeedATokenAndSendNothingWithoutOne() async {
        let transport = FakeTransport()
        let runtime = Fixture.runtime(transport, binding: GitLabBindingState.none)
        await #expect(throws: GitLabToolsError.authenticationRequired(tool: "gitlab.issueComment")) {
            try await GitLabIssueCommentTool().execute(Fixture.args(#"{"iid":1,"body":"hi","confirm":true}"#), runtime: runtime)
        }
        await #expect(throws: GitLabToolsError.authenticationRequired(tool: "gitlab.api with method POST")) {
            try await GitLabAPITool().execute(Fixture.args(#"{"method":"POST","path":"/projects","confirm":true}"#), runtime: runtime)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test
    func readToolsAndAPIGetDoNotNeedConfirm() async throws {
        let transport = FakeTransport([.init(body: "[]"), .init(body: #"{"id":1}"#)])
        let runtime = Fixture.runtime(transport)
        _ = try await GitLabMRListTool().execute(Fixture.args("{}"), runtime: runtime)
        _ = try await GitLabAPITool().execute(Fixture.args(#"{"path":"/projects/{project}"}"#), runtime: runtime)
        #expect(transport.requests.count == 2)
        #expect(transport.requests.allSatisfy { $0.httpMethod == "GET" })
    }
}

@Suite
struct GitLabToolRequestTests {
    private func run(
        _ tool: any GitLabTool,
        _ arguments: String,
        replies: [FakeTransport.Reply] = [],
        runtime: ((FakeTransport) -> GLRuntime)? = nil
    ) async throws -> (output: String, requests: [URLRequest]) {
        let transport = FakeTransport(replies)
        let output = try await tool.execute(Fixture.args(arguments), runtime: runtime?(transport) ?? Fixture.runtime(transport))
        return (output, transport.requests)
    }

    @Test
    func defaultProjectComesFromTheOriginRemoteAndIsEncoded() async throws {
        let (output, requests) = try await run(GitLabProjectGetTool(), "{}", replies: [
            .init(body: #"{"id":7,"path_with_namespace":"acme/tools/demo","visibility":"private","default_branch":"main","permissions":{"project_access":{"access_level":40}}}"#)
        ])
        #expect(requests[0].url?.absoluteString == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo")
        #expect(output.contains("Project: acme/tools/demo (id 7)"))
        #expect(output.contains("maintainer"))
        #expect(output.contains("Instance: https://gitlab.com"))
    }

    /// The saved instance of the binding is the only one used: neither the
    /// origin remote nor the environment can redirect the call.
    @Test
    func boundInstanceIsUsedEvenWhenRemoteAndEnvironmentDisagree() async throws {
        let binding = Fixture.binding(url: "https://azienda.it/gitlab")
        let environment = ["ZENCODE_GITLAB_URL": "https://env.example", "ZENCODE_GITLAB_TOKEN": "env-token"]
        let (_, requests) = try await run(GitLabProjectGetTool(), #"{"project":"team/app"}"#) { transport in
            Fixture.runtime(transport, binding: binding, origin: "https://gitlab.com/acme/demo.git", environment: environment)
        }
        #expect(requests[0].url?.absoluteString == "https://azienda.it/gitlab/api/v4/projects/team%2Fapp")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)")

        // Without `project`, an origin on another host is an explicit error, and nothing is sent.
        let transport = FakeTransport()
        let runtime = Fixture.runtime(transport, binding: binding, origin: "https://gitlab.com/acme/demo.git", environment: environment)
        do {
            _ = try await GitLabProjectGetTool().execute(Fixture.args("{}"), runtime: runtime)
            Issue.record("Expected the project resolution to fail.")
        } catch {
            #expect(error.localizedDescription.contains("gitlab.com"))
            #expect(error.localizedDescription.contains("https://azienda.it/gitlab"))
            #expect(error.localizedDescription.contains("Pass project"))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test
    func invalidBindingStopsEveryCallBeforeTheNetwork() async {
        let transport = FakeTransport()
        let runtime = Fixture.runtime(
            transport, binding: .invalid("a token is stored without the instance URL (config.json is missing)."),
            environment: ["ZENCODE_GITLAB_TOKEN": "env-token"]
        )
        await #expect(throws: GitLabToolsError.self) {
            try await GitLabProjectGetTool().execute(Fixture.args(#"{"project":"a/b"}"#), runtime: runtime)
        }
        await #expect(throws: GitLabToolsError.self) {
            try await GitLabIssueCommentTool().execute(Fixture.args(#"{"iid":1,"body":"x","confirm":true}"#), runtime: runtime)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test
    func environmentCredentialIsUsedOnlyWithoutABinding() async throws {
        let (_, requests) = try await run(GitLabProjectGetTool(), #"{"project":42}"#) { transport in
            Fixture.runtime(
                transport, binding: GitLabBindingState.none, origin: nil,
                environment: ["ZENCODE_GITLAB_URL": "https://gitlab.azienda.it", "GITLAB_TOKEN": "env-token"]
            )
        }
        #expect(requests[0].url?.absoluteString == "https://gitlab.azienda.it/api/v4/projects/42")
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer env-token")

        let (_, anonymous) = try await run(GitLabProjectGetTool(), #"{"project":"gitlab-org/gitlab"}"#) { transport in
            Fixture.runtime(transport, binding: GitLabBindingState.none, origin: nil)
        }
        #expect(anonymous[0].url?.absoluteString == "https://gitlab.com/api/v4/projects/gitlab-org%2Fgitlab")
        #expect(anonymous[0].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test
    func mergeRequestListBuildsFilters() async throws {
        let (output, requests) = try await run(
            GitLabMRListTool(),
            #"{"state":"merged","targetBranch":"main","author":"anna","labels":["bug","p1"],"draft":false,"limit":5,"page":2}"#,
            replies: [.init(headers: ["X-Next-Page": "3"], body: #"[{"iid":12,"title":"Fix it","state":"merged","author":{"username":"anna"},"source_branch":"fix","target_branch":"main","updated_at":"2026-12-01T10:20:30.000Z","labels":["bug"]}]"#)]
        )
        #expect(requests[0].url?.absoluteString
            == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/merge_requests?state=merged&order_by=updated_at&sort=desc&target_branch=main&author_username=anna&labels=bug,p1&wip=no&per_page=5&page=2")
        #expect(output.contains("!12 [merged] Fix it — @anna, fix → main, updated 2026-12-01 10:20Z {bug}"))
        #expect(output.contains("pass page=3"))
    }

    @Test
    func mergeRequestGetShowsStatusConflictsApprovalsAndHeadPipeline() async throws {
        let (output, requests) = try await run(GitLabMRGetTool(), #"{"iid":12}"#, replies: [
            .init(body: #"{"iid":12,"title":"Draft: Fix it","state":"opened","draft":true,"author":{"username":"anna"},"source_branch":"fix","target_branch":"main","sha":"abc123","detailed_merge_status":"conflict","has_conflicts":true,"blocking_discussions_resolved":false,"description":"Body text","head_pipeline":{"id":900,"status":"failed","ref":"fix","source":"merge_request_event","sha":"abc123def"},"reviewers":[{"username":"bruno"}],"web_url":"https://gitlab.com/acme/tools/demo/-/merge_requests/12"}"#),
            .init(body: #"{"approved":false,"approvals_required":2,"approvals_left":1,"approved_by":[{"user":{"username":"carla"}}]}"#)
        ])
        #expect(requests.count == 2)
        #expect(requests[0].url?.absoluteString == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/merge_requests/12")
        #expect(requests[1].url?.absoluteString.hasSuffix("/merge_requests/12/approvals") == true)
        #expect(output.contains("State: draft"))
        #expect(output.contains("Merge status: conflict  Conflicts: yes  Discussions resolved: no"))
        #expect(output.contains("Approvals: not approved, 1 given, 2 required, 1 left — by @carla"))
        #expect(output.contains("Head pipeline: pipeline 900 [failed]"))
        #expect(output.contains("Reviewers: @bruno"))
        #expect(output.contains("Description:\nBody text"))
    }

    @Test
    func mergeRequestCreateResolvesUsersAndDefaultBranch() async throws {
        let (output, requests) = try await run(
            GitLabMRCreateTool(),
            #"{"source":"feature/x","title":"Add x","description":"Why","draft":true,"labels":["a","b"],"assignees":["@anna"],"reviewers":["bruno","77"],"removeSourceBranch":true,"squash":true,"confirm":true}"#,
            replies: [
                .init(body: #"{"default_branch":"develop"}"#),
                .init(body: #"[{"id":11,"username":"anna"}]"#),
                .init(body: #"[{"id":22,"username":"bruno"}]"#),
                .init(status: 201, body: #"{"iid":5,"title":"Draft: Add x","state":"opened","draft":true}"#)
            ]
        )
        #expect(requests.count == 4)
        #expect(requests[1].url?.absoluteString == "https://gitlab.com/api/v4/users?username=anna")
        let request = requests[3]
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/merge_requests")
        let body = Fixture.bodyObject(request)
        #expect(body["source_branch"] as? String == "feature/x")
        #expect(body["target_branch"] as? String == "develop")
        #expect(body["title"] as? String == "Draft: Add x")
        #expect(body["description"] as? String == "Why")
        #expect(body["labels"] as? String == "a,b")
        #expect(body["assignee_ids"] as? [Int] == [11])
        #expect(body["reviewer_ids"] as? [Int] == [22, 77])
        #expect(body["remove_source_branch"] as? Bool == true)
        #expect(body["squash"] as? Bool == true)
        #expect(body["confirm"] == nil)
        #expect(output.contains("MR !5"))
    }

    @Test
    func mergeRequestUpdateHandlesStateAndDraft() async throws {
        let (_, requests) = try await run(
            GitLabMRUpdateTool(), #"{"iid":5,"draft":false,"state":"close","addLabels":["x"],"reviewers":[],"confirm":true}"#,
            replies: [.init(body: #"{"title":"Draft: [WIP] Add x"}"#), .init(body: #"{"iid":5,"title":"Add x","state":"closed"}"#)]
        )
        #expect(requests[0].httpMethod == "GET")
        #expect(requests[1].httpMethod == "PUT")
        let body = Fixture.bodyObject(requests[1])
        #expect(body["title"] as? String == "Add x")
        #expect(body["state_event"] as? String == "close")
        #expect(body["add_labels"] as? String == "x")
        #expect((body["reviewer_ids"] as? [Int])?.isEmpty == true)

        #expect(GitLabMR.title("Add x", draft: true) == "Draft: Add x")
        #expect(GitLabMR.title("draft: Add x", draft: true) == "draft: Add x")
        #expect(GitLabMR.title("WIP: Add x", draft: false) == "Add x")

        await #expect(throws: GitLabToolsError.self) {
            _ = try await run(GitLabMRUpdateTool(), #"{"iid":5,"confirm":true}"#)
        }
    }

    @Test
    func mergeRequestMergeSendsEveryOption() async throws {
        let (output, requests) = try await run(
            GitLabMRMergeTool(),
            #"{"iid":5,"squash":true,"mergeCommitMessage":"M","squashCommitMessage":"S","sha":"abc","autoMerge":true,"removeSourceBranch":true,"confirm":true}"#,
            replies: [.init(body: #"{"iid":5,"title":"Add x","state":"opened","merge_when_pipeline_succeeds":true}"#)]
        )
        #expect(requests[0].httpMethod == "PUT")
        #expect(requests[0].url?.absoluteString.hasSuffix("/merge_requests/5/merge") == true)
        let body = Fixture.bodyObject(requests[0])
        #expect(body["squash"] as? Bool == true)
        #expect(body["merge_commit_message"] as? String == "M")
        #expect(body["squash_commit_message"] as? String == "S")
        #expect(body["sha"] as? String == "abc")
        #expect(body["merge_when_pipeline_succeeds"] as? Bool == true)
        #expect(body["should_remove_source_branch"] as? Bool == true)
        #expect(output.contains("merge automatically when its pipeline succeeds"))

        let (_, plain) = try await run(GitLabMRMergeTool(), #"{"iid":5,"confirm":true}"#, replies: [.init(body: #"{"state":"merged"}"#)])
        #expect(Fixture.bodyObject(plain[0])["merge_when_pipeline_succeeds"] == nil)
    }

    @Test
    func mergeRequestCommentSupportsNotesRepliesAndInlineDiscussions() async throws {
        let (_, note) = try await run(GitLabMRCommentTool(), #"{"iid":5,"body":"LGTM","confirm":true}"#, replies: [.init(status: 201, body: #"{"id":1}"#)])
        #expect(note[0].url?.absoluteString.hasSuffix("/merge_requests/5/notes") == true)
        #expect(Fixture.bodyObject(note[0])["body"] as? String == "LGTM")

        let (_, reply) = try await run(GitLabMRCommentTool(), #"{"iid":5,"body":"ok","discussionId":"abc123","confirm":true}"#)
        #expect(reply[0].url?.absoluteString.hasSuffix("/merge_requests/5/discussions/abc123/notes") == true)

        let (output, inline) = try await run(
            GitLabMRCommentTool(), #"{"iid":5,"body":"Rename this","path":"Sources/A.swift","line":42,"confirm":true}"#,
            replies: [
                .init(body: #"{"diff_refs":{"base_sha":"b","head_sha":"h","start_sha":"s"}}"#),
                .init(status: 201, body: #"{"id":"disc1"}"#)
            ]
        )
        #expect(inline[0].httpMethod == "GET")
        #expect(inline[1].url?.absoluteString.hasSuffix("/merge_requests/5/discussions") == true)
        let position = try #require(Fixture.bodyObject(inline[1])["position"] as? [String: Any])
        #expect(position["position_type"] as? String == "text")
        #expect(position["base_sha"] as? String == "b")
        #expect(position["head_sha"] as? String == "h")
        #expect(position["start_sha"] as? String == "s")
        #expect(position["new_path"] as? String == "Sources/A.swift")
        #expect(position["old_path"] as? String == "Sources/A.swift")
        #expect(position["new_line"] as? Int == 42)
        #expect(position["old_line"] == nil)
        #expect(output.contains("disc1"))

        await #expect(throws: GitLabToolsError.self) {
            _ = try await run(GitLabMRCommentTool(), #"{"iid":5,"body":"x","path":"a.swift","confirm":true}"#)
        }
    }

    @Test
    func approveAndUnapproveUseTheirEndpoints() async throws {
        let (_, approve) = try await run(GitLabMRApproveTool(), #"{"iid":5,"sha":"abc","confirm":true}"#)
        #expect(approve[0].httpMethod == "POST")
        #expect(approve[0].url?.absoluteString.hasSuffix("/merge_requests/5/approve") == true)
        #expect(Fixture.bodyObject(approve[0])["sha"] as? String == "abc")
        let (output, unapprove) = try await run(GitLabMRApproveTool(), #"{"iid":5,"action":"unapprove","confirm":true}"#)
        #expect(unapprove[0].url?.absoluteString.hasSuffix("/merge_requests/5/unapprove") == true)
        #expect(output.contains("Approval withdrawn"))
    }

    @Test
    func discussionsHideSystemNotesAndFilterUnresolved() async throws {
        let body = #"""
        [{"id":"d1","notes":[{"id":1,"system":true,"body":"added 2 commits","author":{"username":"anna"}}]},
         {"id":"d2","notes":[{"id":2,"body":"Please rename","author":{"username":"bruno"},"resolvable":true,"resolved":false,"position":{"new_path":"a.swift","new_line":3}}]},
         {"id":"d3","notes":[{"id":3,"body":"Done","author":{"username":"anna"},"resolvable":true,"resolved":true}]}]
        """#
        let (all, requests) = try await run(GitLabMRDiscussionsTool(), #"{"iid":5}"#, replies: [.init(body: body)])
        #expect(requests[0].url?.absoluteString.contains("/merge_requests/5/discussions?per_page=30&page=1") == true)
        #expect(!all.contains("added 2 commits"))
        #expect(all.contains("Discussion d2 [unresolved]"))
        #expect(all.contains("on a.swift:3"))
        #expect(all.contains("Discussion d3 [resolved]"))
        let (unresolved, _) = try await run(GitLabMRDiscussionsTool(), #"{"iid":5,"unresolvedOnly":true}"#, replies: [.init(body: body)])
        #expect(unresolved.contains("d2"))
        #expect(!unresolved.contains("d3"))
    }

    @Test
    func issueToolsBuildTheirRequests() async throws {
        let (_, list) = try await run(GitLabIssueListTool(), #"{"state":"all","labels":"bug","milestone":"v1","search":"crash"}"#, replies: [.init(body: "[]")])
        #expect(list[0].url?.absoluteString
            == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/issues?state=all&order_by=updated_at&sort=desc&labels=bug&milestone=v1&search=crash&per_page=30&page=1")

        let (_, create) = try await run(
            GitLabIssueCreateTool(), #"{"title":"Crash","description":"Steps","labels":["bug"],"assignees":["12"],"confidential":true,"dueDate":"2027-01-31","confirm":true}"#,
            replies: [.init(status: 201, body: #"{"iid":3,"title":"Crash","state":"opened"}"#)]
        )
        let created = Fixture.bodyObject(create[0])
        #expect(create[0].httpMethod == "POST")
        #expect(created["title"] as? String == "Crash")
        #expect(created["labels"] as? String == "bug")
        #expect(created["assignee_ids"] as? [Int] == [12])
        #expect(created["confidential"] as? Bool == true)
        #expect(created["due_date"] as? String == "2027-01-31")

        let (_, update) = try await run(GitLabIssueUpdateTool(), #"{"iid":3,"state":"reopen","description":"","confirm":true}"#)
        #expect(update[0].httpMethod == "PUT")
        #expect(update[0].url?.absoluteString.hasSuffix("/issues/3") == true)
        #expect(Fixture.bodyObject(update[0])["state_event"] as? String == "reopen")
        #expect(Fixture.bodyObject(update[0])["description"] as? String == "")

        let (_, comment) = try await run(GitLabIssueCommentTool(), #"{"iid":3,"body":"Seen","confirm":true}"#)
        #expect(comment[0].url?.absoluteString.hasSuffix("/issues/3/notes") == true)

        let (detail, get) = try await run(GitLabIssueGetTool(), #"{"number":3,"comments":1}"#, replies: [
            .init(body: #"{"iid":3,"title":"Crash","state":"opened","author":{"username":"anna"},"description":"Steps"}"#),
            .init(body: #"[{"id":9,"body":"newest","author":{"username":"bruno"}},{"id":8,"body":"older","author":{"username":"anna"}}]"#)
        ])
        #expect(get[1].url?.absoluteString.contains("/issues/3/notes?order_by=created_at&sort=desc") == true)
        #expect(detail.contains("newest"))
        #expect(!detail.contains("older"))

        // Notes refused (unauthenticated on gitlab.com): the issue is still shown.
        let (partial, _) = try await run(GitLabIssueGetTool(), #"{"iid":3}"#, replies: [
            .init(body: #"{"iid":3,"title":"Crash","state":"opened","description":"Steps"}"#),
            .init(status: 401, body: #"{"message":"401 Unauthorized"}"#)
        ]) { Fixture.runtime($0, binding: GitLabBindingState.none) }
        #expect(partial.contains("Issue #3: Crash"))
        #expect(partial.contains("Comments: not available (HTTP 401"))
    }

    @Test
    func pipelineToolsBuildTheirRequests() async throws {
        let (_, list) = try await run(GitLabPipelineListTool(), #"{"ref":"main","status":"failed","source":"push"}"#, replies: [.init(body: "[]")])
        #expect(list[0].url?.absoluteString
            == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/pipelines?ref=main&status=failed&source=push&per_page=30&page=1")

        let (detail, get) = try await run(GitLabPipelineGetTool(), #"{"pipelineId":900}"#, replies: [
            .init(body: #"{"id":900,"status":"failed","ref":"main","source":"push","sha":"abc","duration":125}"#),
            .init(body: #"[{"id":2,"status":"failed","stage":"test","name":"unit","failure_reason":"script_failure","duration":61.5},{"id":1,"status":"success","stage":"build","name":"compile"}]"#)
        ])
        #expect(get[1].url?.absoluteString.contains("/pipelines/900/jobs?per_page=100&include_retried=false") == true)
        #expect(detail.contains("Duration: 2m5s"))
        #expect(detail.contains("Jobs: 2 total — 1 failed, 1 success"))
        #expect(detail.contains("✗ job 2 [failed] test / unit (1m1s) — failure: script_failure"))

        let (created, create) = try await run(
            GitLabPipelineCreateTool(), #"{"ref":"main","variables":{"DEPLOY":"yes","SECRET_VALUE":"s3cr3t-value"},"confirm":true}"#,
            replies: [.init(status: 201, body: #"{"id":901,"status":"created","ref":"main"}"#)]
        )
        #expect(create[0].httpMethod == "POST")
        #expect(create[0].url?.absoluteString.hasSuffix("/projects/acme%2Ftools%2Fdemo/pipeline") == true)
        let variables = try #require(Fixture.bodyObject(create[0])["variables"] as? [[String: Any]])
        #expect(variables.map { $0["key"] as? String } == ["DEPLOY", "SECRET_VALUE"])
        #expect(variables[1]["value"] as? String == "s3cr3t-value")
        // Variable values are not echoed back, only their names.
        #expect(created.contains("Variables set: DEPLOY, SECRET_VALUE"))
        #expect(!created.contains("s3cr3t-value"))

        for (tool, arguments, suffix) in [
            (GitLabPipelineRetryTool() as any GitLabTool, #"{"pipelineId":900,"confirm":true}"#, "/pipelines/900/retry"),
            (GitLabPipelineCancelTool(), #"{"pipelineId":900,"confirm":true}"#, "/pipelines/900/cancel"),
            (GitLabJobRetryTool(), #"{"jobId":7,"confirm":true}"#, "/jobs/7/retry"),
            (GitLabJobCancelTool(), #"{"jobId":7,"confirm":true}"#, "/jobs/7/cancel"),
            (GitLabJobPlayTool(), #"{"jobId":7,"confirm":true}"#, "/jobs/7/play")
        ] {
            let (_, requests) = try await run(tool, arguments)
            #expect(requests.count == 1)
            #expect(requests[0].httpMethod == "POST")
            #expect(requests[0].url?.absoluteString == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo\(suffix)")
        }

        let (_, play) = try await run(GitLabJobPlayTool(), #"{"jobId":7,"variables":[{"key":"ENV","value":"prod"}],"confirm":true}"#)
        let attributes = try #require(Fixture.bodyObject(play[0])["job_variables_attributes"] as? [[String: Any]])
        #expect(attributes[0]["key"] as? String == "ENV")
        #expect(attributes[0]["value"] as? String == "prod")

        let (artifacts, artifactRequests) = try await run(GitLabJobArtifactsTool(), #"{"jobId":7}"#, replies: [
            .init(body: #"{"id":7,"name":"unit","stage":"test","status":"success","artifacts":[{"file_type":"archive","size":2048,"filename":"artifacts.zip","file_format":"zip"},{"file_type":"junit","size":300,"filename":"junit.xml.gz","file_format":"gzip"}],"artifacts_expire_at":"2027-01-01T00:00:00.000Z"}"#)
        ])
        #expect(artifactRequests[0].url?.absoluteString.hasSuffix("/jobs/7") == true)
        #expect(artifacts.contains("archive: artifacts.zip — 2.0 KB, zip"))
        #expect(artifacts.contains("junit: junit.xml.gz"))
        #expect(artifacts.contains("Artifacts expire: 2027-01-01 00:00Z"))
    }

    @Test
    func releaseToolsBuildTheirRequests() async throws {
        let (_, get) = try await run(GitLabReleaseGetTool(), #"{"tag":"release/1.0"}"#, replies: [.init(body: #"{"tag_name":"release/1.0","name":"One"}"#)])
        #expect(get[0].url?.absoluteString == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/releases/release%2F1.0")

        let (_, create) = try await run(
            GitLabReleaseCreateTool(),
            #"{"tag":"v1.0","name":"One","description":"Notes","ref":"main","milestones":["m1"],"links":[{"name":"pkg","url":"https://example.com/p.zip","linkType":"package"}],"confirm":true}"#,
            replies: [.init(status: 201, body: #"{"tag_name":"v1.0","name":"One"}"#)]
        )
        let body = Fixture.bodyObject(create[0])
        #expect(create[0].httpMethod == "POST")
        #expect(body["tag_name"] as? String == "v1.0")
        #expect(body["ref"] as? String == "main")
        #expect(body["milestones"] as? [String] == ["m1"])
        let links = try #require((body["assets"] as? [String: Any])?["links"] as? [[String: Any]])
        #expect(links[0]["link_type"] as? String == "package")

        let (_, update) = try await run(GitLabReleaseUpdateTool(), #"{"tag":"v1.0","description":"New notes","confirm":true}"#)
        #expect(update[0].httpMethod == "PUT")
        #expect(update[0].url?.absoluteString.hasSuffix("/releases/v1.0") == true)
        #expect(Fixture.bodyObject(update[0])["description"] as? String == "New notes")
    }

    @Test
    func missingRequiredArgumentsFailBeforeTheNetwork() async {
        let transport = FakeTransport()
        await #expect(throws: GitLabToolsError.missingArgument("iid")) {
            try await GitLabMRGetTool().execute(Fixture.args("{}"), runtime: Fixture.runtime(transport))
        }
        await #expect(throws: GitLabToolsError.missingArgument("jobId")) {
            try await GitLabJobLogsTool().execute(Fixture.args("{}"), runtime: Fixture.runtime(transport))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test
    func outputsNeverContainTheToken() async throws {
        let (output, _) = try await run(GitLabIssueGetTool(), #"{"iid":3,"comments":0}"#, replies: [
            .init(body: #"{"iid":3,"title":"Leak \#(Fixture.secret)","state":"opened","description":"token \#(Fixture.secret) here"}"#)
        ])
        #expect(!output.contains(Fixture.secret))
        #expect(output.contains("[redacted]"))

        let transport = FakeTransport([.init(status: 500, body: #"{"message":"boom \#(Fixture.secret)"}"#)])
        do {
            _ = try await GitLabProjectGetTool().execute(Fixture.args("{}"), runtime: Fixture.runtime(transport))
            Issue.record("Expected an API error.")
        } catch {
            #expect(error.localizedDescription.contains("HTTP 500"))
            #expect(!error.localizedDescription.contains(Fixture.secret))
        }
    }
}

@Suite
struct GitLabAPIToolTests {
    private func target(_ path: String, url: String = "https://gitlab.com") throws -> GitLabAPITool.Target {
        try GitLabAPITool.target(path: path, instance: try GitLabInstance.parse(url)) { .path("team/sub/app") }
    }

    @Test
    func normalizesPathsAndFillsTheProjectPlaceholder() throws {
        let branches = try target("/projects/{project}/repository/branches?search=rel&per_page=5#frag")
        #expect(branches.root == .rest)
        #expect(branches.path == "/projects/team%2Fsub%2Fapp/repository/branches")
        #expect(branches.query.map { "\($0.name)=\($0.value)" } == ["search=rel", "per_page=5"])

        #expect(try target("projects/42").path == "/projects/42")
        #expect(try target("/api/v4/projects/42").path == "/projects/42")
        #expect(try target("https://gitlab.com/api/v4/projects/42").path == "/projects/42")
        #expect(try target("/projects/a%2Fb/issues").path == "/projects/a%2Fb/issues")
        #expect(try target("/projects/42/repository/files/docs%2FREADME.md").path == "/projects/42/repository/files/docs%2FREADME.md")
        #expect(try target("/groups/my group").path == "/groups/my%20group")

        let company = "https://azienda.it/gitlab"
        #expect(try target("https://azienda.it/gitlab/api/v4/version", url: company).path == "/version")
        #expect(try target("/gitlab/api/v4/version", url: company).path == "/version")

        #expect(try target("/graphql").root == .graphQL)
        #expect(try target("/api/graphql/").root == .graphQL)
        #expect(try target("https://gitlab.com/api/graphql").root == .graphQL)

        for foreign in ["https://evil.example/api/v4/user", "http://gitlab.com/api/v4/user", "https://github.com/x"] {
            #expect(throws: GitLabToolsError.self, "\(foreign)") { try target(foreign) }
        }
    }

    @Test
    func getIsSentWithQueryAndTruncatedToMaxBytes() async throws {
        let items = (1...400).map { #"{"name":"branch-\#($0)","protected":false}"# }.joined(separator: ",")
        let transport = FakeTransport([.init(headers: ["X-Next-Page": "2", "X-Total": "900"], body: "[\(items)]")])
        let output = try await GitLabAPITool().execute(
            Fixture.args(#"{"path":"/projects/{project}/repository/branches","query":{"search":"rel","per_page":400},"maxBytes":1500}"#),
            runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests[0].url?.absoluteString
            == "https://gitlab.com/api/v4/projects/acme%2Ftools%2Fdemo/repository/branches?per_page=400&search=rel")
        #expect(output.hasPrefix("HTTP 200 GET /api/v4/projects/acme%2Ftools%2Fdemo/repository/branches on https://gitlab.com"))
        #expect(output.contains("more pages available"))
        #expect(output.contains("total 900"))
        #expect(output.contains("[truncated: first 1500 of"))
        #expect(output.utf8.count < 1_900)
    }

    @Test
    func paginateMergesPagesUpToMaxPages() async throws {
        let transport = FakeTransport([
            .init(headers: ["X-Next-Page": "2"], body: #"[{"n":1}]"#),
            .init(headers: ["X-Next-Page": "3"], body: #"[{"n":2}]"#),
            .init(headers: ["X-Next-Page": "4"], body: #"[{"n":3}]"#)
        ])
        let output = try await GitLabAPITool().execute(
            Fixture.args(#"{"path":"/projects/1/issues","paginate":true,"maxPages":2}"#), runtime: Fixture.runtime(transport)
        )
        #expect(transport.requests.count == 2)
        #expect(transport.requests[1].url?.query == "page=2")
        #expect(output.contains("2 pages, more available"))
        #expect(output.contains("\"n\" : 1") && output.contains("\"n\" : 2") && !output.contains("\"n\" : 3"))
        #expect(GitLabAPITool.merge([Fixture.json(#"{"a":[1],"b":"x"}"#), Fixture.json(#"{"a":[2],"b":"y"}"#)])
            == Fixture.json(#"{"a":[1,2],"b":"x"}"#))
    }

    @Test
    func confirmedWritesAndGraphQLReachTheRightEndpoints() async throws {
        let transport = FakeTransport([.init(status: 201, body: #"{"id":1}"#), .init(body: #"{"data":{}}"#)])
        let runtime = Fixture.runtime(transport, binding: Fixture.binding(url: "https://azienda.it/gitlab"), origin: "git@azienda.it:team/app.git")
        _ = try await GitLabAPITool().execute(
            Fixture.args(#"{"method":"POST","path":"/projects/{project}/labels","body":{"name":"bug","color":"red"},"confirm":true}"#),
            runtime: runtime
        )
        #expect(transport.requests[0].httpMethod == "POST")
        #expect(transport.requests[0].url?.absoluteString == "https://azienda.it/gitlab/api/v4/projects/team%2Fapp/labels")
        #expect(Fixture.bodyObject(transport.requests[0])["name"] as? String == "bug")

        let output = try await GitLabAPITool().execute(
            Fixture.args(#"{"method":"POST","path":"/graphql","body":{"query":"{currentUser{username}}"},"confirm":true}"#),
            runtime: runtime
        )
        #expect(transport.requests[1].url?.absoluteString == "https://azienda.it/gitlab/api/graphql")
        #expect(output.hasPrefix("HTTP 200 POST /api/graphql on https://azienda.it/gitlab"))

        await #expect(throws: GitLabToolsError.self) {
            try await GitLabAPITool().execute(Fixture.args(#"{"path":"/graphql"}"#), runtime: runtime)
        }
        #expect(transport.requests.count == 2)
    }
}
