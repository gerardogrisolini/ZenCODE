import FeatureKit

enum JiraCredentialStore {
    private static var store: FeatureTokenFileStore { FeatureTokenFileStore(feature: "jira", service: "Jira") }

    static func load(account: String) throws -> String {
        guard let token = try store.load(account: account) else { throw JiraToolsError.missingCredentials }
        return token
    }

    static func save(_ apiToken: String, account: String) throws {
        try store.save(apiToken, account: account)
    }

    static func remove(account: String) throws {
        try store.remove(account: account)
    }
}
