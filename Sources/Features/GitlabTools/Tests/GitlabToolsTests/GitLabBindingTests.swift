import FeatureKit
import Foundation
import Testing
@testable import GitlabTools

@Suite
struct GitLabBindingStoreTests {
    private func temporary() throws -> (store: GitLabBindingStore, root: URL) {
        let fixture = Fixture.temporaryStore()
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        return fixture
    }

    @Test
    func bindingRoundTripsWithPrivatePermissionsAndTheTokenStaysOutOfTheConfiguration() throws {
        let (store, root) = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = Fixture.identity("alpha")
        let instance = try GitLabInstance.parse("https://azienda.it/gitlab/")

        guard case .none = store.load(projectKey: project.key) else {
            Issue.record("Expected no binding before saving.")
            return
        }
        try store.save(instance: instance, username: "mario", token: Fixture.secret, project: project)

        let directory = try store.directoryURL(projectKey: project.key)
        let configurationURL = try store.configurationURL(projectKey: project.key)
        let tokenURL = try store.tokenURL(projectKey: project.key)
        #expect(directory.path == root.appendingPathComponent("gitlab/projects/\(project.key)").path)
        #expect(try Fixture.permissions(atPath: directory.path) == 0o700)
        #expect(try Fixture.permissions(atPath: store.rootURL.path) == 0o700)
        #expect(try Fixture.permissions(atPath: tokenURL.path) == 0o600)
        #expect(try Fixture.permissions(atPath: configurationURL.path) == 0o600)

        let configurationText = try String(contentsOf: configurationURL, encoding: .utf8)
        #expect(!configurationText.contains(Fixture.secret))
        #expect(!configurationText.lowercased().contains("token"))
        #expect(configurationText.contains("\"baseURL\" : \"https://azienda.it/gitlab\""))
        #expect(try String(contentsOf: tokenURL, encoding: .utf8) == Fixture.secret)
        // Nothing but the two files, and no staging leftovers.
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["config.json", "token"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.rootURL.path) == [project.key])

        guard case let .valid(binding) = store.load(projectKey: project.key) else {
            Issue.record("Expected a valid binding.")
            return
        }
        #expect(binding.instance == instance)
        #expect(binding.token == Fixture.secret)
        #expect(binding.configuration.baseURL == "https://azienda.it/gitlab")
        #expect(binding.configuration.username == "mario")
        #expect(binding.configuration.projectName == "alpha")
        #expect(binding.configuration.workingDirectory == project.workingDirectory.path)
        #expect(GitLabRenderer.date(binding.configuration.savedAt) != nil)
    }

    @Test
    func twoProjectsKeepSeparateInstancesAndTokensAndClearTouchesOnlyOne() throws {
        let (store, root) = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let alpha = Fixture.identity("alpha")
        let beta = Fixture.identity("beta")
        #expect(alpha.key != beta.key)

        try store.save(instance: try .parse("https://gitlab.com"), username: "anna", token: Fixture.secret, project: alpha)
        try store.save(instance: try .parse("https://gitlab.azienda.it"), username: "bruno", token: Fixture.otherSecret, project: beta)

        func credential(_ project: GitLabProjectIdentity, environment: [String: String] = [:]) throws -> GitLabCredential {
            try GitLabCredentialResolver.resolve(
                binding: store.load(projectKey: project.key), project: project, environment: environment
            )
        }
        // A hostile environment must not change either binding.
        let environment = ["ZENCODE_GITLAB_URL": "https://env.example", "ZENCODE_GITLAB_TOKEN": "env-token"]
        let first = try credential(alpha, environment: environment)
        #expect(first.instance.baseURL == "https://gitlab.com")
        #expect(first.token?.value == Fixture.secret)
        #expect(first.source == .projectBinding)
        #expect(first.username == "anna")
        let second = try credential(beta, environment: environment)
        #expect(second.instance.baseURL == "https://gitlab.azienda.it")
        #expect(second.token?.value == Fixture.otherSecret)
        #expect(second.username == "bruno")

        // A third project sees neither binding.
        let gamma = try credential(Fixture.identity("gamma"))
        #expect(gamma.token == nil)
        #expect(gamma.source == .none)
        #expect(gamma.instance == .gitlabCom)

        #expect(try store.clear(projectKey: alpha.key))
        #expect(try !store.clear(projectKey: alpha.key))
        guard case .none = store.load(projectKey: alpha.key) else {
            Issue.record("Expected the alpha binding to be gone.")
            return
        }
        let survivor = try credential(beta)
        #expect(survivor.instance.baseURL == "https://gitlab.azienda.it")
        #expect(survivor.token?.value == Fixture.otherSecret)
        #expect(try credential(alpha).token == nil)
    }

    @Test
    func rebindingReplacesInstanceAndTokenTogether() throws {
        let (store, root) = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = Fixture.identity("alpha")
        try store.save(instance: try .parse("https://gitlab.com"), username: "anna", token: Fixture.secret, project: project)
        try store.save(instance: try .parse("https://gitlab.azienda.it"), username: "anna.rossi", token: Fixture.otherSecret, project: project)
        guard case let .valid(binding) = store.load(projectKey: project.key) else {
            Issue.record("Expected a valid binding.")
            return
        }
        #expect(binding.instance.baseURL == "https://gitlab.azienda.it")
        #expect(binding.token == Fixture.otherSecret)
        #expect(binding.configuration.username == "anna.rossi")
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.rootURL.path) == [project.key])
    }

    /// A stored token without a valid saved instance URL is not a binding: it
    /// is never used, and nothing falls back to the environment silently.
    @Test
    func tokenWithoutASavedInstanceIsNotABinding() throws {
        let (store, root) = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = Fixture.identity("alpha")
        let environment = ["ZENCODE_GITLAB_URL": "https://env.example", "ZENCODE_GITLAB_TOKEN": "env-token"]

        func expectInvalid(_ comment: Comment) {
            guard case .invalid = store.load(projectKey: project.key) else {
                Issue.record("Expected an invalid binding: \(comment)")
                return
            }
            do {
                _ = try GitLabCredentialResolver.resolve(
                    binding: store.load(projectKey: project.key), project: project, environment: environment
                )
                Issue.record("Expected the resolution to fail: \(comment)")
            } catch {
                #expect(error.localizedDescription.contains("gitlab.setup"), comment)
                #expect(!error.localizedDescription.contains(Fixture.secret), comment)
            }
        }

        try store.save(instance: .gitlabCom, username: "anna", token: Fixture.secret, project: project)
        let configurationURL = try store.configurationURL(projectKey: project.key)
        let tokenURL = try store.tokenURL(projectKey: project.key)
        let validConfiguration = try Data(contentsOf: configurationURL)

        try FileManager.default.removeItem(at: configurationURL)
        expectInvalid("token only")

        try Data("{}".utf8).write(to: configurationURL)
        expectInvalid("configuration without a URL")

        for badURL in ["", "http://gitlab.com", "https://user:pw@gitlab.com", "https://gitlab.com/", "not a url"] {
            let text = String(decoding: validConfiguration, as: UTF8.self)
                .replacingOccurrences(of: "\"https://gitlab.com\"", with: "\"\(badURL)\"")
            try Data(text.utf8).write(to: configurationURL)
            expectInvalid("configuration with URL \"\(badURL)\"")
        }

        try validConfiguration.write(to: configurationURL)
        try FileManager.default.removeItem(at: tokenURL)
        expectInvalid("instance URL without a token")

        try Data("  \n".utf8).write(to: tokenURL)
        expectInvalid("blank token")

        // Clearing an invalid binding works, and then the environment applies.
        #expect(try store.clear(projectKey: project.key))
        let fallback = try GitLabCredentialResolver.resolve(
            binding: store.load(projectKey: project.key), project: project, environment: environment
        )
        #expect(fallback.source == .environment("ZENCODE_GITLAB_TOKEN"))
    }

    @Test
    func projectKeysCannotEscapeTheStore() {
        let store = Fixture.temporaryStore().store
        for key in ["", ".", "..", "a/b", "../x", "a\\b"] {
            #expect(throws: GitLabToolsError.self, "\(key)") { try store.directoryURL(projectKey: key) }
        }
    }
}

@Suite
struct GitLabCredentialResolverTests {
    private let project = Fixture.identity()

    private func resolve(_ binding: GitLabBindingState, _ environment: [String: String]) throws -> GitLabCredential {
        try GitLabCredentialResolver.resolve(binding: binding, project: project, environment: environment)
    }

    @Test
    func bindingComesFirstAndFixesTheInstance() throws {
        let environment = [
            "ZENCODE_GITLAB_URL": "https://env.example", "ZENCODE_GITLAB_TOKEN": "zen-token", "GITLAB_TOKEN": "gl-token"
        ]
        let credential = try resolve(Fixture.binding(url: "https://gitlab.azienda.it/gitlab"), environment)
        #expect(credential.instance.baseURL == "https://gitlab.azienda.it/gitlab")
        #expect(credential.token?.value == Fixture.secret)
        #expect(credential.source == .projectBinding)
        // An unusable ZENCODE_GITLAB_URL is irrelevant when a binding exists.
        #expect(try resolve(Fixture.binding(), ["ZENCODE_GITLAB_URL": "http://insecure"]).instance == .gitlabCom)
    }

    @Test
    func environmentFollowsInOrderWithGitLabComAsDefaultInstance() throws {
        var environment = ["ZENCODE_GITLAB_TOKEN": "zen-token", "GITLAB_TOKEN": "gl-token"]
        var credential = try resolve(.none, environment)
        #expect(credential.instance == .gitlabCom)
        #expect(credential.token?.value == "zen-token")
        #expect(credential.source == .environment("ZENCODE_GITLAB_TOKEN"))

        environment["ZENCODE_GITLAB_TOKEN"] = "   "
        environment["ZENCODE_GITLAB_URL"] = "https://gitlab.azienda.it/"
        credential = try resolve(.none, environment)
        #expect(credential.instance.baseURL == "https://gitlab.azienda.it")
        #expect(credential.token?.value == "gl-token")
        #expect(credential.source == .environment("GITLAB_TOKEN"))
    }

    @Test
    func withoutAnyCredentialOnlyTheInstanceIsResolved() throws {
        let anonymous = try resolve(.none, [:])
        #expect(anonymous.instance == .gitlabCom)
        #expect(anonymous.token == nil)
        #expect(anonymous.source == .none)
        let company = try resolve(.none, ["ZENCODE_GITLAB_URL": "https://gitlab.azienda.it"])
        #expect(company.instance.baseURL == "https://gitlab.azienda.it")
        #expect(company.token == nil)
        // GitHub variables and other tokens are never picked up.
        #expect(try resolve(.none, ["GITHUB_TOKEN": "x", "GH_TOKEN": "y", "CI_JOB_TOKEN": "z"]).token == nil)
    }

    @Test
    func unusableEnvironmentURLIsAnErrorNotASilentDefault() {
        for url in ["http://gitlab.azienda.it", "https://user:pw@gitlab.azienda.it", "gitlab.azienda.it"] {
            #expect(throws: GitLabToolsError.self, "\(url)") {
                try resolve(.none, ["ZENCODE_GITLAB_URL": url, "GITLAB_TOKEN": "gl-token"])
            }
        }
    }

    @Test
    func tokenDescriptionIsRedacted() {
        let token = GitLabToken(value: Fixture.secret, source: .environment("GITLAB_TOKEN"))
        #expect(!"\(token)".contains(Fixture.secret))
        #expect(!String(reflecting: token).contains(Fixture.secret))
        #expect("\(token)".contains("GITLAB_TOKEN"))
    }
}

// Nested in `GitLabProcessEnvironmentSuite` (serialized) because it mutates
// `ZENCODE_SUPPORT_DIRECTORY`; the real `~/.zencode` is never touched.
extension GitLabProcessEnvironmentSuite {
    @Suite
    struct GitLabDefaultStoreLocationTests {
        @Test
        func defaultStoreLivesUnderTheSupportDirectory() throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("gitlab-support-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            setenv("ZENCODE_SUPPORT_DIRECTORY", directory.path, 1)
            defer { unsetenv("ZENCODE_SUPPORT_DIRECTORY") }

            let store = GitLabBindingStore()
            let expectedRoot = directory.standardizedFileURL
                .appendingPathComponent("gitlab", isDirectory: true)
                .appendingPathComponent("projects", isDirectory: true)
            #expect(store.rootURL.path == expectedRoot.path)

            let project = Fixture.identity("alpha")
            try store.save(instance: .gitlabCom, username: "anna", token: Fixture.secret, project: project)
            let tokenPath = expectedRoot.appendingPathComponent(project.key).appendingPathComponent("token").path
            #expect(FileManager.default.fileExists(atPath: tokenPath))
            #expect(try Fixture.permissions(atPath: tokenPath) == 0o600)
            #expect(try Fixture.permissions(atPath: directory.appendingPathComponent("gitlab").path) == 0o700)

            guard case let .valid(binding) = GitLabBindingStore().load(projectKey: project.key) else {
                Issue.record("Expected a valid binding from the default store.")
                return
            }
            #expect(binding.instance == .gitlabCom)

            // The live runtime picks the binding from the working directory of
            // the call, and only that one.
            let bound = GLRuntime.live(FeatureContext(workingDirectory: project.workingDirectory, environment: [:]))
            #expect(bound.project == project)
            #expect(try bound.credential().source == .projectBinding)
            #expect(try bound.credential().token?.value == Fixture.secret)
            let sameNameElsewhere = GLRuntime.live(
                FeatureContext(workingDirectory: URL(fileURLWithPath: "/tmp/another-parent/alpha"), environment: [:])
            )
            #expect(try sameNameElsewhere.credential().source == .projectBinding)
            let other = GLRuntime.live(
                FeatureContext(workingDirectory: URL(fileURLWithPath: "/tmp/gitlab-tools-fixture/beta"), environment: [:])
            )
            #expect(other.project.key != project.key)
            #expect(try other.credential().token == nil)
            #expect(try other.credential().source == .none)
        }
    }
}
