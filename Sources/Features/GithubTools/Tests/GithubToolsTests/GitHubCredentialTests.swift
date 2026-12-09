import Foundation
import Testing
@testable import GithubTools

@Suite
struct GitHubTokenResolverTests {
    private func resolver(
        stored: String? = nil,
        environment: [String: String] = [:],
        git: String? = nil
    ) -> GitHubTokenResolver {
        GitHubTokenResolver(storedToken: { stored }, environment: environment, gitCredentialToken: { git })
    }

    private let fullEnvironment = [
        "ZENCODE_GITHUB_TOKEN": "zen-token", "GH_TOKEN": "gh-token", "GITHUB_TOKEN": "github-token"
    ]

    @Test
    func credentialStoreComesFirst() {
        let token = resolver(stored: "stored-token", environment: fullEnvironment, git: "git-token").resolve()
        #expect(token?.value == "stored-token")
        #expect(token?.source == .credentialStore)
    }

    @Test
    func environmentVariablesFollowInOrder() {
        var environment = fullEnvironment
        #expect(resolver(environment: environment, git: "git-token").resolve()?.source == .environment("ZENCODE_GITHUB_TOKEN"))
        environment["ZENCODE_GITHUB_TOKEN"] = nil
        #expect(resolver(environment: environment, git: "git-token").resolve()?.source == .environment("GH_TOKEN"))
        environment["GH_TOKEN"] = "   "
        let last = resolver(environment: environment, git: "git-token").resolve()
        #expect(last?.source == .environment("GITHUB_TOKEN"))
        #expect(last?.value == "github-token")
    }

    @Test
    func gitCredentialHelperIsTheLastFallback() {
        let token = resolver(git: "git-token").resolve()
        #expect(token?.value == "git-token")
        #expect(token?.source == .gitCredentialHelper)
        #expect(resolver().resolve() == nil)
    }

    @Test
    func gitHelperIsNotConsultedWhenAnEarlierSourceHasAToken() {
        let resolver = GitHubTokenResolver(
            storedToken: { nil },
            environment: ["GH_TOKEN": "gh-token"],
            gitCredentialToken: {
                Issue.record("git credential fill must not run when the environment has a token.")
                return "git-token"
            }
        )
        #expect(resolver.resolve()?.value == "gh-token")
    }

    @Test
    func tokenDescriptionIsRedacted() {
        let token = GitHubToken(value: Fixture.secret, source: .environment("GH_TOKEN"))
        #expect(!"\(token)".contains(Fixture.secret))
        #expect(!String(reflecting: token).contains(Fixture.secret))
        #expect("\(token)".contains("GH_TOKEN"))
    }

    @Test
    func parsesGitCredentialOutput() {
        let output = "protocol=https\nhost=github.com\nusername=octo\npassword=gho_abc=123\n"
        #expect(GitHubGitCredential.parsePassword(output) == "gho_abc=123")
        #expect(GitHubGitCredential.parsePassword("protocol=https\nhost=github.com\n") == nil)
        #expect(GitHubGitCredential.parsePassword("password=\n") == nil)
    }
}

// Nested in `GitHubProcessEnvironmentSuite` (serialized) because it mutates
// `ZENCODE_SUPPORT_DIRECTORY`; the real `~/.zencode` is never touched.
extension GitHubProcessEnvironmentSuite {
    @Suite
    struct GitHubCredentialStoreTests {
        @Test
        func tokenRoundTripsThroughTheIsolatedFileStore() throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("github-credential-store-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            setenv("ZENCODE_SUPPORT_DIRECTORY", directory.path, 1)
            defer { unsetenv("ZENCODE_SUPPORT_DIRECTORY") }

            let credentials = directory
                .appendingPathComponent("github", isDirectory: true)
                .appendingPathComponent("credentials", isDirectory: true)
            let tokenFile = credentials.appendingPathComponent(
                GitHubFileCredentialStore.fileName(forAccount: GitHubCredentialStore.account), isDirectory: false
            )

            #expect(throws: GitHubToolsError.missingCredentials) { try GitHubCredentialStore.load() }
            try GitHubCredentialStore.save(Fixture.secret)
            #expect(FileManager.default.fileExists(atPath: tokenFile.path))
            #expect(try Self.permissions(atPath: tokenFile.path) == 0o600)
            #expect(try Self.permissions(atPath: credentials.path) == 0o700)
            #expect(try GitHubCredentialStore.load() == Fixture.secret)

            let resolved = GitHubTokenResolver(
                storedToken: { try? GitHubCredentialStore.load() },
                environment: ["GH_TOKEN": "gh-token"],
                gitCredentialToken: { nil }
            ).resolve()
            #expect(resolved?.source == .credentialStore)

            try GitHubCredentialStore.remove()
            #expect(!FileManager.default.fileExists(atPath: tokenFile.path))
            #expect(throws: GitHubToolsError.missingCredentials) { try GitHubCredentialStore.load() }
        }

        private static func permissions(atPath path: String) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
            return permissions.intValue & 0o777
        }
    }
}
