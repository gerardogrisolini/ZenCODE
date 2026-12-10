import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GitlabTools

@Suite
struct GitLabSetupTests {
    private static let userReply = FakeTransport.Reply(body: #"{"id":5,"username":"anna","name":"Anna Rossi"}"#)
    private static let tokenReply = FakeTransport.Reply(
        body: #"{"id":1,"name":"ZenCODE","scopes":["api","read_user"],"expires_at":"2027-06-30","active":true}"#
    )

    @Test
    func validationUsesGetUserOnTheSubmittedInstanceAndReadsScopesAndExpiry() async throws {
        let transport = FakeTransport([Self.userReply, Self.tokenReply])
        let instance = try GitLabInstance.parse("https://azienda.it/gitlab")
        let login = try await GitLabSetupRunner.validate(instance: instance, token: Fixture.secret, transport: transport)
        #expect(login == GitLabValidatedLogin(username: "anna", name: "Anna Rossi", scopes: ["api", "read_user"], expiresAt: "2027-06-30"))
        #expect(transport.requests.map { $0.url?.absoluteString } == [
            "https://azienda.it/gitlab/api/v4/user", "https://azienda.it/gitlab/api/v4/personal_access_tokens/self"
        ])
        #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)" })
        #expect(login.summary == " (scopes: api, read_user; expires 2027-06-30)")
    }

    @Test
    func validationToleratesInstancesWithoutTokenIntrospection() async throws {
        let transport = FakeTransport([Self.userReply, .init(status: 404, body: #"{"message":"404 Not Found"}"#)])
        let login = try await GitLabSetupRunner.validate(instance: .gitlabCom, token: Fixture.secret, transport: transport)
        #expect(login.username == "anna")
        #expect(login.scopes == nil)
        #expect(login.expiresAt == nil)
        #expect(login.summary == "")
    }

    @Test
    func validationFailsWithoutLeakingTheToken() async throws {
        let rejected = FakeTransport([.init(status: 401, body: #"{"message":"401 Unauthorized \#(Fixture.secret)"}"#)])
        do {
            _ = try await GitLabSetupRunner.validate(instance: .gitlabCom, token: Fixture.secret, transport: rejected)
            Issue.record("Expected validation to fail.")
        } catch {
            #expect(error.localizedDescription.contains("HTTP 401"))
            #expect(!error.localizedDescription.contains(Fixture.secret))
        }
        #expect(rejected.requests.count == 1)

        // A 200 that is not a GitLab user (for example a login page) is refused.
        let notGitLab = FakeTransport([.init(body: #"{"ok":true}"#)])
        await #expect(throws: GitLabToolsError.self) {
            try await GitLabSetupRunner.validate(instance: .gitlabCom, token: Fixture.secret, transport: notGitLab)
        }
    }

    @Test
    func formIsPrefilledFromArgumentThenOriginThenGitLabCom() throws {
        #expect(try GitLabSetupRunner.prefilledURL(explicit: "https://azienda.it/gitlab/", originURL: "git@gitlab.com:a/b.git")
            == "https://azienda.it/gitlab")
        #expect(try GitLabSetupRunner.prefilledURL(explicit: nil, originURL: "git@gitlab.azienda.it:team/app.git")
            == "https://gitlab.azienda.it")
        #expect(try GitLabSetupRunner.prefilledURL(explicit: "  ", originURL: "ssh://git@gitlab.azienda.it:2222/team/app.git")
            == "https://gitlab.azienda.it")
        #expect(try GitLabSetupRunner.prefilledURL(explicit: nil, originURL: "https://gitlab.azienda.it:8443/team/app.git")
            == "https://gitlab.azienda.it:8443")
        #expect(try GitLabSetupRunner.prefilledURL(explicit: nil, originURL: nil) == "https://gitlab.com")
        #expect(try GitLabSetupRunner.prefilledURL(explicit: nil, originURL: "/local/repo.git") == "https://gitlab.com")
        for invalid in ["http://azienda.it", "https://user:pw@azienda.it", "azienda.it"] {
            #expect(throws: GitLabToolsError.self, "\(invalid)") {
                try GitLabSetupRunner.prefilledURL(explicit: invalid, originURL: nil)
            }
        }
    }

    @Test
    func headlessConfigureBindsEnvironmentCredentialsToTheCurrentProjectOnly() async throws {
        let (store, root) = Fixture.temporaryStore()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let alpha = Fixture.identity("alpha")
        let beta = Fixture.identity("beta")
        try store.save(instance: .gitlabCom, username: "bruno", token: Fixture.otherSecret, project: beta)

        let transport = FakeTransport([Self.userReply, Self.tokenReply])
        let runtime = Fixture.runtime(
            transport, binding: GitLabBindingState.none, origin: nil,
            environment: ["ZENCODE_GITLAB_URL": "https://gitlab.azienda.it/", "GITLAB_TOKEN": Fixture.secret],
            project: alpha, store: store
        )
        let message = try await GitLabSetupRunner.configureFromEnvironment(runtime: runtime, url: nil)
        #expect(transport.requests[0].url?.absoluteString == "https://gitlab.azienda.it/api/v4/user")
        #expect(message.contains("@anna"))
        #expect(message.contains("https://gitlab.azienda.it"))
        #expect(message.contains("\"alpha\""))
        #expect(message.contains("GITLAB_TOKEN"))
        #expect(!message.contains(Fixture.secret))

        guard case let .valid(saved) = store.load(projectKey: alpha.key) else {
            Issue.record("Expected the alpha binding to be saved.")
            return
        }
        #expect(saved.instance.baseURL == "https://gitlab.azienda.it")
        #expect(saved.token == Fixture.secret)
        #expect(saved.configuration.username == "anna")
        guard case let .valid(other) = store.load(projectKey: beta.key) else {
            Issue.record("Expected the beta binding to be untouched.")
            return
        }
        #expect(other.instance == .gitlabCom)
        #expect(other.token == Fixture.otherSecret)
    }

    @Test
    func headlessConfigureSavesNothingWhenItCannotValidate() async throws {
        let (store, root) = Fixture.temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = Fixture.identity("alpha")

        func runtime(_ transport: FakeTransport, _ environment: [String: String]) -> GLRuntime {
            Fixture.runtime(transport, binding: GitLabBindingState.none, origin: nil, environment: environment, project: project, store: store)
        }
        func expectNothingSaved() {
            guard case .none = store.load(projectKey: project.key) else {
                Issue.record("Nothing should have been saved.")
                return
            }
        }

        // Rejected token.
        let rejected = FakeTransport([.init(status: 401, body: #"{"message":"401 Unauthorized"}"#)])
        await #expect(throws: GitLabToolsError.self) {
            try await GitLabSetupRunner.configureFromEnvironment(runtime: runtime(rejected, ["GITLAB_TOKEN": Fixture.secret]), url: nil)
        }
        expectNothingSaved()

        // No token in the environment: nothing is sent.
        let idle = FakeTransport()
        await #expect(throws: GitLabToolsError.self) {
            try await GitLabSetupRunner.configureFromEnvironment(runtime: runtime(idle, ["ZENCODE_GITLAB_URL": "https://gitlab.azienda.it"]), url: nil)
        }
        #expect(idle.requests.isEmpty)

        // The model-chosen url argument can never redirect an environment token.
        let hijack = FakeTransport()
        await #expect(throws: GitLabToolsError.self) {
            try await GitLabSetupRunner.configureFromEnvironment(
                runtime: runtime(hijack, ["GITLAB_TOKEN": Fixture.secret]), url: "https://evil.example"
            )
        }
        #expect(hijack.requests.isEmpty)

        // An unusable ZENCODE_GITLAB_URL is refused before any request.
        let insecure = FakeTransport()
        await #expect(throws: GitLabToolsError.self) {
            try await GitLabSetupRunner.configureFromEnvironment(
                runtime: runtime(insecure, ["ZENCODE_GITLAB_URL": "http://gitlab.azienda.it", "GITLAB_TOKEN": Fixture.secret]), url: nil
            )
        }
        #expect(insecure.requests.isEmpty)
        expectNothingSaved()
    }

    @Test
    func statusShowsTheSavedInstanceAndClearRemovesOnlyTheCurrentProject() async throws {
        let (store, root) = Fixture.temporaryStore()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let alpha = Fixture.identity("alpha")
        let beta = Fixture.identity("beta")
        try store.save(instance: try .parse("https://azienda.it/gitlab"), username: "anna", token: Fixture.secret, project: alpha)
        try store.save(instance: .gitlabCom, username: "bruno", token: Fixture.otherSecret, project: beta)

        func runtime(_ project: GitLabProjectIdentity) -> (GLRuntime, FakeTransport) {
            let transport = FakeTransport()
            return (Fixture.runtime(transport, binding: store.load(projectKey: project.key), project: project, store: store), transport)
        }

        let (alphaRuntime, alphaTransport) = runtime(alpha)
        let status = try await GitLabSetupTool().execute(Fixture.args(#"{"action":"status"}"#), runtime: alphaRuntime)
        #expect(status.contains("Project: alpha (key \(alpha.key))"))
        #expect(status.contains("Instance: https://azienda.it/gitlab"))
        #expect(status.contains("User: @anna"))
        #expect(!status.contains(Fixture.secret))
        #expect(alphaTransport.requests.isEmpty)

        let cleared = try await GitLabSetupTool().execute(Fixture.args(#"{"action":"clear"}"#), runtime: alphaRuntime)
        #expect(cleared.contains("\"alpha\""))
        #expect(alphaTransport.requests.isEmpty)
        guard case .none = store.load(projectKey: alpha.key), case .valid = store.load(projectKey: beta.key) else {
            Issue.record("clear must remove alpha and keep beta.")
            return
        }

        let (emptyRuntime, _) = runtime(alpha)
        let empty = try await GitLabSetupTool().execute(Fixture.args(#"{"action":"status"}"#), runtime: emptyRuntime)
        #expect(empty.contains("Binding: none for this project."))
        #expect(empty.contains("https://gitlab.com"))
        let again = try await GitLabSetupTool().execute(Fixture.args(#"{"action":"clear"}"#), runtime: emptyRuntime)
        #expect(again.contains("nothing was removed"))

        let invalidRuntime = Fixture.runtime(
            FakeTransport(), binding: .invalid("a token is stored without the instance URL."), project: alpha, store: store
        )
        let invalid = try await GitLabSetupTool().execute(Fixture.args(#"{"action":"status"}"#), runtime: invalidRuntime)
        #expect(invalid.contains("not valid"))

        await #expect(throws: GitLabToolsError.self) {
            try await GitLabSetupTool().execute(Fixture.args(#"{"action":"login"}"#), runtime: emptyRuntime)
        }
    }

    @Test
    func authStatusReportsTheBindingWithoutTheToken() async throws {
        let project = Fixture.identity("alpha")
        let transport = FakeTransport([
            Self.userReply, Self.tokenReply, .init(body: #"{"version":"17.5.1-ee","revision":"abc123"}"#)
        ])
        let runtime = Fixture.runtime(
            transport, binding: Fixture.binding(url: "https://azienda.it/gitlab", project: project),
            origin: "git@azienda.it:team/sub/app.git",
            environment: ["ZENCODE_GITLAB_URL": "https://env.example", "GITLAB_TOKEN": "env-token"], project: project
        )
        let output = try await GitLabAuthStatusTool().execute(Fixture.args("{}"), runtime: runtime)
        #expect(transport.requests.map { $0.url?.absoluteString } == [
            "https://azienda.it/gitlab/api/v4/user",
            "https://azienda.it/gitlab/api/v4/personal_access_tokens/self",
            "https://azienda.it/gitlab/api/v4/version"
        ])
        #expect(output.contains("Project: alpha (key \(project.key))"))
        #expect(output.contains("Instance: https://azienda.it/gitlab"))
        #expect(output.contains("Credential source: project binding (gitlab.setup)"))
        #expect(output.contains("authenticated as @anna (Anna Rossi)"))
        #expect(output.contains("Scopes: api, read_user"))
        #expect(output.contains("Token expiry: 2027-06-30"))
        #expect(output.contains("Instance version: 17.5.1-ee (revision abc123)"))
        #expect(output.contains("Default GitLab project: team/sub/app"))
        #expect(!output.contains("Warning"))
        #expect(!output.contains(Fixture.secret))
        #expect(!output.contains("env-token"))
    }

    @Test
    func authStatusWarnsWhenOriginPointsElsewhereAndDescribesOtherSources() async throws {
        let mismatch = FakeTransport([Self.userReply, Self.tokenReply, .init(body: #"{"version":"17.0.0"}"#)])
        let warned = try await GitLabAuthStatusTool().execute(
            Fixture.args("{}"),
            runtime: Fixture.runtime(mismatch, binding: Fixture.binding(url: "https://gitlab.azienda.it"), origin: "git@gitlab.com:acme/demo.git")
        )
        #expect(warned.contains("Warning: the origin remote points to gitlab.com, not to the instance in use (gitlab.azienda.it)"))
        #expect(warned.contains("Default GitLab project: none detected"))
        #expect(mismatch.requests.allSatisfy { $0.url?.host == "gitlab.azienda.it" })

        let environment = FakeTransport([Self.userReply, .init(status: 404), .init(status: 401)])
        let fromEnvironment = try await GitLabAuthStatusTool().execute(
            Fixture.args("{}"),
            runtime: Fixture.runtime(environment, binding: GitLabBindingState.none, environment: ["ZENCODE_GITLAB_TOKEN": Fixture.secret])
        )
        #expect(fromEnvironment.contains("Credential source: environment variable ZENCODE_GITLAB_TOKEN"))
        #expect(fromEnvironment.contains("Scopes: not reported"))
        #expect(fromEnvironment.contains("Instance version: not available"))
        #expect(!fromEnvironment.contains(Fixture.secret))

        let anonymous = FakeTransport([.init(status: 401, body: #"{"message":"401 Unauthorized"}"#)])
        let none = try await GitLabAuthStatusTool().execute(
            Fixture.args("{}"), runtime: Fixture.runtime(anonymous, binding: GitLabBindingState.none)
        )
        #expect(none.contains("Credential source: none (unauthenticated)"))
        #expect(none.contains("only public, read-only calls work"))
        #expect(none.contains("gitlab.setup"))
        #expect(anonymous.requests.map { $0.url?.path } == ["/api/v4/version"])

        let rejected = FakeTransport([.init(status: 401, body: #"{"message":"401 Unauthorized"}"#)])
        let expired = try await GitLabAuthStatusTool().execute(Fixture.args("{}"), runtime: Fixture.runtime(rejected))
        #expect(expired.contains("the token was rejected (HTTP 401"))

        let broken = try await GitLabAuthStatusTool().execute(
            Fixture.args("{}"), runtime: Fixture.runtime(FakeTransport(), binding: .invalid("a token is stored without the instance URL."))
        )
        #expect(broken.contains("is not valid"))
    }

    @Test
    func setupPageNamesTheProjectAndNeverContainsAToken() {
        let context = GitLabSetupPageContext(
            projectName: "alpha <script>", workingDirectory: "/Users/x/Projects/alpha \"q\"",
            projectKey: "alpha-0123456789abcdef01234567", prefilledURL: "https://azienda.it/gitlab"
        )
        let page = GitLabSetupPage.form(context: context, url: context.prefilledURL, error: "Bad <b>", formToken: "form-token")
        #expect(page.contains("alpha &lt;script&gt;"))
        #expect(!page.contains("alpha <script>"))
        #expect(page.contains("/Users/x/Projects/alpha &quot;q&quot;"))
        #expect(page.contains("alpha-0123456789abcdef01234567"))
        #expect(page.contains("name=\"url\" type=\"url\" value=\"https://azienda.it/gitlab\""))
        #expect(page.contains("name=\"token\" type=\"password\""))
        #expect(!page.contains("name=\"token\" type=\"password\" value"))
        #expect(page.contains("href=\"https://azienda.it/gitlab/-/user_settings/personal_access_tokens?name=ZenCODE&amp;scopes=api\""))
        #expect(page.contains("href=\"https://azienda.it/gitlab/-/profile/personal_access_tokens?name=ZenCODE&amp;scopes=api\""))
        #expect(page.contains("SSO"))
        #expect(page.contains("SAML"))
        #expect(page.contains("Bad &lt;b&gt;"))
        #expect(page.contains("value=\"form-token\""))

        // An invalid value in the URL field falls back to gitlab.com links.
        let fallback = GitLabSetupPage.form(context: context, url: "http://x\"><script>", error: nil, formToken: "t")
        #expect(fallback.contains("href=\"https://gitlab.com/-/user_settings/personal_access_tokens"))
        #expect(!fallback.contains("\"><script>"))
    }
}
