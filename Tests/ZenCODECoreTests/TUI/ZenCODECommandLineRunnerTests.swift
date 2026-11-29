//
//  ZenCODECommandLineRunnerTests.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
import Synchronization
import Testing
import ToolCore

@Suite
struct ZenCODECommandLineRunnerTests {
    @Test
    func headlessArgumentRequiresAValueAndRejectsACP() {
        #expect(throws: AgentConfigurationError.self) {
            try AgentConfiguration.validateArguments(["zen", "-p"])
        }
        #expect(throws: AgentConfigurationError.self) {
            try AgentConfiguration.validateArguments(["zen", "-p", "--model", "example/model"])
        }
        #expect(throws: AgentConfigurationError.self) {
            try AgentConfiguration.validateArguments(["zen", "-p", "-"])
        }
        #expect(throws: AgentConfigurationError.self) {
            try AgentConfiguration.validateArguments(["zen", "--acp", "-p", "hello"])
        }
        #expect(throws: AgentConfigurationError.self) {
            try AgentConfiguration.validateArguments(["zen", "-p", "hello", "--acp"])
        }
    }

    @Test
    func jsonlArgumentSelectsHeadlessOutputAndRejectsACP() throws {
        let configuration = try AgentConfiguration(
            arguments: ["zen", "--jsonl", "-p", "summarize this", "--help"]
        )
        #expect(configuration.jsonl)
        #expect(configuration.runMode == .headless)
        #expect(configuration.headlessPrompt == "summarize this")
        try AgentConfiguration.validateArguments(["zen", "-p", "summarize this", "--jsonl"])

        #expect(throws: AgentConfigurationError.self) {
            try AgentConfiguration.validateArguments(["zen", "--jsonl"])
        }
        #expect(throws: AgentConfigurationError.self) {
            try AgentConfiguration.validateArguments(["zen", "--json"])
        }
    }

    @Test
    func jsonlWriterSerializesOrderedRecordsAndFencesAfterClose() async throws {
        let lines = Mutex<[Data]>([])
        let writer = ZenCODEHeadlessJSONLWriter(runID: "run-1") { data in
            lines.withLock { $0.append(data) }
        }
        await writer.start()
        await writer.write(event: .content("hello\nworld"))
        await writer.write(result: DirectAgentResponse(
            text: "hello",
            stopReason: "stop",
            modelID: "test-model"
        ))
        await writer.close()
        await writer.write(event: .status("late"))

        let records = try lines.withLock { values in
            try values.map { data in
                try JSONDecoder().decode(JSONValue.self, from: data)
            }
        }
        #expect(records.count == 3)
        #expect(records[0].objectValue?["schema_version"]?.intValue == 1)
        #expect(records[0].objectValue?["type"]?.stringValue == "run.started")
        #expect(records[0].objectValue?["run_id"]?.stringValue == "run-1")
        #expect(records[1].objectValue?["type"]?.stringValue == "message.completed")
        #expect(records[1].objectValue?["text"]?.stringValue == "hello")
        #expect(records[2].objectValue?["type"]?.stringValue == "run.completed")
        #expect(records[2].objectValue?["status"]?.stringValue == "completed")
        #expect(records.allSatisfy { $0.objectValue?["run_id"]?.stringValue == "run-1" })
    }

    @Test
    func jsonlWriterExposesOnlyApprovedToolFieldsAndTerminalError() throws {
        let started = DirectAgentToolCall(
            id: "call-1",
            name: "local.read",
            argumentsObject: ["path": "/tmp/secret"],
            argumentsJSON: "{\"path\":\"/tmp/secret\"}"
        )
        let result = DirectAgentToolResult(
            output: "secret output",
            summary: "secret summary",
            status: .failed,
            attachments: [AgentRuntimeAttachment(
                kind: .image,
                originalFilename: "secret.png"
            )]
        )
        let startedRecord = ZenCODEHeadlessJSONLProtocol.record(
            for: .toolCallStarted(started),
            runID: "run-1"
        )
        let completedRecord = ZenCODEHeadlessJSONLProtocol.record(
            for: .toolCallCompleted(started, result),
            runID: "run-1"
        )
        let errorRecord = ZenCODEHeadlessJSONLProtocol.error(
            runID: "run-1",
            SensitiveHeadlessTestError()
        )

        #expect(startedRecord?.objectValue?.keys.sorted() == [
            "id", "name", "run_id", "schema_version", "type"
        ])
        #expect(completedRecord?.objectValue?.keys.sorted() == [
            "id", "name", "run_id", "schema_version", "status", "type"
        ])
        #expect(completedRecord?.objectValue?["status"]?.stringValue == "failed")
        #expect(errorRecord.objectValue?.keys.sorted() == [
            "category", "message", "run_id", "schema_version", "type"
        ])
        #expect(errorRecord.objectValue?["type"]?.stringValue == "error")
        #expect(errorRecord.objectValue?["run_id"]?.stringValue == "run-1")
        #expect(errorRecord.objectValue?["category"]?.stringValue == "runtime")
        #expect(errorRecord.objectValue?["message"]?.stringValue == "An unexpected error interrupted the run.")
        #expect(!String(decoding: try ZenCODEHeadlessJSONLProtocol.encoded(errorRecord), as: UTF8.self).contains("secret"))
    }

    @Test
    func promptFileArgumentIsAcceptedAloneAndWithInlinePromptInAnyOrder() throws {
        try AgentConfiguration.validateArguments(["zen", "-f", "/tmp/prompt.md"])
        try AgentConfiguration.validateArguments(["zen", "-p", "summarize", "-f", "/tmp/prompt.md"])
        try AgentConfiguration.validateArguments(["zen", "-f", "/tmp/prompt.md", "-p", "summarize"])
        try AgentConfiguration.validateArguments(["zen", "--jsonl", "-f", "/tmp/prompt.md"])
        try AgentConfiguration.validateArguments(["zen", "-f", "/tmp/prompt.md", "--jsonl"])
        try AgentConfiguration.validateArguments(
            ["zen", "--prompt", "summarize", "-f", "/tmp/prompt.md", "--jsonl"]
        )
    }

    @Test
    func modeArgumentsSelectTheirRunMode() throws {
        // `--help` keeps the parser from reading the persisted configuration.
        let tui = try AgentConfiguration(arguments: ["zen", "--tui", "--help"])
        #expect(tui.runMode == .tui)
        #expect(tui.resolvedRunMode(stdinIsTerminal: true) == .tui)

        let telegram = try AgentConfiguration(arguments: ["zen", "--telegram", "--help"])
        #expect(telegram.runMode == .telegram)
        #expect(telegram.resolvedRunMode(stdinIsTerminal: false) == .telegram)

        let acp = try AgentConfiguration(arguments: ["zen", "--acp", "--help"])
        #expect(acp.runMode == .acp)
        #expect(acp.resolvedRunMode(stdinIsTerminal: false) == .acp)
    }

    @Test(arguments: ["--tui", "--telegram"])
    func aModeArgumentConflictsWithEveryHeadlessOptionInAnyOrder(flag: String) {
        let promptConflict = "Options \(flag) and -p/--prompt cannot be combined."
        #expect(promptArgumentError([flag, "-p", "x"]) == promptConflict)
        #expect(promptArgumentError(["-p", "x", flag]) == promptConflict)
        #expect(promptArgumentError([flag, "--prompt", "x"]) == promptConflict)
        #expect(promptArgumentError(["--prompt", "x", flag]) == promptConflict)

        let fileConflict = "Options \(flag) and -f cannot be combined."
        #expect(promptArgumentError([flag, "-f", "/a"]) == fileConflict)
        #expect(promptArgumentError(["-f", "/a", flag]) == fileConflict)

        let jsonlConflict = "Options \(flag) and --jsonl cannot be combined."
        #expect(promptArgumentError([flag, "--jsonl"]) == jsonlConflict)
        #expect(promptArgumentError(["--jsonl", flag]) == jsonlConflict)
        #expect(promptArgumentError([flag, "--jsonl", "-p", "x"]) == jsonlConflict)
        #expect(promptArgumentError(["-p", "x", "--jsonl", flag]) == promptConflict)
    }

    @Test
    func jsonlErrorsUseOnlyClosedCategoriesAndRedactedMessages() throws {
        #expect(Set(ZenCODEHeadlessJSONLProtocol.ErrorCategory.allCases.map(\.rawValue)) == [
            "configuration", "provider", "runtime"
        ])

        let sensitive = ZenCODEHeadlessJSONLProtocol.error(
            runID: "redacted",
            SensitiveHeadlessTestError()
        )
        let encoded = String(
            decoding: try ZenCODEHeadlessJSONLProtocol.encoded(sensitive),
            as: UTF8.self
        )
        #expect(!encoded.contains("/Users/alice/.secrets/token"))
        #expect(!encoded.contains("sk-private"))
        #expect(sensitive.objectValue?["category"]?.stringValue == "runtime")
        #expect(sensitive.objectValue?["message"]?.stringValue == "An unexpected error interrupted the run.")

        let transport = ZenCODEHeadlessJSONLProtocol.error(
            runID: "transport",
            URLError(.timedOut)
        )
        #expect(transport.objectValue?["category"]?.stringValue == "provider")
        #expect(transport.objectValue?["message"]?.stringValue == "An unexpected error interrupted the run.")

        let invalid = ZenCODEHeadlessJSONLProtocol.error(
            runID: "configuration",
            AgentConfigurationError.unknownArgument("--token=sk-private")
        )
        #expect(invalid.objectValue?["category"]?.stringValue == "configuration")
        #expect(invalid.objectValue?["message"]?.stringValue == "Invalid command-line arguments.")
    }

    private func promptArgumentError(_ arguments: [String]) -> String? {
        do {
            try AgentConfiguration.validateArguments(["zen"] + arguments)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

private struct SensitiveHeadlessTestError: LocalizedError {
    var errorDescription: String? {
        "provider failed at /Users/alice/.secrets/token using sk-private"
    }
}
