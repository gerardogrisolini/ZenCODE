//
//  MemoryLearningLedgerTests.swift
//  ZenCODECoreTests
//
//  Which tool calls the consolidation ledger ignores: the memory's read-only
//  tools neither invalidate the evidence of a turn nor join it, while every
//  other `memory.*` call still fails closed. Synthetic events only: no file is
//  read and no tool runs.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct MemoryLearningLedgerTests {
    private static let memoryReads = ["memory.read", "memory.get", "memory.search"]

    @Test("memory.read, memory.get and memory.search neither invalidate the evidence nor join it, whatever their outcome")
    func memoryReadsAreIgnored() async {
        let ledger = Self.ledger()
        for (index, name) in Self.memoryReads.enumerated() {
            await Self.run(ledger, name: name, id: "before-\(index)", arguments: ["query": "cache layout"])
        }
        await Self.correct(ledger, id: "edit")
        for (index, status) in [DirectAgentToolResult.Status.completed, .failed, .permissionDenied].enumerated() {
            for name in Self.memoryReads {
                // A path in the arguments, outside the workspace or sensitive,
                // is not looked at either.
                await Self.run(
                    ledger,
                    name: name,
                    id: "\(name)-\(index)",
                    arguments: ["path": "/etc/secrets"],
                    output: "Summary: recalled note",
                    status: status
                )
            }
        }
        await Self.verify(ledger, id: "test")
        for name in Self.memoryReads {
            await Self.run(ledger, name: name, id: "after-\(name)", output: "Summary: recalled note")
        }

        let delta = await ledger.delta()
        #expect(delta.map(\.id) == ["edit", "test"])
        #expect(delta.map(\.kind) == [.correction, .verification])
    }

    @Test("Memory reads alone are no evidence, and leave a decision turn's evidence as it was")
    func memoryReadsAreNoEvidence() async {
        let empty = Self.ledger()
        for name in Self.memoryReads {
            await Self.run(empty, name: name, id: name, output: "Summary: recalled note")
        }
        #expect(await empty.delta().isEmpty)

        let decided = Self.ledger(prompt: "We decided: the cache layout stays one directory per project.")
        await Self.run(decided, name: "local.read", id: "file", arguments: ["path": "Sources/Cache.swift"], output: "enum Cache {}")
        for name in Self.memoryReads {
            await Self.run(decided, name: name, id: name, output: "Summary: recalled note")
        }
        #expect(await decided.delta().map(\.id) == ["user-decision", "file"])
    }

    @Test("A saturated ledger and many pending memory reads do not turn a memory read into an overflow")
    func memoryReadsNeverFillTheLedger() async {
        let ledger = Self.ledger()
        for index in 0..<22 {
            await Self.run(
                ledger, name: "local.read", id: "read-\(index)",
                arguments: ["path": "Sources/File\(index).swift"], output: "struct File\(index) {}"
            )
        }
        await Self.correct(ledger, id: "edit")
        await Self.verify(ledger, id: "test")
        #expect(await ledger.delta().count == 24)

        for index in 0..<200 {
            let call = Self.call(name: "memory.search", id: "pending-\(index)")
            await ledger.record(.toolCallStarted(call))
        }
        for name in Self.memoryReads {
            await Self.run(ledger, name: name, id: name, output: "Summary: recalled note")
        }
        #expect(await ledger.delta().count == 24)
    }

    @Test("Every other memory tool still invalidates the evidence", arguments: [
        "memory.write", "memory.update", "memory.archive", "memory.restore", "memory.delete", "memory.readAll", "memory",
    ])
    func otherMemoryToolsFailClosed(name: String) async {
        let ledger = Self.ledger()
        await Self.correct(ledger, id: "edit")
        await Self.verify(ledger, id: "test")
        #expect(await ledger.delta().count == 2)

        await Self.run(ledger, name: name, id: "mutation")
        #expect(await ledger.delta().isEmpty)
    }

    // MARK: - Events

    private static func ledger(prompt: String = "Fix the cache.") -> MemoryLearningLedger {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryLearningLedgerTests-\(UUID().uuidString)", isDirectory: true)
        return MemoryLearningLedger(workspace: workspace, prompt: prompt)
    }

    private static func call(name: String, id: String, arguments: [String: Any] = [:]) -> DirectAgentToolCall {
        DirectAgentToolCall(id: id, name: name, argumentsObject: arguments, argumentsJSON: "{}")
    }

    private static func run(
        _ ledger: MemoryLearningLedger,
        name: String,
        id: String,
        arguments: [String: Any] = [:],
        output: String = "done",
        status: DirectAgentToolResult.Status = .completed
    ) async {
        let call = call(name: name, id: id, arguments: arguments)
        await ledger.record(.toolCallStarted(call))
        await ledger.record(.toolCallCompleted(call, DirectAgentToolResult(output: output, summary: name, status: status)))
    }

    private static func correct(_ ledger: MemoryLearningLedger, id: String) async {
        await run(ledger, name: "local.edit", id: id, arguments: ["path": "Sources/Cache.swift", "old": "a", "new": "b"])
    }

    private static func verify(_ ledger: MemoryLearningLedger, id: String) async {
        await run(
            ledger,
            name: "swift.test",
            id: id,
            output: """
                command: swift test --filter CacheTests
                status: passed (exit 0)
                timed_out: false
                stdout_truncated: false
                stderr_truncated: false
                """
        )
    }
}
