import Foundation
import Testing

#if os(macOS)
@testable import jira_tools_feature

// Nested in `JiraProcessEnvironmentSuite` (serialized) because the stored
// configuration tests mutate `ZENCODE_SUPPORT_DIRECTORY`; see that type.
extension JiraProcessEnvironmentSuite {
    @Suite
    struct JiraHTTPSOnlyConfigurationTests {
        // MARK: - Site URL normalization



        @Test
        func rejectsHTTPSiteURLWithExplicitGuidance() {
            #expect(throws: JiraToolsError.self) {
                _ = try JiraStoredConfiguration(
                    siteURLString: "http://example.atlassian.net",
                    email: "person@example.com"
                )
            }
            do {
                _ = try JiraStoredConfiguration(
                    siteURLString: "http://example.atlassian.net",
                    email: "person@example.com"
                )
            } catch let error as JiraToolsError {
                let message = error.localizedDescription
                #expect(message.contains("HTTPS"))
                #expect(message.contains("https://example.atlassian.net"))
                #expect(message.contains("unencrypted"))
            } catch {
                Issue.record("Expected JiraToolsError, got \(error)")
            }
        }




        // MARK: - Stored configuration (decoding path)

        private func makeTemporaryDirectory() throws -> URL {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("JiraHTTPSOnly-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }



    }
}

@Suite
struct JiraHTTPSOnlyRequestGuardTests {


    @Test
    func redirectPolicyBlocksCrossOriginAndDowngrades() {
        let siteHost = "example.atlassian.net"
        let origin = URL(string: "https://example.atlassian.net/rest/api/3/myself")!
        let blocked = [
            "https://api.example.atlassian.net/rest",
            "https://evil.example.net/rest",
            "https://atlassian.net/rest",
            "http://example.atlassian.net/rest",
            "https://notexample.atlassian.net.evil.com/rest",
            "https://example.atlassian.net.evil.com/rest"
        ]
        for raw in blocked {
            #expect(
                !JiraRedirectPolicy.allowsRedirect(siteHost: siteHost, from: origin, to: URL(string: raw)!),
                "Expected redirect to \(raw) to be blocked"
            )
        }
    }



    /// The delegate decision is fully delegated to `JiraRedirectPolicy`, so
    /// the pure-function suites above cover both the same-origin allowance and
    /// the cross-origin / TLS-downgrade refusals that protect the Basic
    /// credentials during real redirects.
}
#endif
