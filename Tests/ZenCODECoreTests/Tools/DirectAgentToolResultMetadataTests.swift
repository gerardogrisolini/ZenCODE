//
//  DirectAgentToolResultMetadataTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime

/// The display metadata of a tool result: the summary, the status and the time
/// of every call, and the output of a failed call only, which is the
/// description of its error.
@Suite("DirectAgentToolResult metadataOnly")
struct DirectAgentToolResultMetadataTests {
    private static func call(_ name: String = "local.read") -> DirectAgentToolCall {
        DirectAgentToolCall(id: "call_1", name: name, argumentsObject: [:], argumentsJSON: "{}")
    }

    @Test
    func aCallThatSucceededKeepsItsMetadataAndNoOutput() {
        let result = DirectAgentToolResult(
            output: "the file contents",
            summary: "read 1 file",
            modelOutput: "the file contents for the model",
            elapsed: .milliseconds(1_250)
        )

        let metadata = result.metadataOnly(for: Self.call())

        #expect(metadata.output.isEmpty)
        #expect(metadata.summary == "read 1 file")
        #expect(metadata.status == .completed)
        #expect(metadata.elapsed == .milliseconds(1_250))
    }

    @Test
    func aFailedCallKeepsTheDescriptionOfItsError() {
        let failed = DirectAgentToolResult(
            output: "No such file: a.swift",
            summary: "failed",
            status: .failed,
            elapsed: .milliseconds(40)
        )
        let denied = DirectAgentToolResult(
            output: "Permission denied by the operator",
            summary: "denied",
            status: .permissionDenied
        )

        let failedMetadata = failed.metadataOnly(for: Self.call())
        #expect(failedMetadata.output == "No such file: a.swift")
        #expect(failedMetadata.summary == "failed")
        #expect(failedMetadata.status == .failed)
        #expect(failedMetadata.elapsed == .milliseconds(40))

        let deniedMetadata = denied.metadataOnly(for: Self.call())
        #expect(deniedMetadata.output == "Permission denied by the operator")
        #expect(deniedMetadata.status == .permissionDenied)
    }

    @Test
    func aCompletedResultThatIsAToolErrorKeepsItsOutput() {
        let result = DirectAgentToolResult(output: "  Tool error: boom", summary: "Tool error: boom")

        let metadata = result.metadataOnly(for: Self.call())

        #expect(metadata.output == "  Tool error: boom")
        #expect(metadata.status == .completed)
    }

    @Test
    func aLocalExecThatExitedWithAFailureKeepsItsOutput() {
        let call = Self.call("local.exec")
        let failed = DirectAgentToolResult(
            output: "exit_code: 1\nstderr:\nerror: no such target",
            summary: "exit_code: 1"
        )
        let succeeded = DirectAgentToolResult(
            output: "exit_code: 0\nstdout:\nBuild complete!",
            summary: "exit_code: 0"
        )

        #expect(failed.metadataOnly(for: call).output == failed.output)
        #expect(failed.metadataOnly(for: call).summary == "exit_code: 1")
        #expect(succeeded.metadataOnly(for: call).output.isEmpty)
        #expect(succeeded.metadataOnly(for: call).summary == "exit_code: 0")
    }

    @Test
    func theExitCodeOfAnotherToolIsNotAFailure() {
        let result = DirectAgentToolResult(output: "exit_code: 1\nstderr:\nboom", summary: "exit_code: 1")

        #expect(result.metadataOnly(for: Self.call("local.read")).output.isEmpty)
    }

    @Test
    func attachmentsAndFileChangesAreDiscardedWhateverTheStatus() {
        let attachment = AgentRuntimeAttachment(kind: .image, data: Data([1, 2, 3]), originalFilename: "shot.png")
        let change = OperationFileChange(path: "a.swift", oldText: "a", newText: "b")

        for status in [DirectAgentToolResult.Status.completed, .failed] {
            let result = DirectAgentToolResult(
                output: "Tool error: boom",
                summary: "Tool error: boom",
                status: status,
                attachments: [attachment],
                fileChanges: [change]
            )

            let metadata = result.metadataOnly(for: Self.call())

            #expect(metadata.attachments.isEmpty)
            #expect(metadata.fileChanges.isEmpty)
        }
    }
}
