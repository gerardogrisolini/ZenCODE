import Foundation
import ToolCore

/// Jira configuration supplied through environment variables (used on
/// platforms without the browser setup form).
enum JiraEnvironmentConfiguration {
    static let siteURLKey = "ZENCODE_JIRA_SITE_URL"
    static let emailKey = "ZENCODE_JIRA_EMAIL"
    static let apiTokenKey = "ZENCODE_JIRA_API_TOKEN"
    static let allKeys = [siteURLKey, emailKey, apiTokenKey]

    static func resolve(
        environment: [String: String]
    ) throws -> (configuration: JiraStoredConfiguration, apiToken: String)? {
        func value(_ key: String) -> String? {
            environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        }
        let site = value(siteURLKey)
        let email = value(emailKey)
        let token = value(apiTokenKey)

        if site == nil, email == nil, token == nil {
            return nil
        }
        guard let site, let email, let token else {
            let missing = allKeys.filter { value($0) == nil }
            throw JiraToolsError.environmentConfigurationRequired(missing: missing)
        }
        let configuration = try JiraStoredConfiguration(siteURLString: site, email: email)
        return (configuration, token)
    }
}
