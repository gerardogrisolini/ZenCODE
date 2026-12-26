import Testing
@testable import confluence_tools_feature

@Suite
struct CQLTests {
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
}
