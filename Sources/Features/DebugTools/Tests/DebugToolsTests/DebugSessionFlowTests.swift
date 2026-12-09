import Foundation
import Testing
import ToolCore
@testable import DebugTools

/// Whole tool flows against the in-process fake adapter.
@Suite
struct DebugSessionFlowTests {
    private func start(
        _ launcher: FakeLauncher,
        _ arguments: String = #"{"program":"prog","breakpoints":[{"file":"main.c","line":7}]}"#,
        runtime: DebugRuntime? = nil
    ) async throws -> (DebugRuntime, String) {
        let runtime = runtime ?? Fixture.runtime(launcher)
        return (runtime, try await DebugStartTool().execute(Fixture.args(arguments), runtime: runtime))
    }

    @Test
    func startSetsBreakpointsBeforeConfigurationDoneAndReportsTheFirstStop() async throws {
        let launcher = FakeLauncher()
        let (_, output) = try await start(
            launcher,
            #"{"program":"prog","args":["-v"],"env":{"K":"V"},"breakpoints":[{"file":"main.c","line":7,"condition":"a > 0"},{"function":"compute"}],"exceptionFilters":["swift_throw"],"includeLocals":true}"#
        )
        let commands = launcher.last.commands
        #expect(Array(commands.prefix(6)) == [
            "initialize", "launch", "setBreakpoints", "setFunctionBreakpoints", "setExceptionBreakpoints", "configurationDone"
        ])
        let launch = try #require(launcher.last.arguments(of: "launch").first)
        #expect(launch["program"] == .string("/work/prog"))
        #expect(launch["cwd"] == .string("/work"))
        #expect(launch["args"] == .array([.string("-v")]))
        #expect(launch["env"] == .array([.string("K=V")]))
        let breakpoints = try #require(launcher.last.arguments(of: "setBreakpoints").first)
        #expect(breakpoints["source"]?["path"] == .string("/work/main.c"))
        #expect(breakpoints["breakpoints"]?.arrayValue?.first?["condition"] == .string("a > 0"))

        #expect(output.contains("Started debug session s1 (lldb-dap, launch /work/prog). Adapter: /Xcode/usr/bin/lldb-dap — LLVM version 21.0.0."))
        #expect(output.contains("/work/main.c:7 verified (id 1) condition: a > 0"))
        #expect(output.contains("compute unverified (id 100) — pending"))
        #expect(output.contains("Exception filters enabled: swift_throw"))
        #expect(output.contains("Session s1 stopped: breakpoint — breakpoint 1.1 [thread 1]"))
        #expect(output.contains("  #0 compute  /src/main.c:7\n  #1 main  /src/main.c:15\n  #2 start  <no source>"))
        #expect(output.contains("Locals of #0:\n  a: int = 1\n  p: Point = {...} [ref 20]"))
        #expect(output.contains("Program output since the last report:\n[stdout]\nstart"))
    }

    @Test
    func worksWithAdaptersThatSendInitializedOnlyAfterLaunch() async throws {
        let launcher = FakeLauncher(.init(initializedAfterLaunch: true))
        let (_, output) = try await start(launcher)
        #expect(Array(launcher.last.commands.prefix(4)) == ["initialize", "launch", "setBreakpoints", "configurationDone"])
        #expect(output.contains("Session s1 stopped: breakpoint"))
    }

    @Test
    func continueStepAndExitReportCompactStates() async throws {
        let launcher = FakeLauncher()
        let (runtime, _) = try await start(launcher)
        let stopped = try await DebugContinueTool().execute(Fixture.args(#"{"frames":1}"#), runtime: runtime)
        #expect(stopped == "Session s1 stopped: breakpoint — breakpoint 1.1 [thread 1]\n  #0 compute  /src/main.c:7\n  … 2 more frames (debug.stack)")

        let stepped = try await DebugStepTool().execute(Fixture.args(#"{"kind":"into","frames":0}"#), runtime: runtime)
        #expect(stepped == "Session s1 stopped: step [thread 1]")
        _ = try await DebugStepTool().execute(Fixture.args(#"{"kind":"out"}"#), runtime: runtime)
        _ = try await DebugStepTool().execute(DebugArgs(), runtime: runtime)
        #expect(launcher.last.commands.filter { ["stepIn", "stepOut", "next"].contains($0) } == ["stepIn", "stepOut", "next"])
        #expect(launcher.last.arguments(of: "next").first?["threadId"] == .int(1))

        let ended = try await DebugContinueTool().execute(DebugArgs(), runtime: runtime)
        #expect(ended.hasPrefix("Session s1 ended: exit code 3."))
        #expect(ended.contains("Program output since the last report:\n[stdout]\ntotal=14"))

        // The ended session closed its adapter but keeps its output.
        #expect(await eventually { launcher.last.isClosed })
        #expect(launcher.last.commands.last == "disconnect")
        let output = try await DebugOutputTool().execute(Fixture.args(#"{"offset":0}"#), runtime: runtime)
        #expect(output == "[stdout]\nstart\ntotal=14\n[next offset 15; end of output]")
        let sessions = try await DebugSessionsTool().execute(DebugArgs(), runtime: runtime)
        #expect(sessions.hasPrefix("- s1: ended (exit code 3), closed — lldb-dap, launch /work/prog"))
        let again = await errorMessage { try await DebugContinueTool().execute(DebugArgs(), runtime: runtime) }
        #expect(again == "Session s1 has ended; continue is not possible.")
        let closed = try await DebugStopTool().execute(DebugArgs(), runtime: runtime)
        #expect(closed == "Stopped debug session s1 (lldb-dap, launch /work/prog). The program had already ended with exit code 3.")
    }

    @Test
    func aStepGranularityNeedsTheCapability() async throws {
        let launcher = FakeLauncher()
        let (runtime, _) = try await start(launcher)
        let message = await errorMessage {
            try await DebugStepTool().execute(Fixture.args(#"{"granularity":"instruction"}"#), runtime: runtime)
        }
        #expect(message == "The lldb-dap adapter does not support step granularity.")
        #expect(!launcher.last.commands.contains("next"))
    }

    @Test
    func waitingTimesOutWithoutErrorAndReportsARunningSession() async throws {
        let launcher = FakeLauncher(.init(stopAfterConfiguration: false, continueScript: [.run]))
        let (runtime, started) = try await start(launcher, #"{"program":"prog","timeoutSeconds":0.1}"#)
        #expect(started.contains("Session s1 is running. No stop or exit within 0.1 s; call debug.wait"))

        let begin = Date()
        let waited = try await DebugWaitTool().execute(Fixture.args(#"{"timeoutSeconds":0.2}"#), runtime: runtime)
        #expect(waited.hasPrefix("Session s1 is running. No stop or exit within 0.2 s"))
        #expect(Date().timeIntervalSince(begin) < 3)

        // An event during the wait ends it at once.
        let adapter = launcher.last
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            adapter.emitStopped(reason: "exception", description: "EXC_BAD_ACCESS")
        }
        let stopped = try await DebugWaitTool().execute(Fixture.args(#"{"timeoutSeconds":20,"frames":0}"#), runtime: runtime)
        #expect(stopped == "Session s1 stopped: exception — EXC_BAD_ACCESS [thread 1]")
        // Already stopped: returns immediately.
        #expect(try await DebugWaitTool().execute(Fixture.args(#"{"frames":0}"#), runtime: runtime) == stopped)
    }

    @Test
    func continueWithoutWaitingThenPause() async throws {
        let launcher = FakeLauncher(.init(continueScript: [.run]))
        let (runtime, _) = try await start(launcher)
        let running = try await DebugContinueTool().execute(Fixture.args(#"{"wait":false}"#), runtime: runtime)
        #expect(running == "Session s1 is running.")
        let inspect = await errorMessage { try await DebugStackTool().execute(DebugArgs(), runtime: runtime) }
        #expect(inspect?.contains("is running; reading the stack needs a stopped program") == true)
        let paused = try await DebugPauseTool().execute(Fixture.args(#"{"frames":0}"#), runtime: runtime)
        #expect(paused == "Session s1 stopped: pause [thread 1]")
        // The thread comes from the earlier stop: adapters such as gdb refuse `threads` while running.
        #expect(launcher.last.arguments(of: "pause").first?["threadId"] == .int(1))
        #expect(!launcher.last.commands.contains("threads"))
        let twice = await errorMessage { try await DebugPauseTool().execute(DebugArgs(), runtime: runtime) }
        #expect(twice == "Session s1 is already stopped.")
    }

    @Test
    func threadsStackVariablesEvaluateAndSetVariable() async throws {
        let launcher = FakeLauncher()
        let (runtime, _) = try await start(launcher)
        #expect(try await DebugThreadsTool().execute(DebugArgs(), runtime: runtime)
            == "- thread 1: main  ← stopped here\n- thread 2: worker")
        #expect(try await DebugStackTool().execute(Fixture.args(#"{"startFrame":1,"levels":1}"#), runtime: runtime)
            == "#1 main  /src/main.c:15  [frameId 1001]\n… 1 more frames (startFrame=2)")

        let variables = try await DebugVariablesTool().execute(Fixture.args(#"{"depth":1}"#), runtime: runtime)
        #expect(variables == """
        Locals:
          a: int = 1
          p: Point = {...} [ref 20]
            x: int = 1
            y: int = 2
        Registers: [ref 11] (expensive; pass scope="Registers" to read it)
        """)
        #expect(try await DebugVariablesTool().execute(Fixture.args(#"{"variablesReference":20}"#), runtime: runtime)
            == "x: int = 1\ny: int = 2")
        let limited = try await DebugVariablesTool().execute(Fixture.args(#"{"variablesReference":30,"limit":3}"#), runtime: runtime)
        #expect(limited == "[0] = 0\n[1] = 1\n[2] = 2\n… 497 more (raise limit, or expand with variablesReference)")
        let capped = try await DebugVariablesTool().execute(Fixture.args(#"{"variablesReference":30,"limit":100000}"#), runtime: runtime)
        #expect(capped.split(separator: "\n").count == 201)

        // A child the adapter cannot expand is reported inline; the rest is still listed.
        let partial = try await DebugVariablesTool().execute(Fixture.args(#"{"variablesReference":40,"depth":2}"#), runtime: runtime)
        #expect(partial == """
        ptr: void * = 0x0 [ref 41]
          (cannot expand: Attempt to dereference a generic pointer.)
        p: Point = {...} [ref 20]
          x: int = 1
          y: int = 2
        """)
        let direct = await errorMessage { try await DebugVariablesTool().execute(Fixture.args(#"{"variablesReference":41}"#), runtime: runtime) }
        #expect(direct == "Debug adapter rejected variables: Attempt to dereference a generic pointer.")

        #expect(try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"a + 41"}"#), runtime: runtime) == "42\ntype: int")
        let evaluate = try #require(launcher.last.arguments(of: "evaluate").last)
        #expect(evaluate["context"] == .string("watch"))
        #expect(evaluate["frameId"] == .int(1000))
        _ = try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"bt","context":"repl","frame":1}"#), runtime: runtime)
        #expect(launcher.last.arguments(of: "evaluate").last?["context"] == .string("repl"))
        let failure = await errorMessage { try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"fail"}"#), runtime: runtime) }
        #expect(failure == "Debug adapter rejected evaluate: use of undeclared identifier 'fail'")
        let hover = await errorMessage {
            try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"a","context":"hover"}"#), runtime: runtime)
        }
        #expect(hover == "The lldb-dap adapter does not support the hover context.")

        #expect(try await DebugSetVariableTool().execute(Fixture.args(#"{"name":"a","value":7}"#), runtime: runtime) == "Set a: int = 7")
        let set = try #require(launcher.last.arguments(of: "setVariable").last)
        #expect(set["variablesReference"] == .int(10))
        #expect(set["value"] == .string("7"))
        let unknown = await errorMessage { try await DebugSetVariableTool().execute(Fixture.args(#"{"name":"zz","value":"1"}"#), runtime: runtime) }
        #expect(unknown?.contains("no variable named 'zz' in the frame's scopes (Locals)") == true)
        // A field of a structured value is set through its reference.
        _ = try await DebugSetVariableTool().execute(Fixture.args(#"{"name":"x","value":"9","variablesReference":20}"#), runtime: runtime)
        #expect(launcher.last.arguments(of: "setVariable").last?["variablesReference"] == .int(20))
    }

    @Test
    func capabilitiesFromInitializeAreRespected() async throws {
        let launcher = FakeLauncher(.init(capabilities: ["supportsConfigurationDoneRequest": .bool(false)]))
        let (runtime, _) = try await start(launcher, #"{"program":"prog","timeoutSeconds":0}"#)
        #expect(!launcher.last.commands.contains("configurationDone"))

        launcher.last.emitStopped(reason: "entry")
        _ = try await DebugWaitTool().execute(DebugArgs(), runtime: runtime)
        let set = await errorMessage { try await DebugSetVariableTool().execute(Fixture.args(#"{"name":"a","value":"1","variablesReference":10}"#), runtime: runtime) }
        #expect(set == "The lldb-dap adapter does not support setVariable.")
        for (arguments, what) in [
            (#"{"action":"set","file":"main.c","line":3,"condition":"x"}"#, "conditional breakpoints"),
            (#"{"action":"set","file":"main.c","line":3,"hitCondition":"2"}"#, "hit-count breakpoints"),
            (#"{"action":"set","file":"main.c","line":3,"logMessage":"hi"}"#, "logpoints"),
            (#"{"action":"set","function":"main"}"#, "function breakpoints")
        ] {
            let message = await errorMessage { try await DebugBreakpointsTool().execute(Fixture.args(arguments), runtime: runtime) }
            #expect(message == "The lldb-dap adapter does not support \(what).")
        }
        let filters = await errorMessage {
            try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"set","exceptionFilters":["cpp_throw"]}"#), runtime: runtime)
        }
        #expect(filters?.contains("unknown exception filters cpp_throw. The adapter declares: none.") == true)
        #expect(!launcher.last.commands.contains("setBreakpoints"))
        // Without supportTerminateDebuggee the flag is not sent.
        _ = try await DebugStopTool().execute(DebugArgs(), runtime: runtime)
        #expect(launcher.last.arguments(of: "disconnect").first == .object([:]))
    }

    @Test
    func breakpointsSetListAndClear() async throws {
        let launcher = FakeLauncher(.init(shiftBreakpointLines: 1))
        let (runtime, _) = try await start(launcher, #"{"program":"prog"}"#)
        let set = try await DebugBreakpointsTool().execute(
            Fixture.args(#"{"action":"set","breakpoints":[{"file":"/src/a.c","line":10},{"file":"/src/a.c","line":20,"logMessage":"x={x}"},{"function":"compute","hitCondition":"3"}],"exceptionFilters":["cpp_throw"]}"#),
            runtime: runtime
        )
        #expect(set.contains("/src/a.c:10 → actual line 11 verified (id 1)"))
        #expect(set.contains("/src/a.c:20 → actual line 21 verified (id 2) logMessage: x={x}"))
        #expect(set.contains("Function breakpoints:\n  compute unverified (id 100) — pending"))
        #expect(set.contains("Exception filters enabled: cpp_throw"))
        #expect(set.contains("Exception filters the adapter declares: cpp_throw (C++ Throw), swift_throw (Swift Throw)"))

        // A breakpoint event updates the stored state.
        launcher.last.emit(event: "breakpoint", body: Fixture.json(#"{"reason":"changed","breakpoint":{"id":100,"verified":true}}"#))
        #expect(await eventually {
            (try? await DebugBreakpointsTool().execute(DebugArgs(), runtime: runtime))?.contains("compute verified (id 100)") == true
        })

        // Shorthand adds to the same file: the adapter receives the full list.
        _ = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"set","file":"/src/a.c","line":"15"}"#), runtime: runtime)
        let lines = launcher.last.arguments(of: "setBreakpoints").last?["breakpoints"]?.arrayValue?.compactMap { $0["line"]?.intValue }
        #expect(lines == [10, 15, 20])

        let cleared = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear","file":"/src/a.c","line":15}"#), runtime: runtime)
        #expect(!cleared.contains("/src/a.c:15"))
        #expect(cleared.contains("/src/a.c:10"))
        let all = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear","all":true}"#), runtime: runtime)
        #expect(all.hasPrefix("No breakpoints are set in session s1."))
        #expect(launcher.last.arguments(of: "setBreakpoints").last?["breakpoints"] == .array([]))
        #expect(launcher.last.arguments(of: "setFunctionBreakpoints").last?["breakpoints"] == .array([]))
        #expect(launcher.last.arguments(of: "setExceptionBreakpoints").last?["filters"] == .array([]))

        let invalid = await errorMessage { try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear"}"#), runtime: runtime) }
        #expect(invalid?.contains("action=clear needs") == true)
        let noLine = await errorMessage { try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"set","file":"a.c"}"#), runtime: runtime) }
        #expect(noLine?.contains("needs a positive line") == true)
    }

    @Test
    func aRejectedLaunchReportsTheAdapterMessageAndLeavesNoSession() async {
        let launcher = FakeLauncher(.init(launchError: "'/work/prog' is not a valid executable"))
        let runtime = Fixture.runtime(launcher)
        let message = await errorMessage { try await DebugStartTool().execute(Fixture.args(#"{"program":"prog"}"#), runtime: runtime) }
        // Adapter output captured before the failure may follow the message.
        #expect(message?.hasPrefix("Debug adapter rejected launch: '/work/prog' is not a valid executable") == true, "\(message ?? "")")
        #expect(await runtime.manager.all().isEmpty)
        #expect(launcher.last.isClosed)
    }

    @Test
    func aMissingProgramOrAdapterIsReportedBeforeAnythingStarts() async {
        let launcher = FakeLauncher()
        let missing = await errorMessage {
            try await DebugStartTool().execute(Fixture.args(#"{"program":"nope"}"#), runtime: Fixture.runtime(launcher))
        }
        #expect(missing?.contains("Unable to choose a debug adapter for /work/nope") == true)
        let explicit = await errorMessage {
            try await DebugStartTool().execute(Fixture.args(#"{"program":"nope","adapter":"lldb-dap"}"#), runtime: Fixture.runtime(launcher))
        }
        #expect(explicit?.contains("program not found: /work/nope") == true)
        #expect(explicit?.contains("clang -g") == true)
        let unavailable = await errorMessage {
            try await DebugStartTool().execute(Fixture.args(#"{"program":"prog","adapter":"gdb"}"#), runtime: Fixture.runtime(launcher))
        }
        #expect(unavailable?.contains("Debug adapter 'gdb' is not available") == true)
        #expect(unavailable?.contains("Nothing was installed") == true)
        #expect(launcher.adapters.isEmpty)
    }

    @Test
    func theAdapterDyingEndsTheSession() async throws {
        let launcher = FakeLauncher(.init(continueScript: [.run]))
        let (runtime, _) = try await start(launcher)
        _ = try await DebugContinueTool().execute(Fixture.args(#"{"wait":false}"#), runtime: runtime)
        launcher.last.close()
        let ended = try await DebugWaitTool().execute(DebugArgs(), runtime: runtime)
        #expect(ended.hasPrefix("Session s1 ended: exit code unknown. (the adapter closed the connection)"))
    }

    @Test
    func outputIsBoundedAndPaged() async throws {
        let launcher = FakeLauncher()
        let (runtime, _) = try await start(launcher, #"{"program":"prog"}"#)
        let adapter = launcher.last
        for index in 0 ..< 400 {
            adapter.emit(event: "output", body: .object(["category": .string(index % 2 == 0 ? "stdout" : "stderr"), "output": .string("line \(index)\n")]))
        }
        adapter.emit(event: "output", body: .object(["category": .string("telemetry"), "output": .string("ignored")]))
        adapter.emit(event: "output", body: .object(["output": .string("console text\n")]))
        #expect(await eventually {
            (try? await DebugOutputTool().execute(Fixture.args(#"{"offset":0,"category":"console"}"#), runtime: runtime))?.contains("console text") == true
        })
        let page = try await DebugOutputTool().execute(Fixture.args(#"{"offset":0,"maxLines":3,"category":"stderr"}"#), runtime: runtime)
        #expect(page.hasPrefix("[stderr]\nline 1\nline 3\nline 5\n[next offset "))
        #expect(page.contains("more bytes buffered]"))
        // The byte budget has a floor of 256.
        let small = try await DebugOutputTool().execute(Fixture.args(#"{"offset":0,"maxBytes":1,"category":"stdout"}"#), runtime: runtime)
        #expect(small.utf8.count < 256 + 80)
        let everything = try await DebugOutputTool().execute(Fixture.args(#"{"offset":0,"maxBytes":10000000,"maxLines":100000}"#), runtime: runtime)
        #expect(everything.utf8.count <= DebugLimits.maximumOutputBytes + 20_000)
        #expect(!everything.contains("ignored"))
        // Without an offset the read continues where the last report ended.
        _ = try await DebugOutputTool().execute(Fixture.args(#"{"maxBytes":24000,"maxLines":2000}"#), runtime: runtime)
        #expect(try await DebugOutputTool().execute(DebugArgs(), runtime: runtime).hasPrefix("(no new output)"))
    }
}

@Suite
struct DebugSessionLifecycleTests {
    private let launch = #"{"program":"prog","timeoutSeconds":0}"#

    @Test
    func concurrentSessionsAreLimited() async throws {
        let launcher = FakeLauncher(.init(stopAfterConfiguration: false))
        let runtime = Fixture.runtime(launcher, maximumSessions: 2)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        let third = await errorMessage { try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime) }
        #expect(third == "Too many debug sessions: the limit is 2. Close one with debug.stop (see debug.sessions).")
        #expect(launcher.adapters.count == 2)
        #expect(DebugLimits.maximumSessions == 4)

        let ambiguous = await errorMessage { try await DebugThreadsTool().execute(DebugArgs(), runtime: runtime) }
        #expect(ambiguous == "Several debug sessions exist (s1, s2); pass sessionId.")
        let unknown = await errorMessage { try await DebugThreadsTool().execute(Fixture.args(#"{"sessionId":"s9"}"#), runtime: runtime) }
        #expect(unknown == "No debug session 's9'. Known sessions: s1, s2.")

        // Stopping one frees a slot.
        let stopped = try await DebugStopTool().execute(Fixture.args(#"{"sessionId":"s1"}"#), runtime: runtime)
        // The program was still running: no exit code is claimed for a forced termination.
        #expect(stopped == "Stopped debug session s1 (lldb-dap, launch /work/prog).")
        #expect(launcher.adapters[0].arguments(of: "disconnect").first?["terminateDebuggee"] == .bool(true))
        #expect(launcher.adapters[0].isClosed)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        #expect(try await DebugSessionsTool().execute(DebugArgs(), runtime: runtime).split(separator: "\n").map { $0.prefix(13) }
            == ["- s2: running", "- s3: running"])
    }

    @Test
    func stopCanLeaveALaunchedProgramRunningAndStopEverything() async throws {
        let launcher = FakeLauncher(.init(stopAfterConfiguration: false))
        let runtime = Fixture.runtime(launcher)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        _ = try await DebugStopTool().execute(Fixture.args(#"{"sessionId":"s1","terminateDebuggee":false}"#), runtime: runtime)
        #expect(launcher.adapters[0].arguments(of: "disconnect").first?["terminateDebuggee"] == .bool(false))
        let all = try await DebugStopTool().execute(Fixture.args(#"{"all":true}"#), runtime: runtime)
        #expect(all.hasPrefix("Stopped debug session s2"))
        #expect(try await DebugSessionsTool().execute(DebugArgs(), runtime: runtime) == "There are no debug sessions. Start one with debug.start.")
        #expect(try await DebugStopTool().execute(Fixture.args(#"{"all":true}"#), runtime: runtime) == "There are no debug sessions.")
    }

    @Test
    func idleSessionsAreClosedAfterTheTimeout() async throws {
        let launcher = FakeLauncher(.init(stopAfterConfiguration: false))
        let runtime = Fixture.runtime(launcher, idleTimeout: 1800)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        #expect(DebugLimits.idleTimeoutSeconds == 1800)
        #expect(await runtime.manager.reapIdle(now: Date().addingTimeInterval(1700)).isEmpty)

        // Using s2 resets its idle clock: one second later only s1 is past the timeout.
        try await Task.sleep(for: .seconds(1))
        _ = try await DebugSessionsTool().execute(DebugArgs(), runtime: runtime)
        _ = try await runtime.manager.session("s2")
        #expect(await runtime.manager.reapIdle(now: Date().addingTimeInterval(1799.5)) == ["s1"])
        #expect(launcher.adapters[0].isClosed)
        #expect(launcher.adapters[0].commands.last == "disconnect")
        #expect(!launcher.adapters[1].isClosed)
        #expect(await runtime.manager.all().map(\.id) == ["s2"])
    }

    @Test
    func theBackgroundReaperClosesIdleSessions() async throws {
        let launcher = FakeLauncher(.init(stopAfterConfiguration: false))
        let runtime = Fixture.runtime(launcher, idleTimeout: 0.3)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        #expect(await eventually(timeout: 10) { await runtime.manager.all().isEmpty })
        #expect(launcher.last.isClosed)
    }

    @Test
    func shutdownClosesEverySessionAndRefusesNewOnes() async throws {
        let launcher = FakeLauncher(.init(stopAfterConfiguration: false))
        let runtime = Fixture.runtime(launcher)
        for _ in 0 ..< 3 { _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime) }
        await runtime.manager.shutdown()
        #expect(launcher.adapters.count == 3)
        for adapter in launcher.adapters {
            #expect(adapter.isClosed)
            #expect(adapter.arguments(of: "disconnect").first?["terminateDebuggee"] == .bool(true))
        }
        #expect(await runtime.manager.all().isEmpty)
        let after = await errorMessage { try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime) }
        #expect(after == "The debug feature is shutting down.")
    }

    @Test
    func closingIsIdempotentAndWakesWaiters() async throws {
        let launcher = FakeLauncher(.init(stopAfterConfiguration: false))
        let runtime = Fixture.runtime(launcher)
        _ = try await DebugStartTool().execute(Fixture.args(launch), runtime: runtime)
        let session = try await runtime.manager.session("s1")
        async let waited = session.waitForStopOrEnd(after: await session.version, timeout: 20)
        try await Task.sleep(for: .milliseconds(50))
        await session.close(terminateDebuggee: nil)
        await session.close(terminateDebuggee: nil)
        #expect(await waited)
        #expect(launcher.last.commands.filter { $0 == "disconnect" }.count == 1)
        #expect(await session.status == .ended(exitCode: nil))
    }
}
