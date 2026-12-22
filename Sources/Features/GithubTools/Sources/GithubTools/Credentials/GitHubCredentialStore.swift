import FeatureKit

/// File-backed token of the single github.com account.
enum GitHubCredentialStore {
    private static let account = "github.com"
    private static var store: FeatureTokenFileStore { FeatureTokenFileStore(feature: "github", service: "GitHub") }

    static func load() throws -> String? {
        try store.load(account: account)
    }

    static func save(_ token: String) throws {
        try store.save(token, account: account)
    }

    static func remove() throws {
        try store.remove(account: account)
    }
}
