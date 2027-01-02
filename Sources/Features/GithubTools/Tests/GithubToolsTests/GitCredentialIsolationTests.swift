import Foundation
import Testing
@testable import GithubTools

/// No test starts git: only the invocation that would run is checked, on
/// placeholder values.
@Suite
struct GitCredentialIsolationTests {
    private let baseEnvironment = [
        "HOME": "/home/example",
        "XDG_CONFIG_HOME": "/home/example/.config",
        "PATH": "/usr/bin:/bin",
        "PWD": "/home/example/project",
        "OLDPWD": "/home/example/project/sub"
    ]

    @Test
    func gitRunsOutsideEveryRepositoryWithoutTheCallersGitVariables() throws {
        var environment = baseEnvironment
        for key in [
            "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_CEILING_DIRECTORIES",
            "GIT_CONFIG", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_NOSYSTEM",
            "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_PARAMETERS",
            "GIT_EXEC_PATH", "GIT_TRACE", "GIT_TRACE_SETUP", "GIT_SSH_COMMAND",
            "GCM_TRACE", "GCM_TRACE_SECRETS", "GCM_TRACE_MSAUTH"
        ] {
            environment[key] = "placeholder"
        }
        environment["GCM_CREDENTIAL_STORE"] = "cache"

        let invocation = try #require(GitHubGitCredential.invocation(environment: environment))

        #expect(invocation.workingDirectory.path == "/")
        #expect(invocation.environment["PWD"] == "/")
        #expect(invocation.environment["OLDPWD"] == nil)
        #expect(!invocation.environment.values.contains { $0.contains("/home/example/project") })
        #expect(invocation.arguments == ["git", "-c", "credential.interactive=never", "credential", "fill"])
        let gitKeys = invocation.environment.keys.filter { $0.hasPrefix("GIT_") }.sorted()
        #expect(gitKeys == ["GIT_ASKPASS", "GIT_TERMINAL_PROMPT"])
        #expect(invocation.environment.keys.allSatisfy { !$0.hasPrefix("GCM_TRACE") })
        // What the user's own helpers need is kept.
        #expect(invocation.environment["HOME"] == "/home/example")
        #expect(invocation.environment["XDG_CONFIG_HOME"] == "/home/example/.config")
        #expect(invocation.environment["GCM_CREDENTIAL_STORE"] == "cache")
    }

    @Test
    func gitNeverPrompts() throws {
        var environment = baseEnvironment
        environment["GIT_TERMINAL_PROMPT"] = "1"
        environment["GIT_ASKPASS"] = "/opt/example/askpass"
        environment["SSH_ASKPASS"] = "/opt/example/askpass"
        environment["GCM_INTERACTIVE"] = "always"

        let invocation = try #require(GitHubGitCredential.invocation(environment: environment))

        #expect(invocation.environment["GIT_TERMINAL_PROMPT"] == "0")
        #expect(invocation.environment["GIT_ASKPASS"] == "")
        #expect(invocation.environment["SSH_ASKPASS"] == "")
        #expect(invocation.environment["GCM_INTERACTIVE"] == "never")
        #expect(invocation.arguments.contains("credential.interactive=never"))
    }

    @Test
    func pathKeepsOnlyAbsoluteDirectories() throws {
        var environment = baseEnvironment
        environment["PATH"] = ".:bin::/usr/bin:./tools:/bin:"

        let invocation = try #require(GitHubGitCredential.invocation(environment: environment))

        #expect(invocation.environment["PATH"] == "/usr/bin:/bin")
    }

    @Test(arguments: [nil, "", ".:bin:./tools"] as [String?])
    func gitIsNotRunWithoutAnAbsolutePath(path: String?) {
        var environment = baseEnvironment
        environment["PATH"] = path

        #expect(GitHubGitCredential.invocation(environment: environment) == nil)
    }
}
