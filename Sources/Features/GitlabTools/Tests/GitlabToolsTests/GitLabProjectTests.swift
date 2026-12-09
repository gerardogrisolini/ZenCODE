import Foundation
import Testing
@testable import GitlabTools

@Suite
struct GitLabProjectKeyTests {
    @Test
    func sha256MatchesKnownVectors() {
        #expect(GitLabSHA256.hex([]) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(GitLabSHA256.hex(Array("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // Longer than one block.
        #expect(GitLabSHA256.hex(Array(String(repeating: "a", count: 200).utf8))
            == "c2a908d98f5df987ade41b5fce213067efbcc21ef2240212a41e54b5e7c28ae5")
    }

    /// Vectors are the names of real directories the host created under
    /// `~/.zencode/sessions`, `~/.zencode/projects`, and `~/.zencode/memory`
    /// with `ProjectStorageKey.key(for:)` (read on 2026-12-08, never written).
    @Test(arguments: [
        ("/Users/gerardo/Projects/ZenCODE", "ZenCODE-2eaf08dfa355aa95e7866008"),
        ("/Users/gerardo/Projects/App-Ist-3.0-IOS", "App-Ist-3.0-IOS-a6fe903098d08db12210fc31"),
        ("/Users/gerardo/Projects/MECOM-APP-IOS-2-x", "MECOM-APP-IOS-2-x-321fdd206783cfeb0075870e"),
        ("/Users/gerardo/Projects", "Projects-04e2a9728af7584043c5d58a"),
        ("/tmp", "tmp-cf10d3eb4b80f1fdd74306ab"),
        // The filesystem root is its own name and has an empty stem.
        ("/", "project-8a5edab282632443219e051e")
    ])
    func keyMatchesTheHostForRealProjectDirectories(path: String, expected: String) {
        #expect(GitLabProjectKey.key(for: URL(fileURLWithPath: path, isDirectory: true)) == expected)
        #expect(GitLabProjectIdentity(workingDirectory: URL(fileURLWithPath: path)).key == expected)
    }

    @Test
    func keyFollowsTheHostRulesForStemAndName() {
        // Digests computed independently with `shasum -a 256`.
        #expect(GitLabProjectKey.key(forProjectName: "il Cubatore") == "il_Cubatore-673b8c6fe6e87c8f0c7f69a3")
        #expect(GitLabProjectKey.key(forProjectName: "!!!") == "project-e84c538e7fe250730ef62de2")
        // Runs of other characters collapse to one "_"; ".", "_", "-" are trimmed at the ends.
        #expect(GitLabProjectKey.stem(for: "  a  /  b  ") == "a_b")
        #expect(GitLabProjectKey.stem(for: "..hidden--") == "hidden")
        #expect(GitLabProjectKey.stem(for: String(repeating: "x", count: 100)).count == 64)

        // Name: last component of the standardized path, trimmed, NFC.
        #expect(GitLabProjectKey.projectName(for: URL(fileURLWithPath: "/a/b/../demo/")) == "demo")
        let decomposed = "Caffe\u{0300} Bar"
        let composed = "Caff\u{00E8} Bar"
        #expect(GitLabProjectKey.projectName(for: URL(fileURLWithPath: "/x/\(decomposed)")) == composed)
        #expect(GitLabProjectKey.key(for: URL(fileURLWithPath: "/x/\(decomposed)")) == "Caff\u{00E8}_Bar-28eb59b8e1ead65a7f9120cc")
        #expect(GitLabProjectKey.key(for: URL(fileURLWithPath: "/y/\(composed)")) == "Caff\u{00E8}_Bar-28eb59b8e1ead65a7f9120cc")

        // Same folder name, different parents: the same project by the host's design.
        #expect(GitLabProjectKey.key(for: URL(fileURLWithPath: "/one/demo")) == GitLabProjectKey.key(for: URL(fileURLWithPath: "/two/demo")))
        #expect(GitLabProjectKey.key(for: URL(fileURLWithPath: "/one/demo")) != GitLabProjectKey.key(for: URL(fileURLWithPath: "/one/Demo")))
    }
}

@Suite
struct GitLabInstanceTests {
    @Test(arguments: [
        ("https://gitlab.com", "https://gitlab.com"),
        ("https://gitlab.com/", "https://gitlab.com"),
        ("  HTTPS://GitLab.Example.COM///  ", "https://gitlab.example.com"),
        ("https://azienda.it/gitlab", "https://azienda.it/gitlab"),
        ("https://azienda.it/gitlab/", "https://azienda.it/gitlab"),
        ("https://azienda.it/tools/gitlab/", "https://azienda.it/tools/gitlab"),
        ("https://gitlab.azienda.it:8443", "https://gitlab.azienda.it:8443"),
        ("https://gitlab.azienda.it:443/", "https://gitlab.azienda.it"),
        ("https://azienda.it/gitlab/api/v4", "https://azienda.it/gitlab"),
        ("https://gitlab.com/api/v4/", "https://gitlab.com")
    ])
    func normalizesValidURLs(raw: String, expected: String) throws {
        #expect(try GitLabInstance.parse(raw).baseURL == expected)
    }

    @Test(arguments: [
        "", "   ", "gitlab.com", "http://gitlab.com", "ftp://gitlab.com", "ssh://git@gitlab.com",
        "https://user@gitlab.com", "https://user:pass@gitlab.com", "https://gitlab.com?x=1", "https://gitlab.com/?",
        "https://gitlab.com/#top", "https://gitlab.com/a/../b", "https://gitlab.com/a//b", "https://",
        "https:///path", "https://gitlab.com:99999", "https://git lab.com", "https://gitlab.com/a%2Fb",
        "https://gitlab..com", "javascript://gitlab.com"
    ])
    func rejectsUnsafeOrMalformedURLs(raw: String) {
        #expect(throws: GitLabToolsError.self) { try GitLabInstance.parse(raw) }
    }

    @Test
    func subPathInstanceBuildsItsOwnRoots() throws {
        let instance = try GitLabInstance.parse("https://azienda.it/gitlab/")
        #expect(instance.host == "azienda.it")
        #expect(instance.pathPrefix == "/gitlab")
        #expect(instance.restRoot == "/gitlab/api/v4")
        #expect(instance.tokenCreationURL == "https://azienda.it/gitlab/-/user_settings/personal_access_tokens?name=ZenCODE&scopes=api")
        #expect(instance.legacyTokenCreationURL == "https://azienda.it/gitlab/-/profile/personal_access_tokens?name=ZenCODE&scopes=api")
    }

    @Test
    func ownsOnlyAPIURLsOfTheSameOrigin() throws {
        let instance = try GitLabInstance.parse("https://azienda.it/gitlab")
        #expect(instance.owns(URL(string: "https://azienda.it/gitlab/api/v4/user")!))
        #expect(instance.owns(URL(string: "https://AZIENDA.it:443/gitlab/api/graphql")!))
        #expect(!instance.owns(URL(string: "http://azienda.it/gitlab/api/v4/user")!))
        #expect(!instance.owns(URL(string: "https://azienda.it/api/v4/user")!))
        #expect(!instance.owns(URL(string: "https://azienda.it/gitlab/uploads/x")!))
        #expect(!instance.owns(URL(string: "https://azienda.it:8443/gitlab/api/v4/user")!))
        #expect(!instance.owns(URL(string: "https://azienda.it.evil.example/gitlab/api/v4/user")!))
        #expect(!instance.owns(URL(string: "https://storage.example/gitlab/api/v4/user")!))
        #expect(!GitLabInstance.gitlabCom.owns(URL(string: "https://gitlab.com/api/v4/../../oauth/token")!))
    }
}

@Suite
struct GitLabRemoteTests {
    private let gitlabCom = GitLabInstance.gitlabCom

    @Test(arguments: [
        ("https://gitlab.com/acme/demo.git", "acme/demo"),
        ("https://gitlab.com/acme/demo", "acme/demo"),
        ("https://gitlab.com/acme/platform/tools/demo.git", "acme/platform/tools/demo"),
        ("https://oauth2:x@gitlab.com/acme/demo.git", "acme/demo"),
        ("git@gitlab.com:acme/demo.git", "acme/demo"),
        ("git@gitlab.com:acme/platform/tools/demo.git", "acme/platform/tools/demo"),
        ("ssh://git@gitlab.com/acme/demo.git", "acme/demo"),
        ("ssh://git@gitlab.com:2222/acme/sub/demo.git", "acme/sub/demo"),
        ("git+ssh://git@GitLab.com/acme/demo.git/", "acme/demo")
    ])
    func parsesRemotesOfTheInstance(remote: String, expected: String) throws {
        let parsed = try #require(GitLabRemote.parse(remote))
        #expect(parsed.projectPath(on: gitlabCom) == expected)
    }

    @Test
    func parsesHostPortAndScheme() throws {
        let ssh = try #require(GitLabRemote.parse("ssh://git@gitlab.azienda.it:2222/team/sub/app.git"))
        #expect(ssh == GitLabRemote(scheme: "ssh", host: "gitlab.azienda.it", port: 2222, path: "team/sub/app"))
        #expect(ssh.suggestedInstanceURL == "https://gitlab.azienda.it")
        let https = try #require(GitLabRemote.parse("https://gitlab.azienda.it:8443/team/app.git"))
        #expect(https.suggestedInstanceURL == "https://gitlab.azienda.it:8443")
        let scp = try #require(GitLabRemote.parse("git@gitlab.azienda.it:team/app.git"))
        #expect(scp.suggestedInstanceURL == "https://gitlab.azienda.it")
        #expect(GitLabRemote.parse("") == nil)
        #expect(GitLabRemote.parse("/local/path/repo.git") == nil)
        #expect(GitLabRemote.parse("file:///local/repo.git") == nil)
    }

    @Test
    func subPathInstanceStripsThePrefixForHTTPSOnly() throws {
        let instance = try GitLabInstance.parse("https://azienda.it/gitlab")
        #expect(GitLabRemote.parse("https://azienda.it/gitlab/team/sub/app.git")?.projectPath(on: instance) == "team/sub/app")
        // SSH paths never include the relative URL root.
        #expect(GitLabRemote.parse("git@azienda.it:team/app.git")?.projectPath(on: instance) == "team/app")
        #expect(GitLabRemote.parse("ssh://git@azienda.it:2222/team/app.git")?.projectPath(on: instance) == "team/app")
        // An HTTPS remote outside the sub-path is not a project of this instance.
        #expect(GitLabRemote.parse("https://azienda.it/other/team/app.git")?.projectPath(on: instance) == nil)
    }

    @Test
    func remotesOfAnotherHostAreNotResolved() throws {
        let company = try GitLabInstance.parse("https://gitlab.azienda.it")
        #expect(GitLabRemote.parse("https://gitlab.com/acme/demo.git")?.projectPath(on: company) == nil)
        #expect(GitLabRemote.parse("git@github.com:acme/demo.git")?.projectPath(on: company) == nil)
        #expect(GitLabRemote.parse("https://gitlab.azienda.it:8443/acme/demo.git")?.projectPath(on: company) == nil)
        #expect(GitLabRemote.parse("https://gitlab.azienda.it/onlyone")?.projectPath(on: company) == nil)

        #expect(throws: GitLabToolsError.self) {
            try GitLabProjectResolver.resolve(explicit: nil, instance: company) { "https://gitlab.com/acme/demo.git" }
        }
        #expect(throws: GitLabToolsError.self) {
            try GitLabProjectResolver.resolve(explicit: nil, instance: company) { nil }
        }
        do {
            _ = try GitLabProjectResolver.resolve(explicit: nil, instance: company) { "git@github.com:acme/demo.git" }
            Issue.record("Expected the resolution to fail.")
        } catch {
            #expect(error.localizedDescription.contains("github.com"))
            #expect(error.localizedDescription.contains("Pass project"))
        }
    }

    @Test
    func explicitProjectWinsAndIsEncoded() throws {
        let company = try GitLabInstance.parse("https://gitlab.azienda.it")
        let byPath = try GitLabProjectResolver.resolve(explicit: "team/sub group".replacingOccurrences(of: " ", with: "-") + "/app", instance: company) { nil }
        #expect(byPath == .path("team/sub-group/app"))
        #expect(byPath.encoded == "team%2Fsub-group%2Fapp")
        #expect(byPath.apiPath == "/projects/team%2Fsub-group%2Fapp")
        #expect(try GitLabProjectResolver.resolve(explicit: " 4242 ", instance: company) { nil } == .id(4242))
        #expect(GitLabProjectRef.id(4242).apiPath == "/projects/4242")
        #expect(GitLabProjectRef.parse("team%2Fapp") == .path("team/app"))
        #expect(GitLabProjectRef.parse("team/app.git") == .path("team/app"))
        #expect(try GitLabProjectResolver.resolve(explicit: "https://gitlab.azienda.it/team/app", instance: company) { nil } == .path("team/app"))

        for invalid in ["app", "team/../app", "team//app", "team/a b", "0", "team/app?x", "https://gitlab.com/team/app"] {
            #expect(throws: GitLabToolsError.self, "\(invalid)") {
                try GitLabProjectResolver.resolve(explicit: invalid, instance: company) { nil }
            }
        }
    }
}
