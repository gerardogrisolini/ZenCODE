//
//  PromptSkillMarkdownParserTests.swift
//  ZenCODE
//

import Testing
import ZenCODERuntime

@Suite
struct PromptSkillMarkdownParserTests {
    @Test(arguments: frontMatterCases)
    func readsFrontMatterScalars(_ testCase: FrontMatterCase) throws {
        let markdown = (["---"] + testCase.frontMatter + ["---", "Body text"])
            .joined(separator: "\n")

        let payload = try PromptSkillMarkdownParser.parse(
            markdown: markdown,
            sourceFilename: "SKILL.md"
        )

        if let canonicalName = testCase.canonicalName {
            #expect(payload.canonicalName == canonicalName, "\(testCase.label)")
        }
        if let summary = testCase.summary {
            #expect(payload.summary == summary, "\(testCase.label)")
        }
        if let title = testCase.title {
            #expect(payload.title == title, "\(testCase.label)")
        }
    }
}

struct FrontMatterCase: Sendable, CustomTestStringConvertible {
    let label: String
    let frontMatter: [String]
    var canonicalName: String?
    var summary: String?
    var title: String?

    var testDescription: String { label }
}

private let frontMatterCases: [FrontMatterCase] = [
    FrontMatterCase(
        label: "1: nested keys do not override top-level ones",
        frontMatter: [
            "name: pdf",
            "description: Top-level description",
            "metadata:",
            "  author:",
            "    name: John Doe",
            "  description: nested description",
            "  title: Internal"
        ],
        canonicalName: "pdf",
        summary: "Top-level description",
        title: "Pdf"
    ),
    FrontMatterCase(
        label: "2: plain value continued on an indented line",
        frontMatter: [
            "name: demo",
            "description: Use this skill when the user asks about PDFs,",
            "  forms, or document extraction."
        ],
        summary: "Use this skill when the user asks about PDFs, forms, or document extraction."
    ),
    FrontMatterCase(
        label: "3: double-quoted value with escapes on two lines",
        frontMatter: [
            "name: demo",
            #"description: "Say \"hi\" to the user"#,
            #"  and continue here.""#
        ],
        summary: #"Say "hi" to the user and continue here."#
    ),
    FrontMatterCase(
        label: "4: doubled single quote",
        frontMatter: ["name: demo", "description: 'It''s done'"],
        summary: "It's done"
    ),
    FrontMatterCase(
        label: "5: value starting on the line after its key",
        frontMatter: [
            "name: demo",
            "description:",
            "  Indented description on",
            "  two lines."
        ],
        summary: "Indented description on two lines."
    ),
    FrontMatterCase(
        label: "6: comment after a plain value",
        frontMatter: ["name: pdf # v2", "description: d"],
        canonicalName: "pdf"
    ),
    FrontMatterCase(
        label: "7: comment after a quoted value",
        frontMatter: [#"name: "pdf" # stable"#, "description: d"],
        canonicalName: "pdf"
    ),
    FrontMatterCase(
        label: "8: hash inside a word is not a comment",
        frontMatter: ["name: demo", "description: Works with C# and F#"],
        summary: "Works with C# and F#"
    ),
    FrontMatterCase(
        label: "9: hash after whitespace is text in free text",
        frontMatter: ["name: demo", "description: Fix issue #12"],
        summary: "Fix issue #12"
    ),
    FrontMatterCase(
        label: "10: folded block scalar",
        frontMatter: [
            "name: demo",
            "description: >-",
            "  First line",
            "  second line.",
            "license: MIT"
        ],
        summary: "First line second line."
    ),
    FrontMatterCase(
        label: "11: literal block scalar",
        frontMatter: [
            "name: demo",
            "description: |",
            "  Line one",
            "  Line two"
        ],
        summary: "Line one Line two"
    ),
    FrontMatterCase(
        label: "12: real skill with nested metadata",
        frontMatter: [
            "name: swift-testing-pro",
            "description: Writes and reviews tests. Use when reading tests.",
            "license: MIT",
            "metadata:",
            "  author: Paul Hudson",
            #"  version: "1.0""#
        ],
        canonicalName: "swift-testing-pro",
        summary: "Writes and reviews tests. Use when reading tests."
    ),
    FrontMatterCase(
        label: "13: wholly indented front matter",
        frontMatter: ["  name: indented", "  description: Still read."],
        canonicalName: "indented",
        summary: "Still read."
    ),
    FrontMatterCase(
        label: "14: nested mapping line does not continue a plain value",
        frontMatter: ["name: x", "  description: y"],
        canonicalName: "x",
        summary: "Body text"
    ),
    FrontMatterCase(
        label: "15: nested list has no value",
        frontMatter: [
            "name: tools",
            "allowed-tools:",
            "  - Read",
            "  - name: nested",
            "description: d"
        ],
        canonicalName: "tools",
        summary: "d"
    ),
    FrontMatterCase(
        label: "16: text after a closing quote keeps the quotes",
        frontMatter: ["name: demo", #"description: "Smart" quotes are great"#],
        summary: #""Smart" quotes are great"#
    ),
    FrontMatterCase(
        label: "17: missing closing quote keeps the opening one",
        frontMatter: ["name: demo", "description: 'tis the season"],
        summary: "'tis the season"
    ),
    FrontMatterCase(
        label: "18: repeated key",
        frontMatter: ["name: first", "name: second", "description: d"],
        canonicalName: "second"
    ),
    FrontMatterCase(
        label: "19: plain value with a blank line",
        frontMatter: [
            "name: demo",
            "description: First paragraph",
            "  continues.",
            "",
            "  Second paragraph."
        ],
        summary: "First paragraph continues. Second paragraph."
    ),
    FrontMatterCase(
        label: "20: free text that starts with a hash",
        frontMatter: ["name: demo", "description: # todo"],
        summary: "# todo"
    ),
    FrontMatterCase(
        label: "21: several hashes in free text",
        frontMatter: [
            "name: demo",
            "description: Generate #hashtags and fix issue #12 in C# code"
        ],
        summary: "Generate #hashtags and fix issue #12 in C# code"
    ),
    FrontMatterCase(
        label: "22: comment line inside a continued value",
        frontMatter: [
            "name: demo",
            "description: Uses colors",
            "  # internal note",
            "  and shapes."
        ],
        summary: "Uses colors and shapes."
    )
]
