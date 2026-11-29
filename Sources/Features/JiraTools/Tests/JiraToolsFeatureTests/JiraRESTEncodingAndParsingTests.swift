import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import jira_tools_feature

@Suite
struct JiraRESTEncodingTests {
    @Test
    func queryEncodingEscapesPlusAmpersandAndEqualsAndUnicode() throws {
        let encoded = try #require(JiraRESTService.percentEncodedQuery([
            URLQueryItem(name: "query", value: "C++ login & sign=on é"),
            URLQueryItem(name: "currentJQL", value: ""),
            URLQueryItem(name: "fields", value: "*all")
        ]))
        #expect(encoded == "query=C%2B%2B%20login%20%26%20sign%3Don%20%C3%A9&currentJQL=&fields=%2Aall")

        var components = URLComponents(string: "https://example.atlassian.net/rest/api/3/issue/picker")!
        components.percentEncodedQuery = encoded
        let url = try #require(components.url)
        // Round-trips through URLComponents without being mangled.
        let decoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(decoded?.first(where: { $0.name == "query" })?.value == "C++ login & sign=on é")
    }



}

@Suite
struct JiraSearchRequestTests {
    @Test
    func issueKeysAndURLsInQueryReadTheIssueDirectly() throws {
        #expect(try JiraSearchRequest.resolve(query: "proj-12", jql: nil) == .issueKey("PROJ-12"))
        #expect(
            try JiraSearchRequest.resolve(query: "https://example.atlassian.net/browse/ABC-7", jql: nil)
                == .issueKey("ABC-7")
        )
    }



    @Test
    func searchRequiresExactlyOneOfQueryAndJQL() {
        let missing = #expect(throws: JiraToolsError.self) {
            try JiraSearchRequest.resolve(query: " ", jql: nil)
        }
        #expect(missing?.errorDescription == "Missing Jira tool argument: query or jql.")

        let both = #expect(throws: JiraToolsError.self) {
            try JiraSearchRequest.resolve(query: "login", jql: "project = ABC")
        }
        #expect(both?.errorDescription?.contains("not both") == true)
    }

}

@Suite
struct JiraIssueParserTests {
    private static let siteURL = URL(string: "https://example.atlassian.net")!






}

// Nested in `JiraProcessEnvironmentSuite` (serialized) because it mutates
// `ZENCODE_SUPPORT_DIRECTORY`; see that type for the rationale.
extension JiraProcessEnvironmentSuite {
    @Suite
    struct JiraSignOutTests {
    }
}
