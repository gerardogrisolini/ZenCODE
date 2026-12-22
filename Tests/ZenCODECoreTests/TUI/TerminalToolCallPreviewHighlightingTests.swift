//
//  TerminalToolCallPreviewHighlightingTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The colors of the rows the preview of a tool call repaints while the model
/// writes it: a block comment that spans rows is colored as in the code block
/// the text ends up in, and each source of a call starts from nothing.
@Suite
struct TerminalToolCallPreviewHighlightingTests: TerminalHighlightingFixtures {
    private typealias Formatter = TerminalToolCallPreviewFormatter
    private typealias Renderer = TerminalCodeBlockRenderer

    /// The colored copies the preview wrote over the plain rows, in order: what
    /// follows each carriage return, up to the reset that ends its row.
    private static func repaints(in text: String) -> [String] {
        text.components(separatedBy: "\r").dropFirst().map { segment in
            var row = segment.components(separatedBy: "\n").first ?? ""
            if row.hasSuffix(Renderer.reset) {
                row.removeLast(Renderer.reset.count)
            }
            return annotated(row)
        }
    }

    private static func start(_ tool: String, path: String = "a.swift") -> [DirectAgentToolCallPreview] {
        [.toolStarted(name: tool), .parameterStarted(name: "path"), .parameterText(path), .parameterEnded]
    }

    private static func source(_ name: String, _ text: String) -> [DirectAgentToolCallPreview] {
        [.parameterStarted(name: name), .parameterText(text), .parameterEnded]
    }

    /// The text written for `previews`, fed one fragment after the other.
    private static func write(_ previews: [DirectAgentToolCallPreview]) -> String {
        var formatter = Formatter(isInteractive: true, lineInset: "", palette: palette)
        var output = previews.map { formatter.consume($0, columns: { 200 }) }.joined()
        output += formatter.consume(.ended, columns: { 200 })
        return output
    }

    @Test
    func aBlockCommentSpanningRowsIsColoredAsInTheFinalBlock() {
        let code = "/* note\nlet b = 1\n*/\nlet c = 2"
        let output = Self.write(Self.start("local.write") + Self.source("content", code))

        let repainted = Self.repaints(in: output)
        #expect(repainted == ["[c:/* note]", "[c:let b = 1]", "[c:*/]", "[k:let] c = [n:2]"])
        #expect(repainted == Self.block(code, "swift"))
    }

    @Test
    func eachSourceOfACallStartsFromNothing() {
        let keyword = "\(Self.palette.syntaxKeyword)let\(Renderer.reset)"

        // The `new` argument is another source than the unfinished comment of `old`.
        let edit = Self.write(
            Self.start("local.edit") + Self.source("old", "/* open") + Self.source("new", "let x = 1")
        )
        #expect(edit.contains(keyword))

        // So is the next string of an edit list.
        let list = "[{\"old\":\"/* open\",\"new\":\"let x = 1\"}]"
        let multiEdit = Self.write(Self.start("local.multiEdit") + Self.source("edits", list))
        #expect(multiEdit.contains(keyword))

        // And the next call.
        let calls = Self.write(
            Self.start("local.write") + Self.source("content", "/* open")
                + Self.start("local.write") + Self.source("content", "let x = 1")
        )
        #expect(calls.contains(keyword))
    }
}
