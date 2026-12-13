import Foundation

/// Every failure a Confluence tool reports. Descriptions are written for the
/// agent and the user: they say what happened and what to do next.
///
/// HTTP and network failures are described with local wording only. Nothing
/// from an error response (its message fields, its body) or from an unexpected
/// transport error is ever included: such text is outside the feature's
/// control and could carry credentials, confidential content, or instructions.
enum ConfluenceToolsError: LocalizedError, Equatable {
    case invalidArgument(String)
    case notConfigured(path: String)
    case invalidConfiguration(String)
    case missingCredentials(directory: String)
    case authenticationFailed
    case accessDenied(resource: String)
    case notFound(resource: String)
    case badRequest(resource: String)
    case rateLimited(retryAfter: String?)
    case serverError(statusCode: Int)
    case unexpectedStatus(statusCode: Int)
    case redirectRefused(statusCode: Int)
    case requestRejected(String)
    case transport(String)
    case invalidResponse(String)

    /// How to complete the Atlassian configuration. The token is never asked
    /// for in the conversation.
    static let setupGuidance = """
        The Confluence tools read the Atlassian Cloud site, email, and API token that the ZenCODE Jira tools store \
        (jira.json and jira/credentials/ in the ZenCODE support directory); they never write or ask for them. \
        To complete the configuration, install the Jira tools (`zen --install-features jira-tools`) and run their \
        setup once: on macOS call jira.search or run `jira-tools-feature --setup` and fill in the local browser form; \
        on Linux or WSL set ZENCODE_JIRA_SITE_URL, ZENCODE_JIRA_EMAIL, and ZENCODE_JIRA_API_TOKEN in the environment \
        of `zen` for that first Jira call. Do not paste the API token into the chat.
        """

    var errorDescription: String? {
        switch self {
        case let .invalidArgument(message):
            return message
        case let .notConfigured(path):
            return "Confluence is not configured: no Atlassian site configuration was found at \(path). \(Self.setupGuidance)"
        case let .invalidConfiguration(message):
            return "\(message) \(Self.setupGuidance)"
        case let .missingCredentials(directory):
            return "The Atlassian API token for the configured account was not found in \(directory). \(Self.setupGuidance)"
        case .authenticationFailed:
            return "Confluence rejected the stored Atlassian credentials (HTTP 401): the email or API token is not valid "
                + "for this site, or the token was revoked or expired. "
                + "Create a new API token in the Atlassian account settings and run the Jira tools setup again. "
                + "Do not paste the API token into the chat."
        case let .accessDenied(resource):
            return "Confluence denied access to \(resource) (HTTP 403): the credentials are valid, but the account lacks "
                + "permission for it."
        case let .notFound(resource):
            return "Confluence did not find \(resource) (HTTP 404): it does not exist, was removed, or the account "
                + "cannot view it."
        case let .badRequest(resource):
            return "Confluence rejected the request for \(resource) (HTTP 400). Check the arguments"
                + " (for confluence.search, the CQL syntax; for a cursor, that it comes from the same tool and arguments)."
        case let .rateLimited(retryAfter):
            if let retryAfter {
                return "Confluence rate limit exceeded (HTTP 429). Retry-After: \(retryAfter). Wait before calling again."
            }
            return "Confluence rate limit exceeded (HTTP 429). No usable Retry-After was provided; wait before calling again."
        case let .serverError(statusCode):
            return "Confluence is temporarily unavailable (HTTP \(statusCode)). Retry later."
        case let .unexpectedStatus(statusCode):
            return "Confluence request failed with HTTP \(statusCode)."
        case let .redirectRefused(statusCode):
            return "Confluence answered with a redirect (HTTP \(statusCode)) that was not followed: the Confluence "
                + "tools never follow redirects, so the credentials are only ever sent to the read API of the "
                + "configured site. Check the configured Atlassian site URL."
        case let .requestRejected(message):
            return message
        case let .transport(message):
            return "Network error while contacting Confluence: \(message)"
        case let .invalidResponse(message):
            return message
        }
    }
}
