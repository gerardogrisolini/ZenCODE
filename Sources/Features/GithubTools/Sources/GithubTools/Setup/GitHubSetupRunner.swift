import Foundation
import ToolCore

enum GitHubAuthenticationReason: Sendable {
    case manual
    case missingCredentials
    case invalidCredentials

    var message: String {
        switch self {
        case .manual:
            return "Store a GitHub token for the ZenCODE GitHub tools."
        case .missingCredentials:
            return "No GitHub token was found. Paste a token to continue."
        case .invalidCredentials:
            return "The stored GitHub token is not valid. Paste a new token to continue."
        }
    }
}

enum GitHubSetupRunner {
    /// `--setup` entry point for running the flow from a terminal.
    static func run() async -> Int32 {
        do {
            writeLine(try await configure(environment: ProcessInfo.processInfo.environment), stderr: true)
            return 0
        } catch {
            writeLine("", stderr: true)
            writeLine("ZenCODE: \(error.localizedDescription)", stderr: true)
            return 1
        }
    }

    /// Validates a candidate token against `GET /user` and returns the login.
    static func validate(token: String, transport: any GitHubTransport = GitHubURLSessionTransport()) async throws -> String {
        let client = GitHubClient(token: GitHubToken(value: token, source: .credentialStore), transport: transport)
        let user = try await client.json(GitHubRequest("GET", "/user"))
        guard let login = user.str("login") else {
            throw GitHubToolsError.invalidConfiguration("GitHub did not return an account for this token.")
        }
        return login
    }

    /// On macOS the user pastes the token in a local browser page. Elsewhere
    /// the token comes from the environment and is only validated.
    static func configure(environment: [String: String]) async throws -> String {
        #if os(macOS)
        let result = try await GitHubBrowserSetup.authenticate(reason: .manual)
        return "GitHub connected as \(result.accountName). The token is stored in the \(GitHubTokenSource.credentialStore.label)."
        #else
        for key in GitHubTokenResolver.environmentKeys {
            if let value = environment[key]?.nilIfBlank {
                let login = try await validate(token: value)
                return "GitHub connected as \(login) through the environment variable \(key). Nothing was stored."
            }
        }
        throw GitHubToolsError.setupUnavailable(
            "The browser setup page is available on macOS only. On this platform set ZENCODE_GITHUB_TOKEN, "
                + "GH_TOKEN, or GITHUB_TOKEN in the environment that launches ZenCODE."
        )
        #endif
    }

    static func clear() throws -> String {
        try GitHubCredentialStore.remove()
        return "The stored GitHub token was removed from the feature credential store. "
            + "Tokens from environment variables or the git credential helper are unaffected."
    }
}
