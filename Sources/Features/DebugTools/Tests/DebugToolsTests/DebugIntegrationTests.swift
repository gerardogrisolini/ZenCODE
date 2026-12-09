import Foundation
import Testing
import ToolCore
@testable import DebugTools

/// What the real-debugger tests need from this machine. They are skipped,
/// with the reason in the test trait, when:
/// - neither lldb-dap nor gdb ≥ 14 is installed (nothing is ever installed);
/// - no C compiler (or no swiftc, for the Swift test) is on PATH;
/// - on macOS, lldb-dap is the adapter and Developer mode is disabled
///   (`DevToolsSecurity -status`): debugserver would then block on the
///   interactive "Developer Tools Access" authorization, so the tests would
///   hang until their time limit instead of testing anything.
enum NativeDebugger {
    static let environment = AdapterEnvironment.live(ProcessInfo.processInfo.environment)

    static let adapter: ResolvedAdapter? = {
        AdapterDetector.detect(.lldbDap, environment).resolved ?? AdapterDetector.detect(.gdb, environment).resolved
    }()

    static let cCompiler: String? = ["clang", "cc", "gcc"].lazy.compactMap { environment.which($0) }.first
    static let swiftCompiler: String? = environment.which("swiftc")

    static let developerModeBlocksLLDB: Bool = {
        guard environment.platform == .macOS, adapter?.kind == .lldbDap else { return false }
        return environment.developerMode() != .enabled
    }()

    static var canDebugC: Bool { adapter != nil && cCompiler != nil && !developerModeBlocksLLDB }
    static var canDebugSwift: Bool { adapter?.kind == .lldbDap && swiftCompiler != nil && !developerModeBlocksLLDB }

    static let skipComment: Comment = """
    Skipped: needs lldb-dap or gdb ≥ 14 plus a compiler, and on macOS an enabled Developer mode \
    (sudo DevToolsSecurity -enable); with Developer mode disabled lldb blocks on an authorization window.
    """

    static func compile(_ compiler: String, _ arguments: [String], in directory: URL) throws {
        let result = ProbeRunner.run(
            compiler, arguments, environment: ProcessInfo.processInfo.environment, timeout: 240, workingDirectory: directory.path
        )
        guard let result, result.status == 0 else {
            throw DebugToolsError.invalidState("compilation failed: \(result?.output ?? "the compiler did not finish")")
        }
    }

    static func runtime(in directory: URL) -> DebugRuntime {
        DebugRuntime(
            manager: DebugSessionManager(watchdog: nil),
            adapters: environment,
            isPersistent: true,
            workingDirectory: directory,
            environment: ProcessInfo.processInfo.environment,
            processIDs: { _ in [] }
        )
    }

    static let cSource = """
    #include <stdio.h>
    typedef struct { int x; int y; } Point;
    int compute(int a, int b) {
        int sum = a + b;
        Point p = { a, b };
        sum += p.x * p.y;
        return sum;
    }
    int main(void) {
        setvbuf(stdout, NULL, _IONBF, 0);
        printf("start\\n");
        int total = 0;
        for (int i = 0; i < 3; i++) {
            total += compute(i, i + 1);
        }
        printf("total=%d\\n", total);
        return total == 17 ? 3 : 0;
    }
    """

    static let spinSource = """
    #include <unistd.h>
    volatile int counter = 0;
    int main(void) {
        for (;;) { counter++; usleep(20000); }
        return 0;
    }
    """

    static let swiftSource = """
    func compute(_ a: Int, _ b: Int) -> Int {
        let sum = a + b
        return sum * 2
    }
    var total = 0
    for i in 0..<3 {
        total += compute(i, i + 1)
    }
    print("total=\\(total)")
    """
}

/// Real sessions through lldb-dap (or gdb) on programs built in a UUID
/// temporary directory. Each test owns its manager, directory, and program,
/// so the suite is safe to run in parallel with everything else.
@Suite
struct NativeDebuggerIntegrationTests {
    @Test(.enabled(if: NativeDebugger.canDebugC, NativeDebugger.skipComment), .timeLimit(.minutes(5)))
    func debugsACProgramFromBreakpointToExitCode() async throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try NativeDebugger.cSource.write(to: directory.appendingPathComponent("main.c"), atomically: true, encoding: .utf8)
        try NativeDebugger.compile(try #require(NativeDebugger.cCompiler), ["-g", "-O0", "-o", "prog", "main.c"], in: directory)
        let runtime = NativeDebugger.runtime(in: directory)

        let started = try await DebugStartTool().execute(
            Fixture.args(#"{"program":"prog","breakpoints":[{"file":"main.c","line":7}],"includeLocals":true,"timeoutSeconds":90}"#),
            runtime: runtime
        )
        #expect(started.contains("Session s1 stopped: breakpoint"), "\(started)")
        #expect(started.contains("main.c:7"))
        #expect(started.contains("verified"))
        #expect(started.contains("#0 compute"))
        let session = try await runtime.manager.session("s1")
        let adapterPID = try #require(await session.adapterPID)
        let debuggeePID = await session.debuggeePID

        let stack = try await DebugStackTool().execute(DebugArgs(), runtime: runtime)
        #expect(stack.contains("compute") && stack.contains("main"), "\(stack)")
        let variables = try await DebugVariablesTool().execute(Fixture.args(#"{"depth":1}"#), runtime: runtime)
        #expect(variables.contains("sum") && variables.contains("a") && variables.contains("x"), "\(variables)")
        // First call: compute(0, 1), so sum is 1 before `return`.
        let evaluated = try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"sum + 41"}"#), runtime: runtime)
        #expect(evaluated.hasPrefix("42"), "\(evaluated)")
        // The summary lists the arguments and the locals, whatever the adapter calls the scopes.
        #expect(started.contains("a") && started.contains("sum"), "\(started)")
        let assigned = try await DebugSetVariableTool().execute(Fixture.args(#"{"name":"sum","value":"100"}"#), runtime: runtime)
        #expect(assigned.contains("100"), "\(assigned)")
        #expect(try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"sum"}"#), runtime: runtime).hasPrefix("100"))
        _ = try await DebugSetVariableTool().execute(Fixture.args(#"{"name":"sum","value":"1"}"#), runtime: runtime)
        let threads = try await DebugThreadsTool().execute(DebugArgs(), runtime: runtime)
        #expect(threads.contains("stopped here"), "\(threads)")

        let stepped = try await DebugStepTool().execute(Fixture.args(#"{"kind":"out","timeoutSeconds":60}"#), runtime: runtime)
        #expect(stepped.contains("Session s1 stopped: step"), "\(stepped)")
        #expect(stepped.contains("#0 main"), "\(stepped)")

        let again = try await DebugContinueTool().execute(Fixture.args(#"{"timeoutSeconds":60}"#), runtime: runtime)
        #expect(again.contains("Session s1 stopped: breakpoint"), "\(again)")
        let cleared = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear","all":true}"#), runtime: runtime)
        #expect(cleared.hasPrefix("No breakpoints are set"))
        let ended = try await DebugContinueTool().execute(Fixture.args(#"{"timeoutSeconds":60}"#), runtime: runtime)
        #expect(ended.hasPrefix("Session s1 ended: exit code 3."), "\(ended)")
        let output = try await DebugOutputTool().execute(Fixture.args(#"{"offset":0}"#), runtime: runtime)
        #expect(output.contains("total=17"), "\(output)")

        let stopped = try await DebugStopTool().execute(DebugArgs(), runtime: runtime)
        #expect(stopped.contains("Stopped debug session s1"))
        #expect(await eventually(timeout: 15) { !ProcessTree.isAlive(adapterPID) })
        if let debuggeePID { #expect(await eventually(timeout: 15) { !ProcessTree.isAlive(debuggeePID) }) }
        #expect(await runtime.manager.all().isEmpty)
    }

    /// A program that never exits: pause works, and `debug.stop` leaves
    /// neither the adapter nor the debuggee (nor any helper) alive.
    @Test(.enabled(if: NativeDebugger.canDebugC, NativeDebugger.skipComment), .timeLimit(.minutes(5)))
    func stoppingARunningProgramLeavesNoProcessBehind() async throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try NativeDebugger.spinSource.write(to: directory.appendingPathComponent("spin.c"), atomically: true, encoding: .utf8)
        try NativeDebugger.compile(try #require(NativeDebugger.cCompiler), ["-g", "-O0", "-o", "spin", "spin.c"], in: directory)
        let runtime = NativeDebugger.runtime(in: directory)

        let started = try await DebugStartTool().execute(Fixture.args(#"{"program":"spin","timeoutSeconds":1}"#), runtime: runtime)
        #expect(started.contains("Session s1 is running."), "\(started)")
        let session = try await runtime.manager.session("s1")
        let adapterPID = try #require(await session.adapterPID)
        let tree = [adapterPID] + ProcessTree.descendants(of: adapterPID)
        #expect(tree.count >= 2, "the adapter should have started the debuggee")

        let paused = try await DebugPauseTool().execute(Fixture.args(#"{"timeoutSeconds":60}"#), runtime: runtime)
        #expect(paused.contains("Session s1 stopped:"), "\(paused)")
        let counter = try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"counter"}"#), runtime: runtime)
        #expect(Int(counter.split(separator: "\n").first ?? "") != nil, "\(counter)")

        _ = try await DebugContinueTool().execute(Fixture.args(#"{"wait":false}"#), runtime: runtime)
        let stopped = try await DebugStopTool().execute(DebugArgs(), runtime: runtime)
        #expect(!stopped.contains("Warning"), "\(stopped)")
        #expect(await eventually(timeout: 15) { !tree.contains(where: ProcessTree.isAlive) })
    }

    @Test(.enabled(if: NativeDebugger.canDebugSwift, NativeDebugger.skipComment), .timeLimit(.minutes(10)))
    func debugsASwiftProgram() async throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try NativeDebugger.swiftSource.write(to: directory.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        try NativeDebugger.compile(try #require(NativeDebugger.swiftCompiler), ["-g", "-Onone", "-o", "prog", "main.swift"], in: directory)
        let runtime = NativeDebugger.runtime(in: directory)

        let started = try await DebugStartTool().execute(
            Fixture.args(#"{"program":"prog","breakpoints":[{"file":"main.swift","line":3}],"includeLocals":true,"timeoutSeconds":110}"#),
            runtime: runtime
        )
        #expect(started.contains("Session s1 stopped: breakpoint"), "\(started)")
        #expect(started.contains("main.swift:3"))
        #expect(started.contains("sum"), "\(started)")
        let session = try await runtime.manager.session("s1")
        let adapterPID = try #require(await session.adapterPID)

        let evaluated = try await DebugEvaluateTool().execute(Fixture.args(#"{"expression":"sum * 10"}"#), runtime: runtime)
        #expect(evaluated.hasPrefix("10"), "\(evaluated)")
        _ = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear","all":true}"#), runtime: runtime)
        let ended = try await DebugContinueTool().execute(Fixture.args(#"{"timeoutSeconds":60}"#), runtime: runtime)
        #expect(ended.hasPrefix("Session s1 ended: exit code 0."), "\(ended)")
        #expect(ended.contains("total=18"), "\(ended)")
        _ = try await DebugStopTool().execute(DebugArgs(), runtime: runtime)
        #expect(await eventually(timeout: 15) { !ProcessTree.isAlive(adapterPID) })
    }
}
