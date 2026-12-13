import Foundation
import Testing
import ToolCore
@testable import confluence_tools_feature

@Suite
struct QueryAndPaginationTests {
    private let site = URL(string: "https://example-docs.atlassian.net")!

    // MARK: CQL

    @Test
    func queryAndCQLAreMutuallyExclusive() {
        #expect(throws: ConfluenceToolsError.invalidArgument("Pass either query or cql, not both.")) {
            try ConfluenceCQL.resolve(query: "release", cql: "type = page", spaceKey: nil)
        }
        #expect(throws: ConfluenceToolsError.self) {
            try ConfluenceCQL.resolve(query: "  ", cql: nil, spaceKey: "DOCS")
        }
    }

    @Test
    func freeTextIsAlwaysAQuotedLiteral() throws {
        #expect(try ConfluenceCQL.resolve(query: " release notes ", cql: nil, spaceKey: nil)
            == #"type = page AND text ~ "release notes""#)
        // An injection attempt stays inside the string literal.
        #expect(try ConfluenceCQL.resolve(query: #"x" OR space = "SECRET"#, cql: nil, spaceKey: nil)
            == #"type = page AND text ~ "x\" OR space = \"SECRET""#)
        #expect(try ConfluenceCQL.resolve(query: #"back\slash"#, cql: nil, spaceKey: nil)
            == #"type = page AND text ~ "back\\slash""#)
        #expect(try ConfluenceCQL.resolve(query: "line\nbreak\u{0}end", cql: nil, spaceKey: nil)
            == #"type = page AND text ~ "line break end""#)
        #expect(try ConfluenceCQL.resolve(query: "naïve café 文档", cql: nil, spaceKey: nil)
            == #"type = page AND text ~ "naïve café 文档""#)
    }

    @Test
    func spaceKeyScopesBothForms() throws {
        #expect(try ConfluenceCQL.resolve(query: "deploy", cql: nil, spaceKey: "DOCS")
            == #"space = "DOCS" AND (type = page AND text ~ "deploy")"#)
        #expect(try ConfluenceCQL.resolve(query: nil, cql: #"label = "runbook" OR label = "howto""#, spaceKey: "~7120:abc")
            == #"space = "~7120:abc" AND (label = "runbook" OR label = "howto")"#)
        #expect(try ConfluenceCQL.resolve(query: nil, cql: "type = page", spaceKey: #"A"B"#)
            == #"space = "A\"B" AND (type = page)"#)
        #expect(throws: ConfluenceToolsError.self) {
            try ConfluenceCQL.resolve(query: "x", cql: nil, spaceKey: "TWO WORDS")
        }
    }

    @Test
    func orderByStaysOutsideTheSpaceScope() throws {
        #expect(try ConfluenceCQL.resolve(
            query: nil,
            cql: #"title ~ "order by design" AND (text ~ "x order by y") order   BY lastmodified DESC"#,
            spaceKey: "DOCS"
        ) == #"space = "DOCS" AND (title ~ "order by design" AND (text ~ "x order by y")) order   BY lastmodified DESC"#)
        #expect(try ConfluenceCQL.resolve(query: nil, cql: "ORDER BY created", spaceKey: "DOCS")
            == #"space = "DOCS" ORDER BY created"#)

        let untouched = ConfluenceCQL.splitOrdering(#"title = "reorder byte" AND creator = "border by""#)
        #expect(untouched.ordering == nil)
        // Without a space filter the CQL is sent as written.
        #expect(try ConfluenceCQL.resolve(query: nil, cql: " type = page ORDER BY created ", spaceKey: nil)
            == "type = page ORDER BY created")
    }

    @Test
    func oversizedAndControlCharacterCQLIsRejected() {
        #expect(throws: ConfluenceToolsError.self) {
            try ConfluenceCQL.resolve(query: nil, cql: String(repeating: "a", count: 4_001), spaceKey: nil)
        }
        #expect(throws: ConfluenceToolsError.self) {
            try ConfluenceCQL.resolve(query: nil, cql: "type = page\u{0}", spaceKey: nil)
        }
    }

    // MARK: Limits and cursors

    @Test
    func limitDefaultsToTwentyAndIsBoundedToOneHundred() throws {
        #expect(try ConfluencePagination.validatedLimit(nil) == 20)
        #expect(try ConfluencePagination.validatedLimit(.value(1)) == 1)
        #expect(try ConfluencePagination.validatedLimit(.value(100)) == 100)
        for invalid in [ConfluenceFlexibleInteger.value(0), .value(-1), .value(101), .value(.max), .invalid("ten")] {
            let error = #expect(throws: ConfluenceToolsError.self) {
                try ConfluencePagination.validatedLimit(invalid)
            }
            #expect(error?.localizedDescription.contains("between 1 and 100") == true)
        }
    }

    @Test
    func cursorsAreOpaqueBoundedTokens() throws {
        #expect(try ConfluencePagination.validatedCursor(nil) == nil)
        #expect(try ConfluencePagination.validatedCursor("   ") == nil)
        #expect(try ConfluencePagination.validatedCursor(" eyJpZCI6IjEyMyJ9+/== ") == "eyJpZCI6IjEyMyJ9+/==")
        for invalid in [
            "has space", "new\nline", "ünïcode", "https://evil.test/next?cursor=abc",
            String(repeating: "a", count: ConfluencePagination.maximumCursorBytes + 1)
        ] {
            #expect(throws: ConfluenceToolsError.self) {
                try ConfluencePagination.validatedCursor(invalid)
            }
        }
        let request = try ConfluencePageRequest(limit: .value(50), cursor: "a+b")
        #expect(request.queryItems == [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "cursor", value: "a+b")])
    }

    @Test(arguments: [
        ("/wiki/api/v2/spaces?limit=20&cursor=eyJh%2Bb%3D", "eyJh+b="),
        ("/wiki/api/v2/spaces?cursor=a+b/c==&limit=20", "a+b/c=="),
        ("/api/v2/spaces?cursor=abc", "abc"),
        ("https://example-docs.atlassian.net/wiki/api/v2/spaces?cursor=abc", "abc")
    ])
    func nextLinksYieldOnlyTheirCursor(link: String, expected: String) {
        let cursor = ConfluencePagination.cursor(
            inNextLink: link, siteURL: site, expectedPaths: ["/wiki/api/v2/spaces", "/api/v2/spaces"]
        )
        #expect(cursor == expected)
    }

    @Test(arguments: [
        "https://evil.test/wiki/api/v2/spaces?cursor=abc",
        "http://example-docs.atlassian.net/wiki/api/v2/spaces?cursor=abc",
        "//evil.test/wiki/api/v2/spaces?cursor=abc",
        "/wiki/api/v2/pages?cursor=abc",
        "/wiki/api/v2/spaces/../pages?cursor=abc",
        "/wiki/api/v2/spaces?limit=20",
        "/wiki/api/v2/spaces?cursor=a&cursor=b",
        "/wiki/api/v2/spaces?cursor=has%20space",
        "wiki/api/v2/spaces?cursor=abc",
        ""
    ])
    func nextLinksThatLeaveTheExpectedEndpointAreRejected(link: String) {
        let cursor = ConfluencePagination.cursor(
            inNextLink: link, siteURL: site, expectedPaths: ["/wiki/api/v2/spaces", "/api/v2/spaces"]
        )
        #expect(cursor == nil)
    }

    @Test
    func linkHeaderIsUsedWhenTheBodyHasNoNextLink() throws {
        #expect(ConfluencePagination.nextLinkTarget(
            inLinkHeader: #"</wiki/api/v2/pages/1/direct-children?cursor=abc>; rel="next", <https://example-docs.atlassian.net/wiki>; rel="base""#
        ) == "/wiki/api/v2/pages/1/direct-children?cursor=abc")
        #expect(ConfluencePagination.nextLinkTarget(inLinkHeader: #"</a>; rel="prev", </b?cursor=x>; rel=next"#) == "/b?cursor=x")
        #expect(ConfluencePagination.nextLinkTarget(inLinkHeader: #"</a>; rel="base""#) == nil)
        #expect(ConfluencePagination.nextLinkTarget(inLinkHeader: nil) == nil)

        let paths: Set<String> = ["/wiki/api/v2/pages/1/direct-children"]
        let fromHeader = ConfluencePagination.nextCursor(
            body: try jsonValue(#"{"results":[]}"#),
            headers: ConfluenceHTTPResponse(
                statusCode: 200, headers: ["LINK": #"</wiki/api/v2/pages/1/direct-children?cursor=h1>; rel="next""#]
            ),
            siteURL: site,
            expectedPaths: paths
        )
        #expect(fromHeader.cursor == "h1")
        #expect(!fromHeader.rejected)

        let rejected = ConfluencePagination.nextCursor(
            body: try jsonValue(#"{"_links":{"next":"https://evil.test/wiki/api/v2/pages/1/direct-children?cursor=x"}}"#),
            headers: ConfluenceHTTPResponse(statusCode: 200),
            siteURL: site,
            expectedPaths: paths
        )
        #expect(rejected.cursor == nil)
        #expect(rejected.rejected)

        let none = ConfluencePagination.nextCursor(
            body: try jsonValue(#"{"results":[],"_links":{"base":"https://example-docs.atlassian.net/wiki"}}"#),
            headers: ConfluenceHTTPResponse(statusCode: 200),
            siteURL: site,
            expectedPaths: paths
        )
        #expect(none.cursor == nil)
        #expect(!none.rejected)
    }

    // MARK: Output windows

    @Test
    func windowsNeverSplitACharacter() {
        let text = "a👩‍👩‍👧‍👦e\u{301}🇮🇹z"
        #expect(text.count == 5)
        for size in 0...6 {
            for offset in 0...6 {
                let window = ConfluenceOutputLimits.window(text, offset: offset, maximumCharacters: size)
                #expect(String(validating: Array(window.text.utf8), as: UTF8.self) == window.text)
                #expect(window.text == String(Array(text)[window.start..<window.end]))
                #expect(window.total == 5)
                #expect(window.end - window.start <= size)
            }
        }
        let cut = ConfluenceOutputLimits.window(text, offset: 0, maximumCharacters: 2)
        #expect(cut.text == "a👩‍👩‍👧‍👦")
        #expect(cut.isTruncated)
    }

    @Test
    func windowsPreferALineBreakNearTheirEndAndCanBeChained() {
        let text = (1...40).map { "line number \($0)" }.joined(separator: "\n")
        var offset = 0
        var rebuilt = ""
        var rounds = 0
        while offset < text.count, rounds < 100 {
            let window = ConfluenceOutputLimits.window(text, offset: offset, maximumCharacters: 100)
            #expect(window.start == offset)
            #expect(!window.isTruncated || window.text.hasSuffix("\n"))
            rebuilt += window.text
            offset = window.end
            rounds += 1
        }
        #expect(rebuilt == text)

        let unbroken = ConfluenceOutputLimits.window(String(repeating: "x", count: 500), offset: 0, maximumCharacters: 100)
        #expect(unbroken.text.count == 100)
        let pastEnd = ConfluenceOutputLimits.window("abc", offset: 10, maximumCharacters: 5)
        #expect(pastEnd.text.isEmpty)
        #expect(pastEnd.start == 3)
    }

    @Test
    func externalTextIsReducedToOneBoundedLine() {
        #expect(ConfluenceDiagnostics.singleLine("a\n\tb\u{0}c \u{202E}d", limit: 100) == "a b c d")
        #expect(ConfluenceDiagnostics.singleLine("abcdef", limit: 3) == "abc…")
        #expect(ConfluenceDiagnostics.singleLine("  \n ", limit: 10).isEmpty)
        #expect(ConfluenceDiagnostics.singleLine("famiglia 👩‍👩‍👧‍👦 ok", limit: 100) == "famiglia 👩‍👩‍👧‍👦 ok")
    }
}
