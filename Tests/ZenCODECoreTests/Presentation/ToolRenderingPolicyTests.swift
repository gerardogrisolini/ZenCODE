//
//  ToolRenderingPolicyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// The tool-call outcome the terminal and the macOS app share: the process
/// exit code read only from a canonical line, and which calls count as failed.
@Suite
struct ToolRenderingPolicyTests {
    private static func call(_ name: String) -> DirectAgentToolCall {
        DirectAgentToolCall(id: "call_1", name: name, argumentsObject: [:], argumentsJSON: "{}")
    }

    private static func result(
        output: String = "",
        summary: String = "",
        status: DirectAgentToolResult.Status = .completed
    ) -> DirectAgentToolResult {
        DirectAgentToolResult(output: output, summary: summary, status: status)
    }

    @Test
    func exitCodeIsReadFromTheLeadingCanonicalLine() {
        let call = Self.call("local.exec")
        let samples = [("exit_code: 0", 0), ("exit_code: -9", -9), ("  exit_code: 3  \nstdout:\nx", 3)]

        for (text, expected) in samples {
            #expect(ToolRenderingPolicy.compactLocalExecExitCode(for: call, result: Self.result(summary: text)) == expected)
            // The output is read when the summary has no process line.
            #expect(ToolRenderingPolicy.compactLocalExecExitCode(for: call, result: Self.result(output: text)) == expected)
        }
    }

    @Test
    func exitCodeIsNotReadFromOtherText() {
        let call = Self.call("local.exec")
        let texts = ["exit_code: -", "exit_code: 1a", "exit_code:1", "stdout:\nexit_code: 1", "the process printed exit_code: 1"]

        for text in texts {
            #expect(ToolRenderingPolicy.compactLocalExecExitCode(for: call, result: Self.result(output: text)) == nil, "\(text)")
        }
    }

    @Test
    func failureCoversFailedResultsAndNonZeroExitCodes() {
        let exec = Self.call("local.exec")

        #expect(ToolRenderingPolicy.toolResultIsFailure(for: exec, result: Self.result(summary: "exit_code: 1")))
        #expect(!ToolRenderingPolicy.toolResultIsFailure(for: exec, result: Self.result(summary: "exit_code: 0")))
        #expect(ToolRenderingPolicy.toolResultIsFailure(for: exec, result: Self.result(status: .failed)))
        #expect(ToolRenderingPolicy.toolResultIsFailure(for: Self.call("local.read"), result: Self.result(output: "Tool error: x")))
        // The exit code is only read for `local.exec`.
        #expect(!ToolRenderingPolicy.toolResultIsFailure(for: Self.call("local.read"), result: Self.result(summary: "exit_code: 1")))
    }
}
