import FeatureKit
import Foundation
import ToolCore

/// Where the token in use came from. Only this label is ever shown.
enum GitHubTokenSource: Sendable, Equatable {
    case credentialStore
    case environment(String)
    case gitCredentialHelper

    var label: String {
        switch self {
        case .credentialStore: return "feature credential store (github.setup)"
        case let .environment(name): return "environment variable \(name)"
        case .gitCredentialHelper: return "git credential helper for github.com"
        }
    }
}

/// A resolved token. Its description is redacted so it cannot leak through
/// string interpolation or debug output.
struct GitHubToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String
    let source: GitHubTokenSource

    var description: String { "<redacted GitHub token from \(source.label)>" }
    var debugDescription: String { description }
}

/// Resolves the token in this order: feature credential store,
/// `ZENCODE_GITHUB_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`, and last
/// `git credential fill` for github.com (held in memory only).
struct GitHubTokenResolver: Sendable {
    static let environmentKeys = ["ZENCODE_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"]

    var storedToken: @Sendable () -> String?
    var environment: [String: String]
    var gitCredentialToken: @Sendable () -> String?

    func resolve() -> GitHubToken? {
        if let stored = storedToken()?.nilIfBlank {
            return GitHubToken(value: stored, source: .credentialStore)
        }
        for key in Self.environmentKeys {
            if let value = environment[key]?.nilIfBlank {
                return GitHubToken(value: value, source: .environment(key))
            }
        }
        if let value = gitCredentialToken()?.nilIfBlank {
            return GitHubToken(value: value, source: .gitCredentialHelper)
        }
        return nil
    }

    static func live(environment: [String: String]) -> GitHubTokenResolver {
        GitHubTokenResolver(
            storedToken: { try? GitHubCredentialStore.load() },
            environment: environment,
            gitCredentialToken: { GitHubGitCredential.fill(environment: environment) }
        )
    }
}

/// Last-resort lookup through `git credential fill`. Never interactive, and
/// the secret is only parsed in memory.
enum GitHubGitCredential {
    static func fill(environment: [String: String]) -> String? {
        var processEnvironment = environment
        processEnvironment["GIT_TERMINAL_PROMPT"] = "0"
        processEnvironment["GIT_ASKPASS"] = ""
        processEnvironment["SSH_ASKPASS"] = ""
        processEnvironment["GCM_INTERACTIVE"] = "never"
        guard let output = FeatureProcessCapture.run(
            ["git", "-c", "credential.interactive=never", "credential", "fill"],
            environment: processEnvironment,
            stdin: "protocol=https\nhost=github.com\n\n",
            timeout: 5
        ), output.status == 0 else {
            return nil
        }
        return parsePassword(output.stdout)
    }

    static func parsePassword(_ output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("password=") {
                return String(line.dropFirst("password=".count)).nilIfBlank
            }
        }
        return nil
    }
}
