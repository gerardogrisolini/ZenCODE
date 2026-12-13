import Foundation
import Testing
import ToolCore
@testable import confluence_tools_feature

@Suite
struct ADFRendererTests {
    private let site = URL(string: "https://example-docs.atlassian.net")

    private func render(_ content: String, limits: ConfluenceADFRenderer.Limits = .init()) throws -> ConfluenceADFRenderer.Output {
        let document = try jsonValue(#"{"type":"doc","version":1,"content":["# + content + "]}")
        return ConfluenceADFRenderer.render(document, siteURL: site, limits: limits)
    }

    private func markdown(_ content: String) throws -> String {
        try render(content).markdown
    }

    @Test
    func headingsAndParagraphsKeepTheirHierarchy() throws {
        let output = try markdown(#"""
        {"type":"heading","attrs":{"level":1},"content":[{"type":"text","text":"Runbook"}]},
        {"type":"paragraph","content":[{"type":"text","text":"First line"},{"type":"hardBreak"},{"type":"text","text":"second line"}]},
        {"type":"heading","attrs":{"level":3},"content":[{"type":"text","text":"Deep "},{"type":"text","text":"title","marks":[{"type":"em"}]}]},
        {"type":"heading","attrs":{"level":9},"content":[{"type":"text","text":"Clamped"}]},
        {"type":"paragraph","content":[]},
        {"type":"rule"}
        """#)
        #expect(output == """
            # Runbook

            First line
            second line

            ### Deep *title*

            ###### Clamped

            ---
            """)
    }

    @Test
    func textMarksBecomeMarkdown() throws {
        let output = try markdown(#"""
        {"type":"paragraph","content":[
          {"type":"text","text":"bold ","marks":[{"type":"strong"}]},
          {"type":"text","text":"both","marks":[{"type":"strong"},{"type":"em"}]},
          {"type":"text","text":" "},
          {"type":"text","text":"gone","marks":[{"type":"strike"}]},
          {"type":"text","text":" "},
          {"type":"text","text":"let x = `y`","marks":[{"type":"code"},{"type":"strong"}]},
          {"type":"text","text":" plain","marks":[{"type":"underline"},{"type":"textColor","attrs":{"color":"#ff0000"}}]}
        ]}
        """#)
        #expect(output == "**bold** ***both*** ~~gone~~ `` let x = `y` `` plain")
    }

    @Test
    func linksAreKeptOnlyForSafeTargets() throws {
        let output = try markdown(#"""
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
        """#)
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
    func nestedListsAndChecklistsKeepTheirStructure() throws {
        let output = try markdown(#"""
        {"type":"bulletList","content":[
          {"type":"listItem","content":[
            {"type":"paragraph","content":[{"type":"text","text":"Fruit"}]},
            {"type":"orderedList","attrs":{"order":3},"content":[
              {"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"Apple"}]}]},
              {"type":"listItem","content":[
                {"type":"paragraph","content":[{"type":"text","text":"Pear"}]},
                {"type":"paragraph","content":[{"type":"text","text":"Second paragraph"}]},
                {"type":"bulletList","content":[
                  {"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"Deep"}]}]}
                ]}
              ]}
            ]}
          ]},
          {"type":"listItem","content":[{"type":"codeBlock","attrs":{"language":"sh"},"content":[{"type":"text","text":"ls -la"}]}]}
        ]},
        {"type":"taskList","attrs":{"localId":"t"},"content":[
          {"type":"taskItem","attrs":{"state":"DONE","localId":"1"},"content":[{"type":"text","text":"Write tests"}]},
          {"type":"taskItem","attrs":{"state":"TODO","localId":"2"},"content":[{"type":"text","text":"Ship "},{"type":"mention","attrs":{"id":"abc","text":"@Ada"}}]},
          {"type":"taskList","content":[
            {"type":"taskItem","attrs":{"state":"TODO"},"content":[{"type":"text","text":"Nested"}]}
          ]}
        ]},
        {"type":"decisionList","content":[
          {"type":"decisionItem","attrs":{"state":"DECIDED"},"content":[{"type":"text","text":"Use ADF"}]}
        ]}
        """#)
        #expect(output == """
            - Fruit
              3. Apple
              4. Pear

                 Second paragraph
                 - Deep
            - ```sh
              ls -la
              ```

            - [x] Write tests
            - [ ] Ship @Ada
              - [ ] Nested

            - Decision: Use ADF
            """)
    }

    @Test
    func tablesBecomePipeTables() throws {
        let output = try markdown(#"""
        {"type":"table","attrs":{"isNumberColumnEnabled":false},"content":[
          {"type":"tableRow","content":[
            {"type":"tableHeader","content":[{"type":"paragraph","content":[{"type":"text","text":"Name"}]}]},
            {"type":"tableHeader","content":[{"type":"paragraph","content":[{"type":"text","text":"Value"}]}]}
          ]},
          {"type":"tableRow","content":[
            {"type":"tableCell","content":[{"type":"paragraph","content":[{"type":"text","text":"a|b"}]}]},
            {"type":"tableCell","content":[
              {"type":"paragraph","content":[{"type":"text","text":"line 1"}]},
              {"type":"bulletList","content":[{"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"item"}]}]}]}
            ]}
          ]},
          {"type":"tableRow","content":[
            {"type":"tableCell","content":[{"type":"paragraph","content":[{"type":"text","text":"short row"}]}]}
          ]}
        ]},
        {"type":"table","content":[
          {"type":"tableRow","content":[
            {"type":"tableCell","content":[{"type":"paragraph","content":[{"type":"text","text":"no header"}]}]}
          ]}
        ]}
        """#)
        #expect(output == """
            | Name | Value |
            | --- | --- |
            | a\\|b | line 1<br>- item |
            | short row |  |

            |  |
            | --- |
            | no header |
            """)
    }

    @Test
    func codeBlocksKeepLanguageAndChooseASafeFence() throws {
        let output = try markdown(#"""
        {"type":"codeBlock","attrs":{"language":"swift"},"content":[{"type":"text","text":"let a = 1\n```\nlet b = 2"}]},
        {"type":"codeBlock","attrs":{"language":"c++\n```evil"},"content":[{"type":"text","text":"int x;"}]},
        {"type":"codeBlock","content":[]}
        """#)
        #expect(output == """
            ````swift
            let a = 1
            ```
            let b = 2
            ````

            ```c++evil
            int x;
            ```

            ```

            ```
            """)
    }

    @Test
    func quotesPanelsAndExpandsAreLabelled() throws {
        let output = try markdown(#"""
        {"type":"blockquote","content":[
          {"type":"paragraph","content":[{"type":"text","text":"Quoted"}]},
          {"type":"paragraph","content":[{"type":"text","text":"Twice"}]}
        ]},
        {"type":"panel","attrs":{"panelType":"warning"},"content":[
          {"type":"paragraph","content":[{"type":"text","text":"Mind the gap"}]},
          {"type":"bulletList","content":[{"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"point"}]}]}]}
        ]},
        {"type":"panel","attrs":{"panelType":"custom"},"content":[{"type":"paragraph","content":[{"type":"text","text":"Custom"}]}]},
        {"type":"expand","attrs":{"title":"Details\nhere"},"content":[{"type":"paragraph","content":[{"type":"text","text":"Hidden text"}]}]}
        """#)
        #expect(output == """
            > Quoted
            >
            > Twice

            > **Warning**
            >
            > Mind the gap
            >
            > - point

            > **Panel**
            >
            > Custom

            **Expand: Details here**

            Hidden text
            """)
    }

    @Test
    func mediaBecomesAttachmentReferences() throws {
        let output = try markdown(#"""
        {"type":"mediaSingle","attrs":{"layout":"center"},"content":[
          {"type":"media","attrs":{"type":"file","id":"6f1c-22","collection":"contentId-42","alt":"diagram.png"}},
          {"type":"caption","content":[{"type":"text","text":"Figure 1"}]}
        ]},
        {"type":"mediaGroup","content":[
          {"type":"media","attrs":{"type":"file","id":"aa-1","collection":"c"}},
          {"type":"media","attrs":{"type":"external","url":"https://example.org/img.png","alt":"logo"}},
          {"type":"media","attrs":{"type":"external","url":"javascript:alert(1)"}}
        ]},
        {"type":"paragraph","content":[{"type":"text","text":"See "},{"type":"mediaInline","attrs":{"type":"file","id":"bb-2","alt":"spec.pdf"}}]}
        """#)
        #expect(output == """
            [Attachment: diagram.png, media ID 6f1c-22]
            *Figure 1*

            [Attachment: media ID aa-1]
            [Image: logo](https://example.org/img.png)
            [Attachment]

            See [Attachment: spec.pdf, media ID bb-2]
            """)
    }

    @Test
    func macrosAreDescribedAndNeverExpanded() throws {
        let rendered = try render(#"""
        {"type":"extension","attrs":{"extensionType":"com.atlassian.confluence.macro.core","extensionKey":"toc","parameters":{"macroParams":{"maxLevel":{"value":"3"}},"macroMetadata":{"title":"Table of Contents"}}}},
        {"type":"bodiedExtension","attrs":{"extensionType":"com.atlassian.confluence.macro.core","extensionKey":"excerpt\n# injected"},"content":[
          {"type":"paragraph","content":[{"type":"text","text":"Body stays readable"}]}
        ]},
        {"type":"paragraph","content":[{"type":"text","text":"Status "},{"type":"inlineExtension","attrs":{"extensionKey":"jira","parameters":{"macroParams":{"key":{"value":"ABC-1"}}}}}]},
        {"type":"extension","attrs":{}}
        """#)
        #expect(rendered.markdown == """
            [Confluence macro "toc" (Table of Contents) not rendered]

            [Confluence macro "excerpt # injected" not rendered]

            Body stays readable

            Status [Confluence macro "jira" not rendered]

            [Confluence macro not rendered]
            """)
        #expect(rendered.unsupportedTypes.isEmpty)
        #expect(!rendered.markdown.contains("maxLevel"))
        #expect(!rendered.markdown.contains("ABC-1"))
    }

    @Test
    func inlineNodesAreRendered() throws {
        let output = try markdown(#"""
        {"type":"paragraph","content":[
          {"type":"mention","attrs":{"id":"5b10","text":"Grace"}},
          {"type":"text","text":" "},
          {"type":"mention","attrs":{"id":"5b11"}},
          {"type":"text","text":" "},
          {"type":"emoji","attrs":{"shortName":":rocket:","text":"🚀"}},
          {"type":"emoji","attrs":{"shortName":":custom:"}},
          {"type":"text","text":" "},
          {"type":"date","attrs":{"timestamp":"1700000000000"}},
          {"type":"text","text":" "},
          {"type":"status","attrs":{"text":"IN PROGRESS","color":"blue"}},
          {"type":"text","text":" "},
          {"type":"inlineCard","attrs":{"url":"https://example.org/card"}},
          {"type":"text","text":" "},
          {"type":"inlineCard","attrs":{"data":{"name":"x"}}},
          {"type":"text","text":" "},
          {"type":"placeholder","attrs":{"text":"Type here"}}
        ]},
        {"type":"blockCard","attrs":{"url":"/wiki/spaces/DOCS/pages/7"}}
        """#)
        #expect(output == """
            @Grace @user:5b11 🚀:custom: 2023-11-14 [Status: IN PROGRESS] [https://example.org/card](https://example.org/card) [Smart link] Type here

            [https://example-docs.atlassian.net/wiki/spaces/DOCS/pages/7](https://example-docs.atlassian.net/wiki/spaces/DOCS/pages/7)
            """)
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
    func nestingAndSizeLimitsAreEnforcedAndReported() throws {
        let deep = ConfluenceADFRenderer.render(
            nestedQuotes(depth: 60), siteURL: site, limits: .init(maximumDepth: 10, maximumNodes: 20_000)
        )
        #expect(deep.depthLimitReached)
        #expect(deep.markdown.contains(ConfluenceADFRenderer.depthNotice))
        #expect(!deep.markdown.contains("bottom"))

        let paragraphs = (0..<50).map { #"{"type":"paragraph","content":[{"type":"text","text":"p\#($0)"}]}"# }
        let large = try render(paragraphs.joined(separator: ","), limits: .init(maximumDepth: 48, maximumNodes: 20))
        #expect(large.nodeLimitReached)
        #expect(large.markdown.hasSuffix(ConfluenceADFRenderer.nodeNotice))
        #expect(large.markdown.contains("p0"))
        #expect(!large.markdown.contains("p49"))

        let complete = try render(paragraphs.joined(separator: ","))
        #expect(!complete.nodeLimitReached)
        #expect(!complete.depthLimitReached)
        #expect(complete.markdown.contains("p49"))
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

    @Test
    func documentsThatAreNotADocNodeStillRender() throws {
        let bare = ConfluenceADFRenderer.render(
            try jsonValue(#"{"type":"paragraph","content":[{"type":"text","text":"bare"}]}"#), siteURL: nil
        )
        #expect(bare.markdown == "bare")
        let empty = ConfluenceADFRenderer.render(try jsonValue(#"{"type":"doc","version":1,"content":[]}"#), siteURL: nil)
        #expect(empty.markdown.isEmpty)
        // Without a site, a site-relative link has no safe absolute form.
        let relative = ConfluenceADFRenderer.render(
            try jsonValue(#"{"type":"paragraph","content":[{"type":"text","text":"x","marks":[{"type":"link","attrs":{"href":"/wiki/x"}}]}]}"#),
            siteURL: nil
        )
        #expect(relative.markdown == "x [link omitted: unsupported target]")
    }
}
