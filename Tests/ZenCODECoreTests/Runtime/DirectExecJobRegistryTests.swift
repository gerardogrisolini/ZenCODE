//
//  DirectExecJobRegistryTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The background jobs of a session as its observers see them: whose they are,
//  what they report, and how they are stopped apart from the others.
//

#if os(macOS) || os(Linux)
import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

@Suite(.startsASandbox)
struct DirectExecJobRegistryTests {
    /// Runs until the test creates the file `<name>`, in its directory.
    private static func waiting(for name: String) -> String {
        "while [ ! -e \(name) ]; do sleep 0.02; done"
    }

    // MARK: - Whose a job is

    @Test
    func aJobBelongsToTheRootSessionWhicheverAgentStartsIt() async throws {
        try await Fixture.run { fixture in
            let root = fixture.executor()
            let agent = fixture.executor(agentID: "agent_1", rootSessionID: "root")
            let rootOutput = try await fixture.start("sleep 30", id: "call_1", sessionID: "root", on: root)
            let agentOutput = try await fixture.start("sleep 31", id: "call_2", sessionID: "agent_1_session", on: agent)
            _ = try await fixture.start("sleep 32", id: "call_3", sessionID: "other", on: root)

            let jobs = fixture.registry.runningJobs(ofRootSession: "root")
            #expect(jobs.map(\.command) == ["sleep 30", "sleep 31"])
            #expect(jobs.map(\.id) == [rootOutput.execJobRecordID, agentOutput.execJobRecordID])
            #expect(jobs.map(\.rootToolCallID) == ["call_1", nil])
            #expect(jobs.map(\.agentID) == [nil, "agent_1"])
            #expect(jobs.allSatisfy { $0.workingDirectory == fixture.workspace.path && $0.exit == nil })
            // The ids of the model count per agent: they name two jobs here.
            #expect(jobs.map(\.jobID) == ["job-1", "job-1"])
            #expect(fixture.registry.runningJobs(ofRootSession: "agent_1_session").isEmpty)
            #expect(fixture.registry.runningJobs(ofRootSession: "other").count == 1)
        }
    }

    @Test
    func onlyABackgroundCallNamesAJob() async throws {
        try await Fixture.run { fixture in
            let executor = fixture.executor()
            let output = try await fixture.start("true", inBackground: false, sessionID: "root", on: executor)
            #expect(output.execJobRecordID == nil)
            #expect(try await fixture.start("sleep 30", sessionID: "root", on: executor).execJobRecordID != nil)
        }
    }

    /// Every step of a call that changes its result keeps the job.
    @Test
    func aCopyOfAResultKeepsTheJob() {
        let result = DirectAgentToolResult(output: "", summary: "", execJobRecordID: "job")
        #expect(result.replacing(modelOutput: "x").withElapsed(.seconds(1)).execJobRecordID == "job")
        #expect(result.withExecJobRecordID(nil).execJobRecordID == nil)
        #expect(DirectAgentToolResult(output: "", summary: "").execJobRecordID == nil)
    }

    // MARK: - What it reports

    @Test
    func anObserverSeesTheStartTheOutputAndTheExitCode() async throws {
        try await Fixture.run { fixture in
            let runtime = DirectExecJobRuntime(registry: fixture.registry)
            let observation = fixture.registry.observeJobs(ofRootSession: "root")
            try await fixture.launch(
                "printf 'a\\377\\000b'; \(Self.waiting(for: "go")); printf 'end'; exit 3", on: runtime
            )
            let job = try #require(await observation.firstJob())
            #expect(await observation.wait { job.output(from: 0, maximumBytes: 100).data.count == 4 })
            #expect(job.exit == nil)
            #expect(job.output(from: 0, maximumBytes: 100).data == Data([0x61, 0xFF, 0x00, 0x62]))

            try fixture.create("go")
            #expect(await observation.wait { job.exit != nil })
            #expect(job.exit == .exited(code: 3))
            #expect(job.exit?.signalName == nil)
            // Whole as soon as the end is known.
            #expect(job.output(from: 4, maximumBytes: 100).data == Data("end".utf8))
            #expect(observation.takeNewJobs().isEmpty)
            #expect(fixture.registry.runningJobs(ofRootSession: "root").isEmpty)
        }
    }

    @Test
    func aJobThatEndedBeforeTheObserverLookedIsReportedOnce() async throws {
        try await Fixture.run { fixture in
            let runtime = DirectExecJobRuntime(registry: fixture.registry)
            let observation = fixture.registry.observeJobs(ofRootSession: "root")
            try await fixture.launch("printf quick", on: runtime)
            #expect(await observation.wait { fixture.registry.runningJobs(ofRootSession: "root").isEmpty })

            let jobs = observation.takeNewJobs()
            #expect(jobs.map(\.exit) == [.exited(code: 0)])
            #expect(jobs.first?.output(from: 0, maximumBytes: 100).data == Data("quick".utf8))
            #expect(observation.takeNewJobs().isEmpty)
        }
    }

    @Test
    func anObserverThatComesLaterFindsTheJobsThatRun() async throws {
        try await Fixture.run { fixture in
            let runtime = DirectExecJobRuntime(registry: fixture.registry)
            try await fixture.launch("sleep 30", on: runtime)
            let observation = fixture.registry.observeJobs(ofRootSession: "root")
            #expect(await observation.firstJob()?.command == "sleep 30")
        }
    }

    /// Nobody looks at them: a session of the terminal keeps nothing here.
    @Test
    func aJobNobodyObservesIsForgottenWhenItEnds() async throws {
        try await Fixture.run { fixture in
            weak var record: DirectExecJobRecord?
            weak var endedRuntime: DirectExecJobRuntime?
            do {
                let runtime = DirectExecJobRuntime(registry: fixture.registry)
                endedRuntime = runtime
                try await fixture.launch(Self.waiting(for: "go"), on: runtime)
                record = fixture.registry.runningJobs(ofRootSession: "root").first
                #expect(record != nil)
            }
            // The runtime is still there for the job that runs: its end counts.
            #expect(endedRuntime != nil)
            try fixture.create("go")
            while record != nil || endedRuntime != nil {
                try Task.checkCancellation()
                await Task.yield()
            }
        }
    }

    // MARK: - How it is stopped

    @Test
    func aStopEndsTheJobsOfOneSessionOnly() async throws {
        try await Fixture.run { fixture in
            let runtime = DirectExecJobRuntime(registry: fixture.registry)
            let agentRuntime = DirectExecJobRuntime(registry: fixture.registry)
            try await fixture.launch("sleep 30", on: runtime)
            try await fixture.launch("sleep 31", on: agentRuntime)
            try await fixture.launch("sleep 32", rootSessionID: "other", on: runtime)
            let jobs = fixture.registry.runningJobs(ofRootSession: "root")
            let other = try #require(fixture.registry.runningJobs(ofRootSession: "other").first)

            await fixture.registry.stopJobs(ofRootSession: "root", reason: "session closed")
            #expect(jobs.map(\.exit) == [.signaled(SIGTERM), .signaled(SIGTERM)])
            #expect(jobs.first?.exit?.signalName == "SIGTERM")
            #expect(other.exit == nil)
            #expect(await runtime.list().contains("job-1: killed"))
            #expect(try await runtime.poll(jobID: "job-1", offset: 0).contains("session closed"))
            #expect(await runtime.list().contains("job-2: running"))
        }
    }

    /// Its caller is cancelled too: that shortens nothing and spares nothing.
    @Test
    func aStopKillsAJobThatIgnoresTheFirstSignal() async throws {
        try await Fixture.run { fixture in
            let runtime = DirectExecJobRuntime(registry: fixture.registry, terminationGracePeriod: .milliseconds(100))
            let observation = fixture.registry.observeJobs(ofRootSession: "root")
            try await fixture.launch("trap '' TERM; printf ready; while :; do sleep 0.05; done", on: runtime)
            let job = try #require(await observation.firstJob())
            #expect(await observation.wait { !job.output(from: 0, maximumBytes: 10).data.isEmpty })

            let stop = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                await fixture.registry.stopJobs(ofRootSession: "root", reason: "session closed")
            }
            await stop.value
            #expect(job.exit == .signaled(SIGKILL))
        }
    }

    /// What happens when the model or the agent changes, and when a sub-agent
    /// closes: the executor goes, and its jobs with it.
    @Test
    func theShutdownOfTheExecutorEndsItsJobs() async throws {
        try await Fixture.run { fixture in
            let executor = fixture.executor()
            let observation = fixture.registry.observeJobs(ofRootSession: "root")
            _ = try await fixture.start("sleep 30", sessionID: "root", on: executor)
            let job = try #require(await observation.firstJob())
            await executor.shutdown()
            #expect(job.exit == .signaled(SIGTERM))
            #expect(fixture.registry.runningJobs(ofRootSession: "root").isEmpty)
        }
    }

    // MARK: - The output

    /// An output over the limit loses its beginning, never its end nor the
    /// lines above it: the exit code, and the offset of the next poll.
    @Test
    func aLongCommandOutputKeepsItsEndAndItsHeader() async throws {
        try await Fixture.run { fixture in
            let executor = fixture.executor()
            let command = await executor.renderProcessResult(.init(
                status: 1, stdout: "first" + String(repeating: "x", count: 60_000), stderr: "last", timedOut: false
            ))
            let runtime = DirectExecJobRuntime(registry: fixture.registry)
            let observation = fixture.registry.observeJobs(ofRootSession: "root")
            try await fixture.launch("printf first; head -c 60000 /dev/zero | tr '\\0' x; printf last", on: runtime)
            let job = try #require(await observation.firstJob())
            #expect(await observation.wait { job.exit != nil })
            let poll = try await runtime.poll(jobID: "job-1", offset: 0)

            for (output, toolName, header) in [
                (command, "local.exec", "exit_code: 1\n... beginning cut"),
                (poll, "exec.job", "[new output; poll again with offset 60009 for later output]\n... beginning cut")
            ] {
                for cut in [
                    await executor.modelOutput(from: output, toolName: toolName),
                    await executor.truncated(output, toolName: toolName)
                ] {
                    #expect(cut.count == 48_000)
                    #expect(cut.contains(header))
                    #expect(cut.contains("last") && !cut.contains("first"))
                }
            }
        }
    }

    @Test
    func theOutputIsReadByOffset() {
        let transcript = DirectExecJobTranscript(maxRetainedBytes: 6)
        let none = ToolOutputSecretMatcher(secrets: [])
        func bytes(from offset: Int, maximumBytes: Int) -> DirectExecJobTranscript.Slice {
            transcript.bytes(from: offset, maximumBytes: maximumBytes, hiding: none, isComplete: false)
        }
        transcript.append(Data("abcd".utf8))
        #expect(bytes(from: 1, maximumBytes: 2).data == Data("bc".utf8))
        #expect(bytes(from: 4, maximumBytes: 2).data.isEmpty)
        transcript.append(Data("efgh".utf8))
        // "ab" was dropped.
        let slice = bytes(from: 1, maximumBytes: 3)
        #expect(slice.offset == 2)
        #expect(slice.data == Data("cde".utf8))
        #expect(slice.nextOffset == 5)
        let tail = transcript.tail(maximumBytes: 3, hiding: none, isComplete: false)
        #expect(tail.offset == 5)
        #expect(tail.data == Data("fgh".utf8))
        #expect(transcript.tail(maximumBytes: 100, hiding: none, isComplete: false).offset == 2)
        #expect(bytes(from: 100, maximumBytes: 1).offset == 8)
    }
}

/// A registry, a directory for the jobs, and the executors that start them.
private struct Fixture {
    let registry = DirectExecJobRegistry()
    let workspace: URL

    static func run(_ body: (Fixture) async throws -> Void) async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("exec-job-registry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let fixture = Fixture(workspace: workspace)
        let result: Result<Void, any Error>
        do {
            result = .success(try await body(fixture))
        } catch {
            result = .failure(error)
        }
        for sessionID in ["root", "other"] {
            await fixture.registry.stopJobs(ofRootSession: sessionID, reason: "test ended")
        }
        try? FileManager.default.removeItem(at: workspace)
        try result.get()
    }

    /// The executor of a backend: the session's own, or a delegated agent's.
    func executor(agentID: String? = nil, rootSessionID: String? = nil) -> DirectToolExecutor {
        DirectToolExecutor(
            authorizationHandler: { _ in true },
            preferredWorkspaceRootURL: workspace,
            sharedChatSenderID: agentID,
            sharedChatRootSessionID: rootSessionID,
            toolCallHistory: nil,
            execJobRegistry: registry,
            sandboxHelperExecutable: SandboxTestSupport.helperExecutable,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    /// Runs `command` as `local.exec` does. Not through `execute`: a background
    /// command run there makes the evidence of every later file change of this
    /// process uncertain, and other tests need it.
    func start(
        _ command: String,
        inBackground: Bool = true,
        id: String = "call",
        sessionID: String,
        on executor: DirectToolExecutor
    ) async throws -> DirectToolExecutionOutput {
        try await executor.localExecOutput(
            sessionID: sessionID,
            toolCall: DirectAgentToolCall(
                id: id,
                name: "local.exec",
                argumentsObject: ["command": command, "background": inBackground],
                argumentsJSON: "{}"
            ),
            workingDirectory: workspace
        )
    }

    func launch(
        _ command: String,
        rootSessionID: String = "root",
        on runtime: DirectExecJobRuntime
    ) async throws {
        _ = try await runtime.launchBackgroundJob(
            command: command,
            shellPath: "/bin/sh",
            workingDirectory: workspace,
            sandbox: FeatureProcessSandbox(
                workspaceRoots: [workspace],
                supportDirectory: AppStorageDirectory.appSupportDirectoryURL(),
                helperExecutable: SandboxTestSupport.helperExecutable
            ),
            environment: nil,
            // Only a safety net: the tests stop every job.
            timeout: 60,
            owner: .init(rootSessionID: rootSessionID, rootToolCallID: nil, agentID: nil)
        )
    }

    func create(_ name: String) throws {
        try Data().write(to: workspace.appendingPathComponent(name))
    }
}

extension DirectExecJobObservation {
    /// The next job that starts.
    fileprivate func firstJob() async -> DirectExecJobRecord? {
        var jobs = takeNewJobs()
        guard jobs.isEmpty else { return jobs.first }
        for await _ in changes {
            jobs = takeNewJobs()
            if !jobs.isEmpty { break }
        }
        return jobs.first
    }

    /// Waits for a change that makes `condition` true; `false` when the test
    /// ran out of time.
    fileprivate func wait(until condition: () -> Bool) async -> Bool {
        if condition() { return true }
        for await _ in changes where condition() { return true }
        return false
    }
}
#endif
