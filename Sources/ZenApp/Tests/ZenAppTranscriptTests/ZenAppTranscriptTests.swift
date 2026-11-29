import Foundation
import SwiftUI
import Testing
import ToolCore
import ZenAppTheme
import ZenCODECore

@testable import ZenAppTranscript

// MARK: - Fixtures

private func toolCall(
    _ name: String,
    _ arguments: [String: Any] = [:],
    presentation: ToolPresentationDefinition? = nil
) -> DirectAgentToolCall {
    DirectAgentToolCall(
        id: "call-1",
        name: name,
        argumentsObject: arguments,
        argumentsJSON: "",
        presentation: presentation
    )
}

/// The presentation `local.exec` declares in `DirectProcessToolDescriptors`.
private let localExecPresentation = ToolPresentationDefinition(
    title: "Command",
    action: "Run",
    kind: .execute,
    target: .argument(["command"], format: .command)
)

// MARK: - Tool status

@Suite("Tool call status")
struct ZenToolCallStatusTests {



    @Test("a permission denial is its own status, not a plain failure")
    func permissionDenied() {
        let denied = DirectAgentToolResult(output: "denied", summary: "denied", status: .permissionDenied)
        let status = ZenToolCallStatus(call: toolCall("local.exec", ["command": "rm -rf /"]), result: denied)
        #expect(status == .permissionDenied)
        #expect(status.glyph == "⊘")
        #expect(status.role == .failure)
    }

    @Test("local.exec fails on a non-zero canonical exit code only")
    func localExecExitCode() {
        let call = toolCall("local.exec", ["command": "false"])
        let nonZero = DirectAgentToolResult(output: "exit_code: 2\nstderr:\nboom", summary: "exit_code: 2")
        let zero = DirectAgentToolResult(output: "exit_code: 0\nstdout:\nok", summary: "exit_code: 0")
        let phrase = DirectAgentToolResult(output: "stdout:\nexit_code: 3", summary: "ran")
        #expect(ZenToolCallStatus(call: call, result: nonZero) == .failed)
        #expect(ZenToolCallStatus(call: call, result: zero) == .completed)
        #expect(ZenToolCallStatus(call: call, result: phrase) == .completed)
        // Another tool's output is never read as a process result.
        #expect(ZenToolCallStatus(call: toolCall("local.read"), result: nonZero) == .completed)
    }

}

// MARK: - Compact line

@Suite("Tool call compact line")
struct ZenToolCompactLineTests {





}

// MARK: - Line diff

@Suite("Line diff")
struct ZenLineDiffTests {



    @Test("context hunks keep the changes with their context and merge overlaps")
    func contextHunks() {
        let old = (1...20).map { "line \($0)" }.joined(separator: "\n")
        var newLines = (1...20).map { "line \($0)" }
        newLines[1] = "changed 2"
        newLines[17] = "changed 18"
        let rows = ZenToolCallFormatting.lineDiff(old: old, new: newLines.joined(separator: "\n"))
        let hunks = ZenToolCallFormatting.contextHunks(rows, context: 2)
        #expect(hunks.count == 2)
        #expect(hunks[0].first?.oldLineNumber == 1)
        #expect(hunks[0].filter { $0.kind != .context }.count == 2)
        #expect(hunks[1].last?.oldLineNumber == 20)
        let merged = ZenToolCallFormatting.contextHunks(rows, context: 10)
        #expect(merged.count == 1)
    }
}

// MARK: - File artifact diffs

@Suite("File artifact diffs")
struct ZenFileArtifactDiffTests {






}

// MARK: - Bounding

@Suite("Output bounding")
struct ZenOutputBoundingTests {




}

// MARK: - Status roles

@Suite("Status roles")
struct ZenStatusRoleTests {






}

// MARK: - Welcome summary

@MainActor
@Suite("Welcome summary")
struct ZenWelcomeSummaryTests {
    private static let workspace = URL(fileURLWithPath: "/tmp/project")

    private static func skill(_ title: String) -> PromptSkill {
        PromptSkill(canonicalName: title.lowercased(), title: title, summary: "", promptBody: "", sourceHash: title)
    }







}
