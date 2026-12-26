import Foundation
import Testing
import ToolCore
@testable import confluence_tools_feature

@Suite
struct ADFRendererTests {
    private let site = URL(string: "https://example-docs.atlassian.net")

    private func render(_ content: String) throws -> ConfluenceADFRenderer.Output {
        let document = try jsonValue(#"{"type":"doc","version":1,"content":["# + content + "]}")
        return ConfluenceADFRenderer.render(document, siteURL: site)
    }

    @Test
    func linksAreKeptOnlyForSafeTargets() throws {
        let output = try render(#"""
        {"type":"paragraph","content":[
          {"type":"text","text":"external","marks":[{"type":"link","attrs":{"href":"https://example.org/a b(1)"}}]},
          {"type":"text","text":" "},
          {"type":"text","text":"internal [page]","marks":[{"type":"link","attrs":{"href":"/wiki/spaces/DOCS/pages/42/Title"}}]},
          {"type":"text","text":" "},
          {"type":"text","text":"mail","marks":[{"type":"link","attrs":{"href":"mailto:team@example.org"}}]},
          {"type":"text","text":" "},
          {"type":"text","text":"script","marks":[{"type":"link","attrs":{"href":"javascript:alert(1)"}}]},
          {"type":"text","text":" "},
          {"type":"text","text":"data","marks":[{"type":"link","attrs":{"href":"data:text/html;base64,AAAA"}}]},
          {"type":"text","text":" "},
          {"type":"text","text":"anchor","marks":[{"type":"link","attrs":{"href":"#section"}}]},
          {"type":"text","text":" "},
          {"type":"text","text":"scheme-relative","marks":[{"type":"link","attrs":{"href":"//evil.test/x"}}]}
        ]}
        """#).markdown
        #expect(output == "[external](https://example.org/a%20b%281%29) "
            + "[internal \\[page\\]](https://example-docs.atlassian.net/wiki/spaces/DOCS/pages/42/Title) "
            + "[mail](mailto:team@example.org) "
            + "script [link omitted: unsupported target] "
            + "data [link omitted: unsupported target] "
            + "anchor "
            + "scheme-relative [link omitted: unsupported target]")
        #expect(!output.contains("javascript:"))
        #expect(!output.contains("evil.test"))
    }

    @Test
    func unknownNodesAreReportedAndTheirReadableContentKept() throws {
        let rendered = try render(#"""
        {"type":"futureBlock","attrs":{"secret":"x"},"content":[
          {"type":"paragraph","content":[{"type":"text","text":"Readable child"},{"type":"futureInline","attrs":{},"content":[{"type":"text","text":"inner"}]}]}
        ]},
        {"type":"mysteryLeaf"},
        {"type":"odd\ntype","text":"with text"},
        {"no":"type"},
        {"type":"layoutSection","content":[
          {"type":"layoutColumn","attrs":{"width":50},"content":[{"type":"paragraph","content":[{"type":"text","text":"Left"}]}]},
          {"type":"layoutColumn","attrs":{"width":50},"content":[{"type":"paragraph","content":[{"type":"text","text":"Right"}]}]}
        ]},
        "not an object",
        42
        """#)
        #expect(rendered.markdown == """
            [Unsupported Confluence content: futureBlock]

            Readable child[Unsupported Confluence content: futureInline] inner

            [Unsupported Confluence content: mysteryLeaf]

            [Unsupported Confluence content: odd type] with text

            [Unsupported Confluence content: unnamed node]

            Left

            Right

            [Unsupported Confluence content: unnamed node]

            [Unsupported Confluence content: unnamed node]
            """)
        #expect(rendered.unsupportedTypes == ["futureBlock", "futureInline", "mysteryLeaf", "odd type", "unnamed node"])
    }

    @Test
    func theDefaultLimitsFitTheStackOfAToolThread() {
        let limits = ConfluenceADFRenderer.Limits()
        // Within the limit the content is kept; past it, it is replaced by the notice.
        let within = onSmallStack { ConfluenceADFRenderer.render(nestedQuotes(depth: limits.maximumDepth - 2), siteURL: nil) }
        #expect(within.markdown.contains("bottom"))
        #expect(!within.depthLimitReached)

        // The deepest document `ConfluenceJSON` lets through: two JSON levels per node.
        let beyond = onSmallStack {
            ConfluenceADFRenderer.render(nestedQuotes(depth: ConfluenceJSON.maximumDepth / 2), siteURL: nil)
        }
        #expect(beyond.depthLimitReached)
        #expect(!beyond.markdown.contains("bottom"))
    }

    @Test
    func deeplyNestedJSONIsRefusedInsteadOfOverflowingTheStack() {
        @Sendable func nested(_ depth: Int) -> Data {
            Data((String(repeating: #"{"content":["#, count: depth) + String(repeating: "]}", count: depth)).utf8)
        }
        #expect(ConfluenceJSON.nestingDepth(of: nested(10)) == 20)
        #expect(ConfluenceJSON.nestingDepth(of: Data(#"{"a":"[[[[{{{{ \" ]] \\","b":[1,[2]]}"#.utf8)) == 3)
        #expect(ConfluenceJSON.nestingDepth(of: nested(ConfluenceJSON.maximumDepth)) == nil)

        // The deepest accepted payload decodes on a small stack; deeper ones are refused.
        let accepted = onSmallStack { ConfluenceJSON.decode(nested(ConfluenceJSON.maximumDepth / 2)) }
        #expect(accepted?.objectValue != nil)
        #expect(onSmallStack { ConfluenceJSON.decode(nested(50_000)) } == nil)
        #expect(ConfluenceJSON.decode(Data("not json".utf8)) == nil)
        #expect(ConfluenceJSON.decode(Data(#"{"shallow":[1,true,null,"x"]}"#.utf8))?["shallow"]?.arrayValue?.count == 4)

        let body = String(decoding: nested(5_000), as: UTF8.self)
        let page = ConfluenceParser.page(.object([
            "id": .string("1"),
            "body": .object(["atlas_doc_format": .object(["value": .string(body)])])
        ]))
        #expect(page?.body == .malformed)
    }
}
