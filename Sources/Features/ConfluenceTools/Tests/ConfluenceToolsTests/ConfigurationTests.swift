import Foundation
import Testing
@testable import confluence_tools_feature

@Suite
struct ConfigurationTests {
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
}
