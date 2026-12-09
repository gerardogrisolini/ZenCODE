import FeatureKit
import Foundation
import ToolCore

private let debugSymbolsHint = "Build the program with debug symbols first: `swift build` (debug is the default "
    + "configuration; the binary is under .build/debug), `clang -g` or `gcc -g`, `cargo build` (dev profile), "
    + "`go build -gcflags=all=\"-N -l\"`. Python needs no build step."

struct DebugAdaptersTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.adapters",
        "Lists the Debug Adapter Protocol adapters available on this machine with their path, version, and "
            + "languages: lldb-dap (Swift, C, C++, Objective-C, Rust), gdb ≥ 14 (C, C++, Rust, Go, Fortran), debugpy "
            + "(Python), dlv (Go), js-debug (Node.js), netcoredbg (.NET), plus `custom` for any other DAP adapter. "
            + "Missing adapters come with an install hint; nothing is installed. " + debugSymbolsHint,
        needsSessionProcess: false,
        title: "Debug adapters", action: "Detect", kind: .read
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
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

    static let spec = DebugToolSpec(
        "debug.start",
        "Starts a debug session through a DAP adapter: launches a program (mode=launch) or attaches to a running "
            + "process (mode=attach). The adapter is chosen from the program when not given: Mach-O or ELF binary → "
            + "lldb-dap, then gdb; .py → debugpy; Go → dlv. Initial breakpoints are set before the program runs. "
            + "Returns the session id and the first state: stopped (with the top stack frames), running, or ended "
            + "with the exit code. " + debugSymbolsHint + " Launching a program with a preset adapter needs no "
            + "confirmation. confirm=true is required, after explicit user approval, for: mode=attach, "
            + "adapter=custom, and launchArguments/attachArguments keys that run commands or executables other than "
            + "program; without it the tool refuses and starts nothing. On macOS lldb-dap needs Developer mode "
            + "(debug.adapters reports it); when it is disabled the tool fails at once with the fix. At most \(DebugLimits.maximumSessions) "
            + "sessions run at once and idle sessions are closed after \(Int(DebugLimits.idleTimeoutSeconds / 60)) minutes.",
        params: [
            DebugParam("mode", .string, "launch (default) or attach.", allowed: ["launch", "attach"]),
            DebugParam("program", .string, "Program to debug: a binary built with debug symbols, a .py file, or a Go package. Relative to the working directory."),
            DebugParam("args", .stringArray, "Program arguments."),
            DebugParam("cwd", .string, "Working directory of the program (default: the session working directory)."),
            DebugParam("env", .object, "Environment variables for the program, as an object of strings."),
            DebugParam("stopOnEntry", .boolean, "Stop at the program entry point (default false)."),
            DebugParam("adapter", .string, "Adapter preset; chosen automatically when omitted.", allowed: AdapterKind.allCases.map(\.rawValue)),
            DebugParam("breakpoints", .objectArray, BreakpointArguments.description),
            DebugParam("exceptionFilters", .stringArray, "Exception breakpoint filters to enable, from those the adapter declares (see debug.breakpoints)."),
            DebugParam("pid", .integer, "mode=attach: process id to attach to."),
            DebugParam("processName", .string, "mode=attach: exact process name; it must match exactly one process."),
            DebugParam("launchArguments", .object, "Extra adapter-specific launch arguments, merged over the generated ones."),
            DebugParam("attachArguments", .object, "Extra adapter-specific attach arguments, merged over the generated ones."),
            DebugParam("adapterCommand", .string, "adapter=custom: the adapter executable."),
            DebugParam("adapterArgs", .stringArray, "adapter=custom: adapter arguments; {port} is replaced with the TCP port."),
            DebugParam("adapterTransport", .string, "adapter=custom: stdio (default) or tcp.", allowed: ["stdio", "tcp"]),
            DebugParam("adapterHost", .string, "adapter=custom with tcp: 127.0.0.1 (default) or ::1. Other hosts are refused."),
            DebugParam("adapterPort", .integer, "adapter=custom with tcp: port (default: a free port)."),
            DebugParam(
                "timeoutSeconds", .number,
                "How long to wait for the first stop or exit, 0-\(Int(DebugLimits.maximumWaitSeconds)) "
                    + "(default \(Int(startDefaultWaitSeconds))). When it expires the session is reported as running."
            ),
            DebugParam(
                "ignoreDeveloperMode", .boolean,
                "macOS with lldb-dap: try even though Developer mode is disabled (use it only after the \"Developer Tools Access\" window was approved in this login session)."
            ),
            .frames, .locals, .confirm
        ],
        title: "Debug session", action: "Start", kind: .manage, target: ["program", "pid", "processName"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let mode = try args.choice("mode", ["launch", "attach"]) ?? "launch"
        let requestedKind = try args.choice("adapter", AdapterKind.allCases.map(\.rawValue)).flatMap(AdapterKind.init(rawValue:))
        let program = args.string("program").map(runtime.resolvePath)
        let passthrough = try args.object(mode == "attach" ? "attachArguments" : "launchArguments") ?? [:]

        // The gate runs before anything is probed, spawned, or resolved.
        if let reason = DebugGate.reason(mode: mode, adapter: requestedKind, passthrough: passthrough, program: program),
           args.bool("confirm") != true {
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
            guard let program else { throw DebugToolsError.missingArgument("program") }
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
                args: args.strings("args") ?? [],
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
                throw DebugToolsError.missingArgument("pid or processName")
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

    private func customAdapter(_ args: DebugArgs, _ runtime: DebugRuntime) throws -> ResolvedAdapter {
        let transportName = try args.choice("adapterTransport", ["stdio", "tcp"]) ?? "stdio"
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
                throw DebugToolsError.missingArgument("adapterCommand (or adapterPort of an adapter already listening on loopback)")
            }
            transport = .tcp(host: host, port: port)
        } else {
            guard command != nil else { throw DebugToolsError.missingArgument("adapterCommand") }
            transport = .stdio
        }
        return ResolvedAdapter(
            kind: .custom, executable: executable, arguments: args.strings("adapterArgs") ?? [],
            transport: transport, version: nil
        )
    }
}

struct DebugSessionsTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.sessions",
        "Lists the debug sessions with their adapter, program, and state (running, stopped, ended).",
        title: "Debug sessions", action: "List", kind: .read
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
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
    static let spec = DebugToolSpec(
        "debug.stop",
        "Ends a debug session and removes it. By default a launched program is terminated and an attached process "
            + "is left running (detach); terminateDebuggee overrides that. The adapter and every process it started "
            + "are terminated, so nothing is left behind.",
        params: [
            .session,
            DebugParam("terminateDebuggee", .boolean, "Terminate the debugged process (default: true for launch, false for attach)."),
            DebugParam("all", .boolean, "Stop every session.")
        ],
        title: "Debug session", action: "Stop", kind: .manage, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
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
    static let spec = DebugToolSpec(
        "debug.breakpoints",
        "Sets, clears, or lists breakpoints of a session: source lines (with optional condition, hitCondition, "
            + "logMessage), functions, and exception filters declared by the adapter. Reports for each breakpoint "
            + "whether the adapter verified it and the actual line. action=set adds to the existing breakpoints "
            + "(a breakpoint on the same line or function is replaced); exceptionFilters replaces the enabled filters. "
            + "A source path is sent as given (symlinks are not resolved) and also under the other paths of the same "
            + "file, such as its real path, so the adapter matches the one in the debug symbols; it stays one breakpoint.",
        params: [
            .session,
            DebugParam("action", .string, "set, clear, or list (default list).", allowed: ["set", "clear", "list"]),
            DebugParam("breakpoints", .objectArray, "action=set: " + BreakpointArguments.description),
            DebugParam("file", .string, "Source file: shorthand for one breakpoint with action=set; with action=clear, the file to clear."),
            DebugParam("line", .integer, "Line for file. With action=clear, omit it to clear the whole file."),
            DebugParam("function", .string, "Function name: shorthand with action=set; the function breakpoint to remove with action=clear."),
            DebugParam("condition", .string, "Shorthand: expression that must be true for the breakpoint to stop."),
            DebugParam("hitCondition", .string, "Shorthand: hit count condition, in the adapter's syntax."),
            DebugParam("logMessage", .string, "Shorthand: logpoint message; the program does not stop."),
            DebugParam("exceptionFilters", .stringArray, "action=set: exception filters to enable (replaces the current set)."),
            DebugParam("exceptions", .boolean, "action=clear: disable every exception filter."),
            DebugParam("all", .boolean, "action=clear: remove every breakpoint.")
        ],
        title: "Breakpoints", action: "Manage", kind: .manage, target: ["action"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        switch try args.choice("action", ["set", "clear", "list"]) ?? "list" {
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
private func waitAndReport(_ session: DebugSession, baseline: Int, args: DebugArgs, prefix: String? = nil) async -> String {
    if args.bool("wait") == false {
        return [prefix, await DebugReport.state(session, frames: args.frameCount, includeLocals: args.includeLocals)]
            .compactMap(\.self).joined(separator: "\n")
    }
    let wait = args.waitSeconds
    let happened = await session.waitForStopOrEnd(after: baseline, timeout: wait)
    let report = await DebugReport.state(
        session, frames: args.frameCount, includeLocals: args.includeLocals, waitedSeconds: happened ? nil : wait
    )
    return [prefix, report].compactMap(\.self).joined(separator: "\n")
}

private let waitParam = DebugParam(
    "wait", .boolean, "Wait for the next stop or exit (default true). false returns immediately with the session running."
)

struct DebugContinueTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.continue",
        "Resumes a stopped program and waits, up to timeoutSeconds, for the next stop (breakpoint, exception, "
            + "signal) or for the program to end; returns the compact state summary. On timeout the session is "
            + "reported as running, without error.",
        params: [.session, .threadId, .timeout, waitParam, .frames, .locals],
        title: "Debugger", action: "Continue", kind: .other, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let baseline = try await session.resume(threadId: args.int("threadId"))
        return await waitAndReport(session, baseline: baseline, args: args)
    }
}

struct DebugStepTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.step",
        "Steps a stopped thread: over (default) the current line, into a call, or out of the current function. "
            + "Waits, up to timeoutSeconds, for the step to finish and returns the compact state summary.",
        params: [
            .session,
            DebugParam("kind", .string, "over (default), into, or out.", allowed: ["over", "into", "out"]),
            .threadId,
            DebugParam("granularity", .string, "statement, line, or instruction, when the adapter supports it.", allowed: ["statement", "line", "instruction"]),
            .timeout, waitParam, .frames, .locals
        ],
        title: "Debugger", action: "Step", kind: .other, target: ["kind"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let kind = try args.choice("kind", ["over", "into", "out"]) ?? "over"
        let granularity = try args.choice("granularity", ["statement", "line", "instruction"])
        let baseline = try await session.step(kind, threadId: args.int("threadId"), granularity: granularity)
        return await waitAndReport(session, baseline: baseline, args: args)
    }
}

struct DebugPauseTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.pause",
        "Interrupts a running program and waits, up to timeoutSeconds, for it to stop; returns the compact state summary.",
        params: [.session, .threadId, .timeout, .frames, .locals],
        title: "Debugger", action: "Pause", kind: .other, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let baseline = try await session.pause(threadId: args.int("threadId"))
        return await waitAndReport(session, baseline: baseline, args: args)
    }
}

struct DebugWaitTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.wait",
        "Waits, up to timeoutSeconds, for a running program to stop or end, and returns the compact state summary. "
            + "Returns immediately when the program is already stopped or has ended. On timeout the session is "
            + "reported as running, without error.",
        params: [.session, .timeout, .frames, .locals],
        title: "Debugger", action: "Wait", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let status = await session.status
        if status != .running, status != .starting {
            return await DebugReport.state(session, frames: args.frameCount, includeLocals: args.includeLocals)
        }
        return await waitAndReport(session, baseline: await session.version, args: DebugArgs(args.values.filter { $0.key != "wait" }))
    }
}

struct DebugThreadsTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.threads",
        "Lists the threads of the debugged program with their ids; the thread of the last stop is marked.",
        params: [.session],
        title: "Threads", action: "List", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let threads = try await session.threads()
        var stoppedThread: Int?
        if case let .stopped(info) = await session.status { stoppedThread = info.threadId }
        guard !threads.isEmpty else { return "Session \(session.id) reports no threads." }
        return threads.map { thread in
            "- thread \(thread.id)" + (thread.name.isEmpty ? "" : ": \(thread.name)") + (thread.id == stoppedThread ? "  ← stopped here" : "")
        }.joined(separator: "\n")
    }
}

struct DebugStackTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.stack",
        "Shows the call stack of a stopped thread: frame index, frame id, function, and source file:line.",
        params: [
            .session, .threadId,
            DebugParam("startFrame", .integer, "First frame index (default 0)."),
            DebugParam("levels", .integer, "Number of frames, 1-100 (default 20).")
        ],
        title: "Call stack", action: "Read", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let start = max(args.int("startFrame") ?? 0, 0)
        let levels = DebugText.clamp(args.int("levels"), default: 20, in: 1 ... 100)
        let stack = try await session.stack(threadId: args.int("threadId"), startFrame: start, levels: levels)
        guard !stack.frames.isEmpty else { return "No stack frames from index \(start)." }
        var lines = stack.frames.enumerated().map { index, frame in
            "#\(start + index) \(frame.name)  \(frame.location)  [frameId \(frame.id)]"
        }
        if let total = stack.total, total > start + stack.frames.count {
            lines.append("… \(total - start - stack.frames.count) more frames (startFrame=\(start + stack.frames.count))")
        }
        return lines.joined(separator: "\n")
    }
}

struct DebugVariablesTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.variables",
        "Shows the scopes and variables of a stack frame of a stopped thread, or expands a structured value "
            + "through its variablesReference (the [ref N] shown next to a value). depth expands children "
            + "recursively; limit caps the variables per level.",
        params: [
            .session, .threadId,
            DebugParam("frame", .integer, "Frame index in the thread's stack (default 0, the top frame)."),
            DebugParam("frameId", .integer, "Frame id from debug.stack, instead of frame."),
            DebugParam("variablesReference", .integer, "Expand this reference instead of listing a frame's scopes."),
            DebugParam("scope", .string, "Only the scope with this name (for example Locals, Globals, Registers)."),
            DebugParam("depth", .integer, "Levels of children to expand, 0-3 (default 0)."),
            DebugParam("limit", .integer, "Variables per level, 1-200 (default 50).")
        ],
        title: "Variables", action: "Read", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let depth = DebugText.clamp(args.int("depth"), default: 0, in: 0 ... 3)
        let limit = DebugText.clamp(args.int("limit"), default: 50, in: 1 ... 200)
        if let reference = args.int("variablesReference") {
            let lines = try await DebugReport.variableLines(session, reference: reference, depth: depth, limit: limit, indent: "")
            return lines.isEmpty ? "Reference \(reference) has no children." : lines.joined(separator: "\n")
        }
        let frameId = try await session.frameID(explicit: args.int("frameId"), index: args.int("frame"), threadId: args.int("threadId"))
        let scopes = try await session.scopes(frameId: frameId)
        let wanted = args.string("scope")?.lowercased()
        var lines: [String] = []
        let budget = LineBudget(400)
        for scope in scopes {
            if let wanted {
                guard scope.name.lowercased() == wanted else { continue }
            } else if scope.expensive {
                lines.append("\(scope.name): [ref \(scope.reference)] (expensive; pass scope=\"\(scope.name)\" to read it)")
                continue
            }
            lines.append("\(scope.name):")
            let variables = try await DebugReport.variableLines(
                session, reference: scope.reference, depth: depth, limit: limit, indent: "  ", budget: budget
            )
            lines.append(contentsOf: variables.isEmpty ? ["  (none)"] : variables)
        }
        if lines.isEmpty {
            return wanted == nil
                ? "The frame has no scopes."
                : "No scope named '\(args.string("scope") ?? "")'. Available: \(scopes.map(\.name).joined(separator: ", "))."
        }
        return lines.joined(separator: "\n")
    }
}

struct DebugEvaluateTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.evaluate",
        "Evaluates an expression in a stack frame of a stopped thread. context: watch (default) evaluates an "
            + "expression in the program's language; repl sends the text to the adapter's debug console — with "
            + "lldb-dap that accepts lldb commands (for example `bt`, `frame variable`, `register read`; prefix an "
            + "expression with `expression --` or `p`); hover evaluates without side effects when the adapter "
            + "supports it. Evaluation can call functions in the program and change its state.",
        params: [
            .session,
            DebugParam("expression", .string, "Expression, or debugger command with context=repl."),
            DebugParam("context", .string, "watch (default), repl, or hover.", allowed: ["watch", "repl", "hover"]),
            .threadId,
            DebugParam("frame", .integer, "Frame index in the thread's stack (default 0)."),
            DebugParam("frameId", .integer, "Frame id from debug.stack, instead of frame.")
        ],
        required: ["expression"],
        title: "Debugger", action: "Evaluate", kind: .other, target: ["expression"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let expression = try args.requireString("expression")
        let context = try args.choice("context", ["watch", "repl", "hover"]) ?? "watch"
        var frameId = args.int("frameId")
        if frameId == nil, case .stopped = await session.status {
            frameId = try await session.frameID(explicit: nil, index: args.int("frame"), threadId: args.int("threadId"))
        }
        let result = try await session.evaluate(expression: expression, frameId: frameId, context: context)
        var text = DebugText.truncate(result.value, maxBytes: 16_000, maxLines: 300)
        if text.isEmpty { text = "(no value)" }
        if let type = result.type?.nilIfBlank { text += "\ntype: \(type)" }
        if result.reference > 0 { text += "\n[ref \(result.reference)] — expand with debug.variables variablesReference=\(result.reference)" }
        return text
    }
}

struct DebugSetVariableTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.setVariable",
        "Assigns a new value to a variable of a stopped program. The variable is looked up by name in the scopes "
            + "of the frame (arguments, locals), or in the container given by variablesReference.",
        params: [
            .session,
            DebugParam("name", .string, "Variable name."),
            DebugParam("value", .string, "New value, as an expression in the program's language."),
            DebugParam("variablesReference", .integer, "Container reference (a scope or a structured value); default: the frame scope that declares the variable."),
            .threadId,
            DebugParam("frame", .integer, "Frame index in the thread's stack (default 0)."),
            DebugParam("frameId", .integer, "Frame id from debug.stack, instead of frame.")
        ],
        required: ["name", "value"],
        title: "Variable", action: "Set", kind: .edit, target: ["name"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let name = try args.requireString("name")
        guard let value = args.value("value")?.flexibleStringValue else { throw DebugToolsError.missingArgument("value") }
        var reference = args.int("variablesReference")
        if reference == nil {
            let frameId = try await session.frameID(explicit: args.int("frameId"), index: args.int("frame"), threadId: args.int("threadId"))
            // The scope that declares the variable: gdb keeps arguments and locals apart.
            let scopes = try await session.scopes(frameId: frameId).filter { !$0.expensive }
            for scope in scopes {
                if let variables = try? await session.variables(reference: scope.reference),
                   variables.contains(where: { $0.name == name }) {
                    reference = scope.reference
                    break
                }
            }
            guard reference != nil else {
                throw DebugToolsError.invalidArgument(
                    "no variable named '\(name)' in the frame's scopes (\(scopes.map(\.name).joined(separator: ", "))). "
                        + "For a field of a structured value pass its variablesReference."
                )
            }
        }
        guard let reference else { throw DebugToolsError.invalidState("The frame has no scope to set \(name) in.") }
        let updated = try await session.setVariable(reference: reference, name: name, value: value)
        return "Set " + DebugReport.describe(updated)
    }
}

struct DebugOutputTool: DebugTool {
    static let spec = DebugToolSpec(
        "debug.output",
        "Reads the output captured in a session: the program's stdout and stderr, the adapter's console messages, "
            + "and the adapter's own stderr. The buffer keeps the last \(DebugLimits.outputBufferBytes / 1024) KiB. "
            + "Without offset it continues from the last output already reported; the reply ends with the offset to continue from.",
        params: [
            .session,
            DebugParam("offset", .integer, "Byte offset to read from (0 for the oldest output still buffered)."),
            DebugParam("category", .string, "all (default), stdout, stderr, console, or adapter.", allowed: ["all", "stdout", "stderr", "console", "adapter"]),
            DebugParam("maxBytes", .integer, "Byte budget, 256-\(DebugLimits.maximumOutputBytes) (default \(DebugLimits.defaultOutputBytes))."),
            DebugParam("maxLines", .integer, "Line budget, 1-2000 (default \(DebugLimits.defaultOutputLines)).")
        ],
        title: "Debug output", action: "Read", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let category = try args.choice("category", ["all", "stdout", "stderr", "console", "adapter"]) ?? "all"
        let slice = await session.readOutput(
            from: args.int("offset"),
            categories: category == "all" ? nil : [category],
            maxBytes: DebugText.clamp(args.int("maxBytes"), default: DebugLimits.defaultOutputBytes, in: 256 ... DebugLimits.maximumOutputBytes),
            maxLines: DebugText.clamp(args.int("maxLines"), default: DebugLimits.defaultOutputLines, in: 1 ... 2000)
        )
        var lines: [String] = []
        if slice.skippedDropped {
            lines.append("[older output was dropped; the buffer starts at offset \(slice.firstAvailableOffset)]")
        }
        lines.append(slice.text.isEmpty ? "(no new output)" : (slice.text.hasSuffix("\n") ? String(slice.text.dropLast()) : slice.text))
        let remaining = slice.endOffset - slice.nextOffset
        lines.append("[next offset \(slice.nextOffset)" + (remaining > 0 ? "; \(remaining) more bytes buffered]" : "; end of output]"))
        return lines.joined(separator: "\n")
    }
}
