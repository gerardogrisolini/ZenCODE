import FeatureKit
import Foundation
import Testing
@testable import confluence_tools_feature

@Suite
struct ConfigurationTests {
    @Test
    func supportDirectoryHonorsOverrideThenHome() {
        let overridden = FeatureSupportDirectory.url(
            environment: ["ZENCODE_SUPPORT_DIRECTORY": " /tmp/zen-support ", "HOME": "/home/someone"]
        )
        #expect(overridden.path == "/tmp/zen-support")

        let fallback = FeatureSupportDirectory.url(environment: ["ZENCODE_SUPPORT_DIRECTORY": "  ", "HOME": "/home/someone"])
        #expect(fallback.path == "/home/someone/.zencode")
    }

    @Test
    func readsJiraShapedConfigurationAndToken() throws {
        let support = try TemporarySupportDirectory().configured()
        defer { support.remove() }

        let resolved = try AtlassianCredentialReader(environment: support.environment).load()
        #expect(resolved.configuration.siteURL.absoluteString == "https://example-docs.atlassian.net")
        #expect(resolved.configuration.email == TemporarySupportDirectory.email)
        #expect(resolved.configuration.credentialAccount == "example-docs.atlassian.net|reader.name+docs@example.com")
        #expect(resolved.apiToken == TemporarySupportDirectory.token)
    }

    @Test
    func siteURLIsNormalizedLikeTheJiraTools() throws {
        let bare = try AtlassianSiteConfiguration(siteURLString: "  example-docs.atlassian.net/wiki/home?x=1#frag ", email: "a@b.c")
        #expect(bare.siteURLString == "https://example-docs.atlassian.net")
        let withPort = try AtlassianSiteConfiguration(siteURLString: "HTTPS://Example.test:8443/path", email: "a@b.c")
        #expect(withPort.siteURL.port == 8443)
        #expect(withPort.siteURL.path.isEmpty)
    }

    @Test(arguments: [
        ("example-docs.atlassian.net", "Reader.Name+docs@example.com",
         "example%2Ddocs%2Eatlassian%2Enet%7Creader%2Ename%2Bdocs%40example%2Ecom.token"),
        ("example-docs.atlassian.net", "o'brien/ops%team@example.com",
         "example%2Ddocs%2Eatlassian%2Enet%7Co%27brien%2Fops%25team%40example%2Ecom.token"),
        ("example-docs.atlassian.net", "../../etc/passwd@example.com",
         "example%2Ddocs%2Eatlassian%2Enet%7C%2E%2E%2F%2E%2E%2Fetc%2Fpasswd%40example%2Ecom.token")
    ])
    func tokenFileNameMatchesTheJiraDerivation(host: String, email: String, expected: String) throws {
        let configuration = try AtlassianSiteConfiguration(siteURLString: "https://\(host)", email: email)
        let name = AtlassianCredentialReader.tokenFileName(forAccount: configuration.credentialAccount)
        #expect(name == expected)
        #expect(name == TemporarySupportDirectory.jiraTokenFileName(host: host, email: email))
        #expect(!name.contains("/"))
        #expect(!name.dropLast(".token".count).contains("."))
    }

    /// Foundation chooses the Unicode normalization of a percent-encoded
    /// non-ASCII character, and it differs between platforms. The name only has
    /// to equal the one the Jira tools derive on the same platform.
    @Test
    func nonASCIIAccountsUseTheSameDerivationAsTheJiraTools() throws {
        let email = "José.Núñez+文档@example.com"
        let configuration = try AtlassianSiteConfiguration(siteURLString: "https://example-docs.atlassian.net", email: email)
        let name = AtlassianCredentialReader.tokenFileName(forAccount: configuration.credentialAccount)
        #expect(name == TemporarySupportDirectory.jiraTokenFileName(host: "example-docs.atlassian.net", email: email))
        #expect(name.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(!name.contains("/"))

        let support = try TemporarySupportDirectory()
        defer { support.remove() }
        try support.writeConfiguration(email: email)
        try support.writeToken("unicode-account-token", email: email)
        #expect(try AtlassianCredentialReader(environment: support.environment).load().apiToken == "unicode-account-token")
    }

    @Test
    func tokenOfAccountWithSpecialCharactersIsFound() throws {
        let support = try TemporarySupportDirectory()
        defer { support.remove() }
        let email = "O'Brien/Ops%Team+x@example.com"
        try support.writeConfiguration(email: email)
        try support.writeToken("special-token\n", email: email)

        let resolved = try AtlassianCredentialReader(environment: support.environment).load()
        #expect(resolved.apiToken == "special-token")
        let files = try FileManager.default.contentsOfDirectory(atPath: support.credentialsDirectory.path)
        #expect(files == [TemporarySupportDirectory.jiraTokenFileName(host: "example-docs.atlassian.net", email: email)])
    }

    @Test
    func missingConfigurationIsReportedWithSetupGuidance() throws {
        let support = try TemporarySupportDirectory()
        defer { support.remove() }

        let reader = AtlassianCredentialReader(environment: support.environment)
        #expect(throws: ConfluenceToolsError.notConfigured(path: reader.configurationURL.path)) {
            try reader.load()
        }
        let description = ConfluenceToolsError.notConfigured(path: reader.configurationURL.path).localizedDescription
        #expect(description.contains("Confluence is not configured"))
        #expect(description.contains("jira-tools"))
        #expect(description.contains("Do not paste the API token into the chat"))
    }

    @Test
    func missingTokenIsDistinctAndDoesNotRevealTheAccountFileName() throws {
        let support = try TemporarySupportDirectory()
        defer { support.remove() }
        try support.writeConfiguration()

        let reader = AtlassianCredentialReader(environment: support.environment)
        let expected = ConfluenceToolsError.missingCredentials(directory: reader.credentialsDirectoryURL.path)
        #expect(throws: expected) { try reader.load() }
        let description = expected.localizedDescription
        #expect(description.contains("API token"))
        #expect(!description.lowercased().contains("reader"))
        #expect(!description.contains("%40"))
        #expect(!description.contains(".token"))
    }

    @Test(arguments: ["", "   \n", "line-one\nline-two", "tab\tinside"])
    func unusableTokenFilesAreRejected(contents: String) throws {
        let support = try TemporarySupportDirectory()
        defer { support.remove() }
        try support.writeConfiguration()
        try support.writeToken(contents)

        let error = #expect(throws: ConfluenceToolsError.self) {
            try AtlassianCredentialReader(environment: support.environment).load()
        }
        guard case let .invalidConfiguration(message)? = error else {
            Issue.record("Expected invalidConfiguration, got \(String(describing: error))")
            return
        }
        #expect(message.contains("API token file"))
        #expect(!message.contains("%40"))
        #expect(!contents.contains("line") || !message.contains("line-one"))
    }

    @Test
    func oversizedFilesAreRejectedWithoutBeingLoadedWhole() throws {
        let support = try TemporarySupportDirectory()
        defer { support.remove() }
        try support.writeConfiguration()
        try support.writeToken(String(repeating: "a", count: AtlassianCredentialReader.maximumTokenBytes + 1))
        #expect(throws: ConfluenceToolsError.self) {
            try AtlassianCredentialReader(environment: support.environment).load()
        }

        let padding = String(repeating: " ", count: AtlassianCredentialReader.maximumConfigurationBytes)
        try support.writeConfiguration(raw: #"{"siteURLString":"https://example-docs.atlassian.net","email":"a@b.c"}"# + padding)
        let error = #expect(throws: ConfluenceToolsError.self) {
            try AtlassianCredentialReader(environment: support.environment).loadConfiguration()
        }
        #expect(error?.localizedDescription.contains("too large") == true)
    }

    @Test(arguments: [
        ("not json at all", "not a valid jira.json"),
        (#"{"siteURLString":"https://example-docs.atlassian.net"}"#, "not a valid jira.json"),
        (#"["https://example-docs.atlassian.net"]"#, "not a valid jira.json"),
        (#"{"siteURLString":"http://example-docs.atlassian.net","email":"a@b.c"}"#, "must use HTTPS"),
        (#"{"siteURLString":"ftp://example-docs.atlassian.net","email":"a@b.c"}"#, "must use HTTPS"),
        (#"{"siteURLString":"https://user:hunter2@example-docs.atlassian.net","email":"a@b.c"}"#, "embeds credentials"),
        (#"{"siteURLString":"https://","email":"a@b.c"}"#, "is not valid"),
        (#"{"siteURLString":"https://example-docs.atlassian.net","email":"   "}"#, "no account email")
    ])
    func malformedConfigurationsAreRejected(raw: String, expectedFragment: String) throws {
        let support = try TemporarySupportDirectory()
        defer { support.remove() }
        try support.writeConfiguration(raw: raw)
        try support.writeToken()

        let error = #expect(throws: ConfluenceToolsError.self) {
            try AtlassianCredentialReader(environment: support.environment).load()
        }
        guard case let .invalidConfiguration(message)? = error else {
            Issue.record("Expected invalidConfiguration, got \(String(describing: error))")
            return
        }
        #expect(message.contains(expectedFragment))
        #expect(!message.contains("hunter2"))
    }

    @Test
    func readingNeverWritesToTheSupportDirectory() throws {
        let support = try TemporarySupportDirectory().configured()
        defer { support.remove() }
        let before = try support.snapshot()

        let reader = AtlassianCredentialReader(environment: support.environment)
        _ = try reader.load()
        _ = try? reader.loadToken(account: "someone-else|nobody@example.com")

        #expect(try support.snapshot() == before)
        #expect(before.count == 4)
    }
}
