import Foundation
import ToolCore

/// The Atlassian Cloud site and account the Confluence tools talk to.
///
/// This is a read-only view of the `jira.json` file written by the Jira tools
/// (`JiraStoredConfiguration`): same keys, same site URL normalization, same
/// credential account derivation. Keeping the three identical is what lets the
/// Confluence tools find the token the Jira setup stored.
struct AtlassianSiteConfiguration: Hashable, Sendable {
    /// Normalized `https://host[:port]` origin, without path, query, or fragment.
    let siteURL: URL
    let siteURLString: String
    let email: String

    /// Identical to `JiraStoredConfiguration.credentialAccount`.
    var credentialAccount: String {
        "\(siteURL.host ?? siteURLString)|\(email.lowercased())"
    }

    /// Host shown in tool output.
    var displayHost: String {
        siteURL.host ?? siteURLString
    }

    init(siteURLString: String, email: String) throws {
        let url = try Self.normalizedSiteURL(from: siteURLString)
        guard let email = email.nilIfBlank else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The stored Atlassian configuration has no account email."
            )
        }
        self.siteURL = url
        self.siteURLString = url.absoluteString
        self.email = email
    }

    /// Same rules as `JiraStoredConfiguration.normalizedSiteURL(from:)`: HTTPS
    /// only, no embedded credentials, and nothing but the origin is kept.
    static func normalizedSiteURL(from rawValue: String) throws -> URL {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.localizedCaseInsensitiveContains("://") {
            value = "https://\(value)"
        }
        // The raw value is never echoed: a malformed one may embed credentials.
        guard var components = URLComponents(string: value),
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The stored Atlassian site URL is not valid. Expected a site such as https://your-domain.atlassian.net."
            )
        }
        guard components.user == nil, components.password == nil else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The stored Atlassian site URL embeds credentials, which is not supported."
            )
        }
        let scheme = components.scheme?.lowercased() ?? "https"
        guard scheme == "https" else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The stored Atlassian site URL must use HTTPS (found '\(ConfluenceDiagnostics.singleLine(scheme, limit: 16))'): "
                    + "the credentials are never sent over an unencrypted connection."
            )
        }
        components.scheme = "https"
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let url = components.url else {
            throw ConfluenceToolsError.invalidConfiguration("The stored Atlassian site URL is not valid.")
        }
        return url
    }
}

/// Locates the ZenCODE support directory exactly like the Jira tools do:
/// `ZENCODE_SUPPORT_DIRECTORY` when set, otherwise `~/.zencode`.
enum ConfluenceSupportDirectory {
    static let environmentKey = "ZENCODE_SUPPORT_DIRECTORY"
    private static let directoryName = ".zencode"

    static func url(environment: [String: String], fileManager: FileManager = .default) -> URL {
        if let configured = environment[environmentKey]?.nilIfBlank {
            return URL(fileURLWithPath: configured, isDirectory: true).standardizedFileURL
        }
        let home: URL
        if let path = environment["HOME"]?.nilIfBlank {
            home = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            home = fileManager.homeDirectoryForCurrentUser
        }
        return home.appendingPathComponent(directoryName, isDirectory: true).standardizedFileURL
    }
}

/// Read-only access to the Atlassian configuration and API token stored by the
/// Jira tools. Nothing here creates, modifies, or deletes a file.
struct AtlassianCredentialReader: Sendable {
    struct Resolved: Sendable {
        let configuration: AtlassianSiteConfiguration
        let apiToken: String
    }

    private struct StoredConfiguration: Decodable {
        let siteURLString: String
        let email: String
    }

    static let configurationFilename = "jira.json"
    /// Upper bounds enforced while reading, so a corrupt or hostile file is
    /// never loaded whole.
    static let maximumConfigurationBytes = 64 * 1_024
    static let maximumTokenBytes = 16 * 1_024

    let supportDirectoryURL: URL

    init(supportDirectoryURL: URL) {
        self.supportDirectoryURL = supportDirectoryURL.standardizedFileURL
    }

    init(environment: [String: String], fileManager: FileManager = .default) {
        self.init(supportDirectoryURL: ConfluenceSupportDirectory.url(environment: environment, fileManager: fileManager))
    }

    var configurationURL: URL {
        supportDirectoryURL.appendingPathComponent(Self.configurationFilename).standardizedFileURL
    }

    var credentialsDirectoryURL: URL {
        supportDirectoryURL
            .appendingPathComponent("jira", isDirectory: true)
            .appendingPathComponent("credentials", isDirectory: true)
    }

    /// Identical to `JiraFileCredentialStore.fileName(forAccount:)`: every
    /// character outside the alphanumerics is percent-encoded, so no separator,
    /// dot, or traversal sequence can survive.
    static func tokenFileName(forAccount account: String) -> String {
        let encoded = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return (encoded.isEmpty ? "%00" : encoded) + ".token"
    }

    func tokenURL(account: String) -> URL {
        credentialsDirectoryURL.appendingPathComponent(Self.tokenFileName(forAccount: account), isDirectory: false)
    }

    /// Reads at most `limit` bytes of a regular file. `nil` means the file
    /// cannot be read; `tooLarge` means it holds more than `limit` bytes, which
    /// is detected without loading the rest.
    private enum BoundedRead {
        case data(Data)
        case tooLarge
    }

    private static func read(_ url: URL, limit: Int, fileManager: FileManager) -> BoundedRead? {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1) else { return nil }
        return data.count > limit ? .tooLarge : .data(data)
    }

    func loadConfiguration(fileManager: FileManager = .default) throws -> AtlassianSiteConfiguration {
        let url = configurationURL
        guard fileManager.fileExists(atPath: url.path) else {
            throw ConfluenceToolsError.notConfigured(path: url.path)
        }
        guard let contents = Self.read(url, limit: Self.maximumConfigurationBytes, fileManager: fileManager) else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The Atlassian configuration at \(url.path) cannot be read."
            )
        }
        guard case let .data(data) = contents else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The Atlassian configuration at \(url.path) is too large to be a valid jira.json."
            )
        }
        let stored: StoredConfiguration
        do {
            stored = try JSONDecoder().decode(StoredConfiguration.self, from: data)
        } catch {
            throw ConfluenceToolsError.invalidConfiguration(
                "The Atlassian configuration at \(url.path) is not a valid jira.json (expected siteURLString and email)."
            )
        }
        do {
            return try AtlassianSiteConfiguration(siteURLString: stored.siteURLString, email: stored.email)
        } catch let ConfluenceToolsError.invalidConfiguration(message) {
            throw ConfluenceToolsError.invalidConfiguration("Invalid Atlassian configuration at \(url.path). \(message)")
        }
    }

    /// Loads the token of `account`. Messages name only the credentials
    /// directory: the file name encodes the site host and the account email.
    func loadToken(account: String, fileManager: FileManager = .default) throws -> String {
        let url = tokenURL(account: account)
        let directory = credentialsDirectoryURL.path
        guard fileManager.fileExists(atPath: url.path) else {
            throw ConfluenceToolsError.missingCredentials(directory: directory)
        }
        guard let contents = Self.read(url, limit: Self.maximumTokenBytes, fileManager: fileManager) else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The Atlassian API token file of the configured account in \(directory) cannot be read."
            )
        }
        guard case let .data(data) = contents,
              let token = String(validating: data, as: UTF8.self)?.nilIfBlank,
              !token.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw ConfluenceToolsError.invalidConfiguration(
                "The Atlassian API token file of the configured account in \(directory) is empty, too large, "
                    + "or not a single line of UTF-8 text."
            )
        }
        return token
    }

    func load(fileManager: FileManager = .default) throws -> Resolved {
        let configuration = try loadConfiguration(fileManager: fileManager)
        let token = try loadToken(account: configuration.credentialAccount, fileManager: fileManager)
        return Resolved(configuration: configuration, apiToken: token)
    }
}
