import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import confluence_tools_feature

@Suite
struct RequestPolicyTests {
    private let site = URL(string: "https://example-docs.atlassian.net")!

    @Test(arguments: [
        ("https://example-docs.atlassian.net/wiki/x", true),
        ("https://EXAMPLE-DOCS.atlassian.net:443/wiki/x", true),
        ("http://example-docs.atlassian.net/wiki/x", false),
        ("https://example-docs.atlassian.net./wiki/x", false),
        ("https://example-docs.atlassian.net:8443/wiki/x", false),
        ("https://evil.example-docs.atlassian.net/wiki/x", false),
        ("https://atlassian.net/wiki/x", false),
        ("https://example-docs.atlassian.net.evil.test/wiki/x", false),
        ("https://user:secret@example-docs.atlassian.net/wiki/x", false),
        ("https://example-docs.atlassian.net@evil.test/wiki/x", false),
        ("//example-docs.atlassian.net/wiki/x", false)
    ])
    func sameOriginRequiresExactHTTPSHostAndPort(candidate: String, expected: Bool) throws {
        let url = try #require(URL(string: candidate))
        #expect(ConfluenceOriginPolicy.isSameOrigin(url, as: site) == expected)
    }

    @Test
    func noRedirectIsEverFollowed() {
        let api = URL(string: "https://example-docs.atlassian.net/wiki/api/v2/pages/1")
        for destination in [
            "https://example-docs.atlassian.net/wiki/api/v2/pages/2",
            "https://example-docs.atlassian.net/wiki/download/attachments/1/file.bin",
            "https://evil.test/collect",
            "http://example-docs.atlassian.net/wiki/api/v2/pages/1"
        ] {
            #expect(!ConfluenceOriginPolicy.allowsRedirect(from: api, to: URL(string: destination)))
        }
    }

    @Test(arguments: [
        ("/wiki/api/v2/spaces", true),
        ("/wiki/api/v2/pages/123/direct-children", true),
        ("/wiki/rest/api/search", true),
        ("/wiki/rest/api/content/123", false),
        ("/wiki/rest/api/search/user", false),
        ("/wiki/api/v2/", false),
        ("/wiki/api/v2/pages/../../../rest/api/content", false),
        ("/wiki/api/v2/pages/%2e%2e/x", false),
        ("/wiki/api/v2//pages", false),
        ("/wiki/api/v2/pages/1?expand=x", false),
        ("/wiki/download/attachments/1/file.bin", false),
        ("/rest/api/3/myself", false),
        ("https://evil.test/wiki/api/v2/spaces", false)
    ])
    func onlyAllowlistedReadPathsCanBeRequested(path: String, expected: Bool) {
        #expect(ConfluenceRequestBuilder.isAllowedPath(path) == expected)
    }

    @Test
    func requestsAreAuthenticatedGETsToTheConfiguredOrigin() throws {
        let request = try ConfluenceRequestBuilder.request(
            siteURL: site,
            path: "/wiki/api/v2/spaces",
            queryItems: [URLQueryItem(name: "cursor", value: "a+b/c=&d e")],
            authorization: "Basic abc"
        )
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.url?.absoluteString == "https://example-docs.atlassian.net/wiki/api/v2/spaces?cursor=a%2Bb%2Fc%3D%26d%20e")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic abc")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")

        #expect(throws: ConfluenceToolsError.self) {
            try ConfluenceRequestBuilder.request(
                siteURL: site, path: "/wiki/rest/api/content", queryItems: [], authorization: "Basic abc"
            )
        }
        #expect(throws: ConfluenceToolsError.self) {
            try ConfluenceRequestBuilder.request(
                siteURL: URL(string: "http://example-docs.atlassian.net")!,
                path: "/wiki/api/v2/spaces", queryItems: [], authorization: "Basic abc"
            )
        }
    }

    // MARK: Page references

    @Test(arguments: [
        "https://example-docs.atlassian.net/wiki/spaces/DOCS/pages/123456789/Release+Notes",
        "https://example-docs.atlassian.net/wiki/spaces/DOCS/pages/123456789",
        "https://EXAMPLE-docs.atlassian.net/wiki/spaces/~7120abc/pages/123456789/Title%20With%20Spaces?focusedCommentId=5#anchor",
        "https://example-docs.atlassian.net/wiki/pages/viewpage.action?pageId=123456789"
    ])
    func pageURLsOfTheConfiguredSiteResolveToTheirIdentifier(url: String) throws {
        #expect(try ConfluencePageReference.resolve(pageId: nil, url: url, siteURL: site) == "123456789")
        // A URL passed as pageId goes through the same origin check.
        #expect(try ConfluencePageReference.resolve(pageId: .init(url), url: nil, siteURL: site) == "123456789")
    }
}
