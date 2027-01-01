import FeatureKit
import Foundation
import ToolCore

private let debugSymbolsHint = "Build the program with debug symbols first: `swift build` (debug is the default "
    + "configuration; the binary is under .build/debug), `clang -g` or `gcc -g`, `cargo build` (dev profile), "
    + "`go build -gcflags=all=\"-N -l\"`. Python needs no build step."

struct DebugAdaptersTool: DebugTool {
    static let needsSessionProcess = false
    static let spec = FeatureToolSpec(
        name: "debug.adapters",
        description: "Lists the Debug Adapter Protocol adapters available on this machine with their path, version, and "
            + "languages: lldb-dap (Swift, C, C++, Objective-C, Rust), gdb ≥ 14 (C, C++, Rust, Go, Fortran), debugpy "
            + "(Python), dlv (Go), js-debug (Node.js), netcoredbg (.NET), plus `custom` for any other DAP adapter. "
            + "Missing adapters come with an install hint; nothing is installed. " + debugSymbolsHint,
        title: "Debug adapters", action: "Detect", kind: .read
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        var lines = ["Debug adapters on \(runtime.adapters.platform.rawValue):"]
        for status in AdapterDetector.detectAll(runtime.adapters) {
            let languages = status.kind.languages.joined(separator: ", ")
            if let resolved = status.resolved {
                let command = ([resolved.executable] + resolved.arguments).joined(separator: " ")
                var line = "- \(status.kind.rawValue): available — \(command)"
                if let version = resolved.version { line += " — \(version)" }
                line += " — \(languages)"
                if case .tcp = resolved.transport { line += " — TCP on loopback" }
                lines.append(line)
            } else {
                lines.append("- \(status.kind.rawValue): not available — \(languages). \(status.note ?? "")")
            }
        }
        switch runtime.adapters.developerMode() {
        case .enabled:
            lines.append("macOS Developer mode: enabled (debuggers can control processes without an authorization prompt).")
        case .disabled:
            lines.append("macOS Developer mode: DISABLED (DevToolsSecurity -status) — lldb-dap cannot launch or attach: debugserver "
                + "waits for an interactive \"Developer Tools Access\" authorization. " + DeveloperMode.remedy)
        case .unknown:
            lines.append("macOS Developer mode: unknown (DevToolsSecurity -status gave no answer). If debug.start times out with lldb-dap: " + DeveloperMode.remedy)
        case .notApplicable:
            break
        }
        lines.append("- custom: any DAP adapter through debug.start adapter=custom adapterCommand=… (stdio, or TCP on loopback); requires confirm=true.")
        if !runtime.isPersistent {
            lines.append("Note: this call ran one-shot; debug sessions need the persistent feature process.")
        }
        return lines.joined(separator: "\n")
    }
}

struct DebugStartTool: DebugTool {
    static let startDefaultWaitSeconds = 10.0

    static let spec = FeatureToolSpec(
        name: "debug.start",
        description: "Starts a debug session through a DAP adapter: launches a program (mode=launch) or attaches to a running "
            + "process (mode=attach). The adapter is chosen from the program when not given: Mach-O or ELF binary → "
            + "lldb-dap, then gdb; .py → debugpy; Go → dlv. Initial breakpoints are set before the program runs. "
            + "Returns the session id and the first state: stopped (with the top stack frames), running, or ended "
            + "with the exit code. " + debugSymbolsHint + " Launching a program with a preset adapter needs no "
            + "confirmation. For mode=attach, adapter=custom, and launchArguments/attachArguments keys that run "
            + "commands or executables other than program, ZenCODE asks the user for approval before it runs the "
            + "call, and confirm=true is required: without it the tool refuses and starts nothing. On macOS lldb-dap needs Developer mode "
            + "(debug.adapters reports it); when it is disabled the tool fails at once with the fix. At most \(DebugLimits.maximumSessions) "
            + "sessions run at once and idle sessions are closed after \(Int(DebugLimits.idleTimeoutSeconds / 60)) minutes.",
        params: [
            FeatureToolParameter("mode", .string, "launch (default) or attach.", allowed: ["launch", "attach"]),
            FeatureToolParameter("program", .string, "Program to debug: a binary built with debug symbols, a .py file, or a Go package. Relative to the working directory."),
            FeatureToolParameter("args", .stringArray, "Program arguments."),
            FeatureToolParameter("cwd", .string, "Working directory of the program (default: the session working directory)."),
            FeatureToolParameter("env", .object, "Environment variables for the program, as an object of strings."),
            FeatureToolParameter("stopOnEntry", .boolean, "Stop at the program entry point (default false)."),
            FeatureToolParameter("adapter", .string, "Adapter preset; chosen automatically when omitted.", allowed: AdapterKind.allCases.map(\.rawValue)),
            FeatureToolParameter("breakpoints", .objectArray, BreakpointArguments.description),
            FeatureToolParameter("exceptionFilters", .stringArray, "Exception breakpoint filters to enable, from those the adapter declares (see debug.breakpoints)."),
            FeatureToolParameter("pid", .integer, "mode=attach: process id to attach to."),
            FeatureToolParameter("processName", .string, "mode=attach: exact process name; it must match exactly one process."),
            FeatureToolParameter("launchArguments", .object, "Extra adapter-specific launch arguments, merged over the generated ones."),
            FeatureToolParameter("attachArguments", .object, "Extra adapter-specific attach arguments, merged over the generated ones."),
            FeatureToolParameter("adapterCommand", .string, "adapter=custom: the adapter executable."),
            FeatureToolParameter("adapterArgs", .stringArray, "adapter=custom: adapter arguments; {port} is replaced with the TCP port."),
            FeatureToolParameter("adapterTransport", .string, "adapter=custom: stdio (default) or tcp.", allowed: ["stdio", "tcp"]),
            FeatureToolParameter("adapterHost", .string, "adapter=custom with tcp: 127.0.0.1 (default) or ::1. Other hosts are refused."),
            FeatureToolParameter("adapterPort", .integer, "adapter=custom with tcp: port (default: a free port)."),
            FeatureToolParameter(
                "timeoutSeconds", .number,
                "How long to wait for the first stop or exit, 0-\(Int(DebugLimits.maximumWaitSeconds)) "
                    + "(default \(Int(startDefaultWaitSeconds))). When it expires the session is reported as running."
            ),
            FeatureToolParameter(
                "ignoreDeveloperMode", .boolean,
                "macOS with lldb-dap: try even though Developer mode is disabled (use it only after the \"Developer Tools Access\" window was approved in this login session)."
            ),
            .frames, .locals, .approval
        ],
        title: "Debug session", action: "Start", kind: .manage, target: ["program", "pid", "processName"]
    )

    /// Only some calls need the user's approval, so the spec's `mutating` does
    /// not apply.
    static var hostContract: ToolHostContract? { ToolHostContract(requiresPreflight: true) }

    func preflight(_ args: FeatureArguments, context: FeatureContext) async throws -> FeatureToolPreflight {
        guard try Self.gate(args, .live(context)).reason != nil else { return FeatureToolPreflight() }
        return try .approval(of: Self.spec, arguments: args)
    }

    /// The arguments that decide whether the call needs `confirm=true`, and why,
    /// read the same way by `preflight` and `perform`.
    private static func gate(_ args: FeatureArguments, _ runtime: DebugRuntime) throws -> (
        mode: String, adapter: AdapterKind?, program: String?, passthrough: [String: JSONValue], reason: String?
    ) {
        let mode = try args.option("mode", ["launch", "attach"]) ?? "launch"
        let adapter = try args.option("adapter", AdapterKind.allCases.map(\.rawValue)).flatMap(AdapterKind.init(rawValue:))
        let program = args.string("program").map(runtime.resolvePath)
        let passthrough = try args.object(mode == "attach" ? "attachArguments" : "launchArguments") ?? [:]
        let reason = DebugGate.reason(mode: mode, adapter: adapter, passthrough: passthrough, program: program)
        return (mode, adapter, program, passthrough, reason)
    }

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        // The gate runs before anything is probed, spawned, or resolved.
        let (mode, requestedKind, program, passthrough, reason) = try Self.gate(args, runtime)
        if let reason, args.bool("confirm") != true {
            throw DebugToolsError.confirmationRequired(tool: Self.spec.name, reason: reason)
        }

        let breakpoints = try BreakpointArguments.parse(args, runtime: runtime, allowShorthand: false)
        let adapter: ResolvedAdapter
        if requestedKind == .custom {
            adapter = try customAdapter(args, runtime)
        } else {
            adapter = try AdapterSelector.select(requested: requestedKind, program: program, environment: runtime.adapters)
        }

        // Without macOS Developer mode debugserver blocks on an authorization
        // window: fail at once instead of after the start-up budget.
        let developerModeDisabled = adapter.kind == .lldbDap && runtime.adapters.platform == .macOS
            && runtime.adapters.developerMode() == .disabled
        if developerModeDisabled, args.bool("ignoreDeveloperMode") != true {
            throw DebugToolsError.adapterUnavailable(
                "debug.start cannot \(mode) with lldb-dap: " + DeveloperMode.disabledExplanation + " Nothing was started. "
                    + "If the authorization window was already approved in this login session, retry with ignoreDeveloperMode=true."
            )
        }

        var arguments: [String: JSONValue]
        if mode == "launch" {
            guard let program else { throw FeatureArgumentError.missing("program") }
            guard runtime.adapters.fileExists(program) else {
                throw DebugToolsError.invalidArgument("program not found: \(program). " + debugSymbolsHint)
            }
            let env = try (args.object("env") ?? [:]).mapValues { value -> String in
                guard let text = value.flexibleStringValue else {
                    throw DebugToolsError.invalidArgument("env values must be strings.")
                }
                return text
            }
            arguments = AdapterArguments.launch(
                kind: adapter.kind,
                program: program,
                programKind: ProgramKind.classify(program, runtime.adapters),
                args: args.stringList("args") ?? [],
                cwd: args.string("cwd").map(runtime.resolvePath) ?? runtime.workingDirectory.path,
                env: env,
                stopOnEntry: args.bool("stopOnEntry") ?? false
            )
        } else {
            let pid: Int
            if let explicit = args.int("pid") {
                pid = explicit
            } else if let name = args.string("processName") {
                let matches = runtime.processIDs(name)
                guard matches.count == 1 else {
                    throw DebugToolsError.invalidArgument(matches.isEmpty
                        ? "no process named '\(name)'."
                        : "processName '\(name)' matches \(matches.count) processes (\(matches.map(String.init).joined(separator: ", "))); pass pid.")
                }
                pid = matches[0]
            } else {
                throw FeatureArgumentError.missing("pid or processName")
            }
            guard pid > 1 else { throw DebugToolsError.invalidArgument("pid must be greater than 1.") }
            arguments = AdapterArguments.attach(kind: adapter.kind, pid: pid, program: program)
        }
        for (key, value) in passthrough { arguments[key] = value }

        let session: DebugSession
        do {
            session = try await runtime.manager.start(StartRequest(
                adapter: adapter,
                mode: mode == "attach" ? .attach : .launch,
                program: program,
                arguments: arguments,
                breakpoints: breakpoints,
                environment: runtime.environment,
                workingDirectory: runtime.workingDirectory.path
            ), budgetSeconds: runtime.setupBudgetSeconds)
        } catch let error as DebugToolsError {
            guard adapter.kind == .lldbDap, runtime.adapters.platform == .macOS, case .transport = error else { throw error }
            switch runtime.adapters.developerMode() {
            case .disabled:
                throw DebugToolsError.invalidState(
                    "\(error.localizedDescription)\nLikely cause: " + DeveloperMode.disabledExplanation
                )
            case .unknown:
                throw DebugToolsError.invalidState(
                    "\(error.localizedDescription)\nPossible cause: macOS Developer mode may be disabled (DevToolsSecurity "
                        + "-status gave no answer); debugserver then waits for an interactive authorization. " + DeveloperMode.remedy
                )
            case .enabled, .notApplicable:
                throw error
            }
        }
        let wait = DebugLimits.waitSeconds(args.double("timeoutSeconds") ?? Self.startDefaultWaitSeconds)
        let happened = await session.waitForStopOrEnd(after: 0, timeout: wait)
        var lines = ["Started debug session \(session.id) (\(DebugReport.location(session.descriptor)))."]
        if let version = adapter.version { lines[0] += " Adapter: \(adapter.executable) — \(version)." }
        if !breakpoints.isEmpty { lines.append(await BreakpointArguments.render(session)) }
        lines.append(await DebugReport.state(
            session, frames: args.frameCount, includeLocals: args.includeLocals, waitedSeconds: happened ? nil : wait
        ))
        return lines.joined(separator: "\n")
    }

    private func customAdapter(_ args: FeatureArguments, _ runtime: DebugRuntime) throws -> ResolvedAdapter {
        let transportName = try args.option("adapterTransport", ["stdio", "tcp"]) ?? "stdio"
        let command = args.string("adapterCommand")
        var executable = ""
        if let command {
            let candidate = command.contains("/") ? runtime.resolvePath(command) : command
            guard let found = runtime.adapters.which(candidate) else {
                throw DebugToolsError.adapterUnavailable("Custom adapter command not found or not executable: \(command).")
            }
            executable = found
        }
        let transport: AdapterTransportKind
        if transportName == "tcp" {
            let host = try LoopbackPolicy.validate(args.string("adapterHost"))
            let port = args.int("adapterPort")
            if let port, !(1 ... 65_535).contains(port) {
                throw DebugToolsError.invalidArgument("adapterPort must be between 1 and 65535.")
            }
            guard command != nil || port != nil else {
                throw FeatureArgumentError.missing("adapterCommand (or adapterPort of an adapter already listening on loopback)")
            }
            transport = .tcp(host: host, port: port)
        } else {
            guard command != nil else { throw FeatureArgumentError.missing("adapterCommand") }
            transport = .stdio
        }
        return ResolvedAdapter(
            kind: .custom, executable: executable, arguments: args.stringList("adapterArgs") ?? [],
            transport: transport, version: nil
        )
    }
}

struct DebugSessionsTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.sessions",
        description: "Lists the debug sessions with their adapter, program, and state (running, stopped, ended).",
        title: "Debug sessions", action: "List", kind: .read
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let sessions = await runtime.manager.all()
        guard !sessions.isEmpty else { return "There are no debug sessions. Start one with debug.start." }
        var lines: [String] = []
        for session in sessions {
            let status = await session.status
            var state = status.label
            if case let .stopped(info) = status { state += " (\(info.reason))" }
            if case let .ended(exitCode) = status { state += exitCode.map { " (exit code \($0))" } ?? "" }
            let idle = Int(await session.idleSeconds())
            let live = await session.isLive ? "" : ", closed"
            lines.append("- \(session.id): \(state)\(live) — \(DebugReport.location(session.descriptor)) — idle \(idle) s")
        }
        return lines.joined(separator: "\n")
    }
}

struct DebugStopTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.stop",
        description: "Ends a debug session and removes it. By default a launched program is terminated and an attached process "
            + "is left running (detach); terminateDebuggee overrides that. The adapter and every process it started "
            + "are terminated, so nothing is left behind.",
        params: [
            .session,
            FeatureToolParameter("terminateDebuggee", .boolean, "Terminate the debugged process (default: true for launch, false for attach)."),
            FeatureToolParameter("all", .boolean, "Stop every session.")
        ],
        title: "Debug session", action: "Stop", kind: .manage, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let targets: [DebugSession]
        if args.bool("all") == true {
            targets = await runtime.manager.all()
            guard !targets.isEmpty else { return "There are no debug sessions." }
        } else {
            targets = [try await runtime.manager.session(args.string("sessionId"))]
        }
        var lines: [String] = []
        for session in targets {
            let adapterPID = await session.adapterPID
            let debuggeePID = await session.debuggeePID
            let wasLaunch = session.descriptor.mode == .launch
            let terminate = args.bool("terminateDebuggee") ?? wasLaunch
            // Only an exit the program reached by itself is an exit code worth
            // reporting; the one produced by killing it here is not.
            let statusBefore = await session.status
            await session.close(terminateDebuggee: args.bool("terminateDebuggee"))
            await runtime.manager.remove(session.id)
            var line = "Stopped debug session \(session.id) (\(DebugReport.location(session.descriptor)))."
            if case let .ended(exitCode) = statusBefore {
                line += exitCode.map { " The program had already ended with exit code \($0)." } ?? " The program had already ended."
            }
            if let adapterPID {
                line += ProcessTree.isAlive(adapterPID) ? " Warning: adapter pid \(adapterPID) is still alive." : " Adapter process exited."
            }
            if let debuggeePID {
                let alive = ProcessTree.isAlive(debuggeePID)
                if terminate {
                    line += alive ? " Warning: debuggee pid \(debuggeePID) is still alive." : " Debuggee process exited."
                } else {
                    line += alive ? " Debuggee pid \(debuggeePID) was left running." : " Debuggee pid \(debuggeePID) is no longer running."
                }
            }
            lines.append(line)
            let tail = await session.takeNewProgramOutput()
            if !tail.text.isEmpty {
                lines.append("Program output since the last report:")
                lines.append(tail.text)
            }
        }
        return lines.joined(separator: "\n")
    }
}

struct DebugBreakpointsTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.breakpoints",
        description: "Sets, clears, or lists breakpoints of a session: source lines (with optional condition, hitCondition, "
            + "logMessage), functions, and exception filters declared by the adapter. Reports for each breakpoint "
            + "whether the adapter verified it and the actual line. action=set adds to the existing breakpoints "
            + "(a breakpoint on the same line or function is replaced); exceptionFilters replaces the enabled filters. "
            + "A source path is sent as given (symlinks are not resolved) and also under the other paths of the same "
            + "file, such as its real path, so the adapter matches the one in the debug symbols; it stays one breakpoint.",
        params: [
            .session,
            FeatureToolParameter("action", .string, "set, clear, or list (default list).", allowed: ["set", "clear", "list"]),
            FeatureToolParameter("breakpoints", .objectArray, "action=set: " + BreakpointArguments.description),
            FeatureToolParameter("file", .string, "Source file: shorthand for one breakpoint with action=set; with action=clear, the file to clear."),
            FeatureToolParameter("line", .integer, "Line for file. With action=clear, omit it to clear the whole file."),
            FeatureToolParameter("function", .string, "Function name: shorthand with action=set; the function breakpoint to remove with action=clear."),
            FeatureToolParameter("condition", .string, "Shorthand: expression that must be true for the breakpoint to stop."),
            FeatureToolParameter("hitCondition", .string, "Shorthand: hit count condition, in the adapter's syntax."),
            FeatureToolParameter("logMessage", .string, "Shorthand: logpoint message; the program does not stop."),
            FeatureToolParameter("exceptionFilters", .stringArray, "action=set: exception filters to enable (replaces the current set)."),
            FeatureToolParameter("exceptions", .boolean, "action=clear: disable every exception filter."),
            FeatureToolParameter("all", .boolean, "action=clear: remove every breakpoint.")
        ],
        title: "Breakpoints", action: "Manage", kind: .manage, target: ["action"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        switch try args.option("action", ["set", "clear", "list"]) ?? "list" {
        case "set":
            let request = try BreakpointArguments.parse(args, runtime: runtime, allowShorthand: true)
            guard !request.isEmpty else {
                throw DebugToolsError.invalidArgument("action=set needs breakpoints, file and line, function, or exceptionFilters.")
            }
            try await session.apply(request)
        case "clear":
            let file = args.string("file").map(runtime.resolveSourcePath)
            let function = args.string("function")
            let exceptions = args.bool("exceptions") ?? false
            let all = args.bool("all") ?? false
            guard file != nil || function != nil || exceptions || all else {
                throw DebugToolsError.invalidArgument("action=clear needs file (and line), function, exceptions=true, or all=true.")
            }
            try await session.clear(file: file, line: args.int("line"), function: function, exceptions: exceptions, all: all)
        default:
            break
        }
        return await BreakpointArguments.render(session)
    }
}

/// Shared tail of the execution-control tools: wait, then report the state.
private func waitAndReport(_ session: DebugSession, baseline: Int, args: FeatureArguments) async -> String {
    if args.bool("wait") == false {
        return await DebugReport.state(session, frames: args.frameCount, includeLocals: args.includeLocals)
    }
    let wait = args.waitSeconds
    let happened = await session.waitForStopOrEnd(after: baseline, timeout: wait)
    return await DebugReport.state(
        session, frames: args.frameCount, includeLocals: args.includeLocals, waitedSeconds: happened ? nil : wait
    )
}

private let waitParam = FeatureToolParameter(
    "wait", .boolean, "Wait for the next stop or exit (default true). false returns immediately with the session running."
)

struct DebugContinueTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.continue",
        description: "Resumes a stopped program and waits, up to timeoutSeconds, for the next stop (breakpoint, exception, "
            + "signal) or for the program to end; returns the compact state summary. On timeout the session is "
            + "reported as running, without error.",
        params: [.session, .threadId, .timeout, waitParam, .frames, .locals],
        title: "Debugger", action: "Continue", kind: .other, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let baseline = try await session.resume(threadId: args.int("threadId"))
        return await waitAndReport(session, baseline: baseline, args: args)
    }
}

struct DebugStepTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.step",
        description: "Steps a stopped thread: over (default) the current line, into a call, or out of the current function. "
            + "Waits, up to timeoutSeconds, for the step to finish and returns the compact state summary.",
        params: [
            .session,
            FeatureToolParameter("kind", .string, "over (default), into, or out.", allowed: ["over", "into", "out"]),
            .threadId,
            FeatureToolParameter("granularity", .string, "statement, line, or instruction, when the adapter supports it.", allowed: ["statement", "line", "instruction"]),
            .timeout, waitParam, .frames, .locals
        ],
        title: "Debugger", action: "Step", kind: .other, target: ["kind"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let kind = try args.option("kind", ["over", "into", "out"]) ?? "over"
        let granularity = try args.option("granularity", ["statement", "line", "instruction"])
        let baseline = try await session.step(kind, threadId: args.int("threadId"), granularity: granularity)
        return await waitAndReport(session, baseline: baseline, args: args)
    }
}

struct DebugPauseTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.pause",
        description: "Interrupts a running program and waits, up to timeoutSeconds, for it to stop; returns the compact state summary.",
        params: [.session, .threadId, .timeout, .frames, .locals],
        title: "Debugger", action: "Pause", kind: .other, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let baseline = try await session.pause(threadId: args.int("threadId"))
        return await waitAndReport(session, baseline: baseline, args: args)
    }
}

struct DebugWaitTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.wait",
        description: "Waits, up to timeoutSeconds, for a running program to stop or end, and returns the compact state summary. "
            + "Returns immediately when the program is already stopped or has ended. On timeout the session is "
            + "reported as running, without error.",
        params: [.session, .timeout, .frames, .locals],
        title: "Debugger", action: "Wait", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let status = await session.status
        if status != .running, status != .starting {
            return await DebugReport.state(session, frames: args.frameCount, includeLocals: args.includeLocals)
        }
        return await waitAndReport(session, baseline: await session.version, args: FeatureArguments(args.values.filter { $0.key != "wait" }))
    }
}
