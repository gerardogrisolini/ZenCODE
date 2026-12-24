//
//  MemoryLearningLedgerTests.swift
//  ZenCODECoreTests
//
//  Which tool calls the consolidation ledger ignores, and which it takes as
//  evidence. The memory's read-only tools neither invalidate the evidence of a
//  turn nor join it, while every other `memory.*` call still fails closed. A
//  tool that is not a core one counts only for what its host contract declares:
//  an observation, or a verification with the evidence of its outcome.
//  Synthetic events only: no file is read and no tool runs.
//

import FeatureKit
import Foundation
import Testing
import ToolCore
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

    // MARK: - Host contract

    @Test("A tool that declares nothing is unknown, whatever its name, output and evidence", arguments: [
        "sample.status", "sample.test",
    ])
    func toolsWithoutContractFailClosed(name: String) async {
        let ledger = Self.ledger()
        await Self.correct(ledger, id: "edit")
        // The call of a feature that predates the contract: its evidence
        // is not looked at.
        await Self.run(
            ledger, name: name, id: "old", output: Self.report,
            verification: Self.evidence(succeeded: true)
        )
        #expect(await ledger.delta().isEmpty)
        await Self.verify(ledger, id: "test")
        #expect(await ledger.delta().isEmpty)
    }

    @Test("A declared observation neither invalidates the evidence nor joins it")
    func declaredObservationsAreNeutral() async {
        let ledger = Self.ledger()
        await Self.correct(ledger, id: "edit")
        await Self.run(ledger, name: "sample.status", id: "status", effect: .observation)
        await Self.run(
            ledger, name: "sample.outline", id: "outline",
            arguments: ["file_path": "Sources/Cache.swift"], effect: .observation
        )
        await Self.verify(ledger, id: "test")
        #expect(await ledger.delta().map(\.id) == ["edit", "test"])
    }

    @Test("A declared observation keeps the workspace and sensitive path checks", arguments: [
        "/etc/hosts", "Sources/.env",
    ])
    func declaredObservationsKeepPathChecks(path: String) async {
        let ledger = Self.ledger()
        await Self.correct(ledger, id: "edit")
        await Self.verify(ledger, id: "test")
        await Self.run(ledger, name: "sample.status", id: "status", arguments: ["path": path], effect: .observation)
        #expect(await ledger.delta().isEmpty)
    }

    // MARK: - Verification

    @Test("The evidence of a verification is what the tool states, never its output")
    func verificationEvidenceComesFromTheStatement() async throws {
        let ledger = Self.ledger()
        await Self.correct(ledger, id: "edit")
        await Self.run(
            ledger, name: "sample.test", id: "test", output: "anything, even: status: failed (exit 1)",
            effect: .verification, verification: Self.evidence(succeeded: true)
        )
        let evidence = try #require(await ledger.delta().last)
        #expect(evidence.kind == .verification)
        #expect(evidence.detail == "sample test: passed")
        #expect(evidence.location == ".")
        #expect(evidence.invocation == "sample.test@. sample test --filter CacheTests")
    }

    @Test("A failure is answered by a later pass of the same invocation in the same directory")
    func failuresMatchPassesByInvocationAndDirectory() async {
        for (invocation, directory, answered) in [
            ("sample test --filter CacheTests", ".", true),
            ("sample test --filter OtherTests", ".", false),
            ("sample test --filter CacheTests", "Packages/Other", false),
        ] {
            let ledger = Self.ledger()
            await Self.run(
                ledger, name: "sample.test", id: "failure", effect: .verification,
                verification: Self.evidence(succeeded: false)
            )
            await Self.correct(ledger, id: "edit")
            await Self.run(
                ledger, name: "sample.test", id: "pass", arguments: ["workingDirectory": directory],
                effect: .verification, verification: Self.evidence(succeeded: true, invocation: invocation)
            )
            let kinds = await ledger.delta().map(\.kind)
            #expect(kinds == (answered ? [.failure, .correction, .verification] : []))
        }
    }

    @Test("A verification that cannot be interpreted leaves no earlier pass authoritative")
    func uninterpretableVerificationsFailClosed() async {
        let cases: [(FeatureInvocationVerification?, String, DirectAgentToolResult.Status)] = [
            // No statement: a timeout, a truncated output, a refused call.
            (nil, Self.report, .completed),
            // A success that the result of the call contradicts.
            (Self.evidence(succeeded: true), "done", .failed),
            (Self.evidence(succeeded: true), "Tool error: no package", .completed),
            (Self.evidence(succeeded: true), "done", .permissionDenied),
            // Privacy and limits apply to both texts of the statement.
            (Self.evidence(succeeded: true, invocation: "sample test token=abc"), "done", .completed),
            (Self.evidence(succeeded: true, invocation: ""), "done", .completed),
            (Self.evidence(succeeded: true, summary: "password: hunter2"), "done", .completed),
            (Self.evidence(succeeded: true, summary: String(repeating: "a", count: 2401)), "done", .completed),
        ]
        for (index, (verification, output, status)) in cases.enumerated() {
            let ledger = Self.ledger()
            await Self.correct(ledger, id: "edit")
            await Self.verify(ledger, id: "test")
            #expect(await ledger.delta().count == 2)

            await Self.run(
                ledger, name: "sample.test", id: "bad-\(index)", output: output, status: status,
                effect: .verification, verification: verification
            )
            #expect(await ledger.delta().isEmpty, "case \(index)")
        }
    }

    @Test("A verification is located by its working directory, then its path, then the session directory")
    func verificationLocation() async {
        for (arguments, location) in [
            (["workingDirectory": " Packages/A ", "path": "Packages/B"], "Packages/A"),
            (["workingDirectory": "  ", "path": "Packages/B"], "Packages/B"),
            (["file_path": "Packages/C"], "."),
        ] {
            let ledger = Self.ledger()
            await Self.correct(ledger, id: "edit")
            await Self.run(
                ledger, name: "sample.test", id: "test", arguments: arguments, effect: .verification,
                verification: Self.evidence(succeeded: true)
            )
            #expect(await ledger.delta().last?.location == location)
        }

        let outside = Self.ledger()
        await Self.correct(outside, id: "edit")
        await Self.verify(outside, id: "test")
        await Self.run(
            outside, name: "sample.test", id: "outside", arguments: ["workingDirectory": "/"],
            effect: .verification, verification: Self.evidence(succeeded: true)
        )
        #expect(await outside.delta().isEmpty)
    }

    // MARK: - Events

    private static let report = """
        command: sample test --filter CacheTests
        status: passed (exit 0)
        """

    private static func evidence(
        succeeded: Bool,
        invocation: String = "sample test --filter CacheTests",
        summary: String? = nil
    ) -> FeatureInvocationVerification {
        FeatureInvocationVerification(
            invocation: invocation,
            succeeded: succeeded,
            summary: summary ?? "sample test: \(succeeded ? "passed" : "failed")"
        )
    }

    private static func ledger(prompt: String = "Fix the cache.") -> MemoryLearningLedger {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryLearningLedgerTests-\(UUID().uuidString)", isDirectory: true)
        return MemoryLearningLedger(workspace: workspace, prompt: prompt)
    }

    private static func call(
        name: String,
        id: String,
        arguments: [String: Any] = [:],
        effect: ToolHostEffect? = nil
    ) -> DirectAgentToolCall {
        DirectAgentToolCall(
            id: id, name: name, argumentsObject: arguments, argumentsJSON: "{}",
            hostContract: effect.map { ToolHostContract(effect: $0) }
        )
    }

    private static func run(
        _ ledger: MemoryLearningLedger,
        name: String,
        id: String,
        arguments: [String: Any] = [:],
        output: String = "done",
        status: DirectAgentToolResult.Status = .completed,
        effect: ToolHostEffect? = nil,
        verification: FeatureInvocationVerification? = nil
    ) async {
        let call = call(name: name, id: id, arguments: arguments, effect: effect)
        await ledger.record(.toolCallStarted(call))
        await ledger.record(.toolCallCompleted(call, DirectAgentToolResult(
            output: output, summary: name, status: status, verification: verification
        )))
    }

    private static func correct(_ ledger: MemoryLearningLedger, id: String) async {
        await run(ledger, name: "local.edit", id: id, arguments: ["path": "Sources/Cache.swift", "old": "a", "new": "b"])
    }

    private static func verify(_ ledger: MemoryLearningLedger, id: String) async {
        await run(
            ledger,
            name: "sample.test",
            id: id,
            output: report,
            effect: .verification,
            verification: evidence(succeeded: true)
        )
    }
}
