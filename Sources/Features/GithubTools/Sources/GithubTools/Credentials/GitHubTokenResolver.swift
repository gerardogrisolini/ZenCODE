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
///
/// Only the helpers of the user's own and the system configuration answer:
/// git runs outside every repository and without the Git variables of the
/// caller, so neither the project nor its environment chooses the helper.
enum GitHubGitCredential {
    /// What is run, built apart from the run so that it can be checked.
    struct Invocation: Equatable {
        let arguments: [String]
        let environment: [String: String]
        let workingDirectory: URL
    }

    /// Variables of Git Credential Manager that write a trace, which can hold
    /// the secret, to a file or a stream.
    private static let traceKeys: Set<String> = ["GCM_TRACE", "GCM_TRACE_SECRETS", "GCM_TRACE_MSAUTH"]

    static func fill(environment: [String: String]) -> String? {
        guard let invocation = invocation(environment: environment),
              let output = FeatureProcessCapture.run(
                  invocation.arguments,
                  workingDirectory: invocation.workingDirectory,
                  environment: invocation.environment,
                  stdin: "protocol=https\nhost=github.com\n\n",
                  timeout: 5
              ), output.status == 0 else {
            return nil
        }
        return parsePassword(output.stdout)
    }

    /// Nil when `PATH` has no absolute directory: git is not run then.
    static func invocation(environment: [String: String]) -> Invocation? {
        // Every `GIT_*` variable goes: they name a repository, a work tree, a
        // configuration file or value, the directory of the git programs, or a
        // trace file.
        var child = environment.filter { !$0.key.hasPrefix("GIT_") && !traceKeys.contains($0.key) }
        // An empty or relative entry is looked up in the working directory.
        let path = (child["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
        guard !path.isEmpty else { return nil }
        child["PATH"] = path.joined(separator: ":")
        // The root is in no repository, so git reads no project configuration;
        // the helpers must not learn the project directory either.
        let workingDirectory = URL(fileURLWithPath: "/", isDirectory: true)
        child["PWD"] = workingDirectory.path
        child["OLDPWD"] = nil
        child["GIT_TERMINAL_PROMPT"] = "0"
        // Set and empty: git then asks neither `core.askPass` nor `SSH_ASKPASS`.
        child["GIT_ASKPASS"] = ""
        child["SSH_ASKPASS"] = ""
        child["GCM_INTERACTIVE"] = "never"
        return Invocation(
            arguments: ["git", "-c", "credential.interactive=never", "credential", "fill"],
            environment: child,
            workingDirectory: workingDirectory
        )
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
