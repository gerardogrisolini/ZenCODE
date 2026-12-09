import Testing
@testable import GithubTools

@Suite
struct GitHubRepositoryTests {
    @Test(arguments: [
        "https://github.com/octo/demo.git",
        "https://github.com/octo/demo",
        "https://github.com/octo/demo/",
        "https://user@github.com/octo/demo.git",
        "http://www.github.com/octo/demo.git",
        "git@github.com:octo/demo.git",
        "git@github.com:octo/demo",
        "ssh://git@github.com/octo/demo.git",
        "ssh://git@ssh.github.com:443/octo/demo.git",
        "git://github.com/octo/demo.git",
        "  https://GitHub.com/octo/demo.git\n"
    ])
    func parsesGitHubRemotes(remote: String) {
        let repository = GitHubRepository.parse(remoteURL: remote)
        #expect(repository?.owner == "octo")
        #expect(repository?.name == "demo")
    }

    @Test(arguments: [
        "https://gitlab.com/octo/demo.git",
        "git@bitbucket.org:octo/demo.git",
        "https://github.com.evil.example/octo/demo.git",
        "https://github.com/octo",
        "https://github.com/octo/demo/extra",
        "/local/path/demo.git",
        "file:///local/demo.git",
        ""
    ])
    func rejectsOtherRemotes(remote: String) {
        #expect(GitHubRepository.parse(remoteURL: remote) == nil)
    }

    @Test
    func keepsDotsAndDashesInNames() {
        let repository = GitHubRepository.parse(remoteURL: "git@github.com:my-org/my.repo-name.git")
        #expect(repository?.slug == "my-org/my.repo-name")
        #expect(repository?.apiPath == "/repos/my-org/my.repo-name")
    }

    @Test
    func rejectsSlugsThatCouldAlterThePath() {
        #expect(GitHubRepository.parse(slug: "octo/demo")?.slug == "octo/demo")
        #expect(GitHubRepository.parse(slug: "octo/../admin") == nil)
        #expect(GitHubRepository.parse(slug: "octo/demo?x=1") == nil)
        #expect(GitHubRepository.parse(slug: "octo/..") == nil)
        #expect(GitHubRepository.parse(slug: "octo") == nil)
        #expect(GitHubRepository.parse(slug: "a/b/c") == nil)
    }

    @Test
    func explicitRepoWinsOverOrigin() throws {
        let repository = try GitHubRepositoryResolver.resolve(explicit: "other/project") {
            "https://github.com/octo/demo.git"
        }
        #expect(repository.slug == "other/project")
        let fromURL = try GitHubRepositoryResolver.resolve(explicit: "https://github.com/other/project") { nil }
        #expect(fromURL.slug == "other/project")
    }

    @Test
    func fallsBackToOriginAndExplainsFailures() throws {
        #expect(try GitHubRepositoryResolver.resolve(explicit: nil) { "git@github.com:octo/demo.git" }.slug == "octo/demo")
        #expect(throws: GitHubToolsError.self) {
            try GitHubRepositoryResolver.resolve(explicit: nil) { nil }
        }
        #expect(throws: GitHubToolsError.self) {
            try GitHubRepositoryResolver.resolve(explicit: nil) { "https://gitlab.com/octo/demo.git" }
        }
        #expect(throws: GitHubToolsError.invalidArgument("repo must be \"owner/name\" or a github.com URL.")) {
            try GitHubRepositoryResolver.resolve(explicit: "not a repo") { nil }
        }
    }
}
