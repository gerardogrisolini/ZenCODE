import Foundation
import Testing
@testable import jira_tools_feature

@Suite
struct JiraLinuxSupportTests {
    private func makeStore() -> (JiraFileCredentialStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jira-store-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("credentials", isDirectory: true)
        return (JiraFileCredentialStore(directoryURL: directory), directory)
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test
    func fileStoreSavesLoadsAndRemovesWithStrictPermissions() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let account = "example.atlassian.net|user@example.com"

        try store.save("secret-token", account: account)
        #expect(try store.load(account: account) == "secret-token")
        #expect(try permissions(store.fileURL(account: account)) == 0o600)
        #expect(try permissions(directory) == 0o700)

        try store.remove(account: account)
        try store.remove(account: account)
        #expect(throws: JiraToolsError.self) { try store.load(account: account) }
    }


    @Test
    func specialAccountCharactersCannotEscapeTheDirectory() throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let accounts = ["host|user@example.com", "../../evil|x", "a/b\\c|..", ""]
        for account in accounts {
            let url = store.fileURL(account: account)
            #expect(url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path)
            #expect(!url.lastPathComponent.contains("/"))
            try store.save("t-\(account.count)", account: account)
            #expect(try store.load(account: account) == "t-\(account.count)")
        }
        #expect(JiraFileCredentialStore.fileName(forAccount: "a|b") != JiraFileCredentialStore.fileName(forAccount: "a_b"))
    }





    @Test
    func fullEnvironmentBuildsConfigurationAndEnforcesHTTPS() throws {
        let resolved = try #require(try JiraEnvironmentConfiguration.resolve(environment: [
            "ZENCODE_JIRA_SITE_URL": " example.atlassian.net ",
            "ZENCODE_JIRA_EMAIL": " user@example.com ",
            "ZENCODE_JIRA_API_TOKEN": " tok "
        ]))
        #expect(resolved.configuration.siteURL.scheme == "https")
        #expect(resolved.configuration.email == "user@example.com")
        #expect(resolved.apiToken == "tok")

        #expect(throws: JiraToolsError.self) {
            _ = try JiraEnvironmentConfiguration.resolve(environment: [
                "ZENCODE_JIRA_SITE_URL": "http://example.atlassian.net",
                "ZENCODE_JIRA_EMAIL": "user@example.com",
                "ZENCODE_JIRA_API_TOKEN": "tok"
            ])
        }
    }

}
