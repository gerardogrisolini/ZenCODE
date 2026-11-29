//
//  LocalExecCommandParserTests.swift
//  ZenCODE
//
//  Isolated unit tests for LocalExecCommandParser segmentation and identity.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct LocalExecCommandParserTests {

    // MARK: - Review fixes: leading redirection preserved (F9)

    @Test
    func leadingRedirectionPreservedInInvocation() {
        // > victim.txt echo ok: the redirection must remain visible.
        let candidates = LocalExecCommandParser.authorizationCandidates(
            in: "> victim.txt cat file"
        )
        #expect(candidates.count == 1)
        #expect(candidates.first?.identity == "cat")
        #expect(candidates.first?.invocation.contains("victim.txt") == true)
    }

    // MARK: - Review fixes: privilege wrappers and dynamic builtins

    @Test
    func evalSourceTrapRemainPromptWorthy() {
        // Dynamic builtins are not in the skip list, so they surface.
        #expect(
            LocalExecCommandParser.authorizationCandidates(in: "eval \"$CMD\"").first?.identity == "eval"
        )
        #expect(
            LocalExecCommandParser.authorizationCandidates(in: "source script.sh").first?.identity == "source"
        )
        #expect(
            LocalExecCommandParser.authorizationCandidates(in: "trap cleanup EXIT").first?.identity == "trap"
        )
    }

    // MARK: - Review fixes: fail-closed limits (F3)

    @Test
    func deeplyNestedSubstitutionStaysFailClosed() {
        // Build a command nested deeper than maxCandidateDepth (8). The parser
        // must still produce at least one candidate (fail-closed), never empty.
        var command = "rm -rf /tmp/x"
        for _ in 0..<12 {
            command = "cat \"$(\(command))\""
        }
        let candidates = LocalExecCommandParser.authorizationCandidates(in: command)
        #expect(!candidates.isEmpty)
        #expect(candidates.contains { $0.identity == LocalExecCommandParser.analysisDepthLimitIdentity })
    }
}
