import Foundation

enum GitLabSetupGuidance {
    static let instruction = """
    No GitLab login is bound to this project. Call gitlab.setup: on macOS it opens a local browser page where the \
    user enters the instance URL and pastes a personal access token (the token never passes through the model), and \
    binds both to the current project only. Alternatively set ZENCODE_GITLAB_URL (default https://gitlab.com) and \
    ZENCODE_GITLAB_TOKEN or GITLAB_TOKEN in the environment that launches ZenCODE.
    """
}

enum GitLabToolsError: LocalizedError, Sendable, Equatable {
    case missingArgument(String)
    case invalidArgument(String)
    case authenticationRequired(tool: String)
    case confirmationRequired(tool: String)
    case projectNotResolved(String)
    case invalidInstanceURL(String)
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
        case let .authenticationRequired(tool):
            return "\(tool) needs an authenticated GitLab token. \(GitLabSetupGuidance.instruction)"
        case let .confirmationRequired(tool):
            return "\(tool) changes state on GitLab and requires confirm=true. Nothing was sent. "
                + "Ask the user for explicit approval first, then retry with confirm=true."
        case let .projectNotResolved(reason):
            return "Unable to determine the GitLab project: \(reason) Pass project as \"group/subgroup/name\" or a numeric id."
        case let .invalidInstanceURL(message):
            return "Invalid GitLab instance URL: \(message)"
        case let .invalidConfiguration(message):
            return message
        case let .browserSetupFailed(message):
            return message
        case .browserSetupTimedOut:
            return "GitLab setup timed out before a login was submitted in the browser."
        case let .setupUnavailable(message):
            return message
        case let .api(status, message):
            return "GitLab API error: HTTP \(status) \(message)"
        case let .transport(message):
            return "GitLab request failed: \(message)"
        }
    }
}
