import Foundation

enum GitHubSetupGuidance {
    static let instruction = """
    No GitHub token is configured. Call github.setup: it opens a local browser page where the user pastes a \
    personal access token (the token never passes through the model). Alternatively set ZENCODE_GITHUB_TOKEN, \
    GH_TOKEN, or GITHUB_TOKEN in the environment that launches ZenCODE.
    """
}

enum GitHubToolsError: LocalizedError, Sendable, Equatable {
    case missingArgument(String)
    case invalidArgument(String)
    case missingCredentials
    case authenticationRequired(tool: String)
    case confirmationRequired(tool: String)
    case repositoryNotResolved(String)
    case invalidConfiguration(String)
    case browserSetupFailed(String)
    case browserSetupTimedOut
    case setupUnavailable(String)
    case api(status: Int, message: String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case let .missingArgument(name):
            return "Missing required argument: \(name)."
        case let .invalidArgument(message):
            return "Invalid argument: \(message)"
        case .missingCredentials:
            return GitHubSetupGuidance.instruction
        case let .authenticationRequired(tool):
            return "\(tool) needs an authenticated GitHub token. \(GitHubSetupGuidance.instruction)"
        case let .confirmationRequired(tool):
            return "\(tool) changes state on GitHub and requires confirm=true. Nothing was sent. "
                + "Ask the user for explicit approval first, then retry with confirm=true."
        case let .repositoryNotResolved(reason):
            return "Unable to determine the GitHub repository: \(reason) Pass repo as \"owner/name\"."
        case let .invalidConfiguration(message):
            return message
        case let .browserSetupFailed(message):
            return message
        case .browserSetupTimedOut:
            return "GitHub setup timed out before a token was submitted in the browser."
        case let .setupUnavailable(message):
            return message
        case let .api(status, message):
            return "GitHub API error: HTTP \(status) \(message)"
        case let .transport(message):
            return "GitHub request failed: \(message)"
        }
    }
}
