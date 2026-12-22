import Foundation
import ToolCore

/// One debug session: a DAP connection, the adapter process, and the state
/// derived from the adapter's events.
actor DebugSession {
    nonisolated let descriptor: SessionDescriptor
    let connection: DAPConnection
    private let process: SpawnedProcess?
    private let watchdog: Watchdog?

    private(set) var status: SessionStatus = .starting
    private(set) var version = 0
    private(set) var capabilities: [String: JSONValue] = [:]
    private(set) var lastActivity = Date()
    private(set) var isClosed = false
    private(set) var endNote: String?
    private(set) var debuggeePID: Int32?
    private var exitCode: Int?
    private var initializedSeen = false
    private var launchResult: Result<Void, Error>?
    private var output = OutputBuffer()
    private var reportedOutputOffset = 0
    var sourceFiles: [SourceFileBreakpoints] = []
    var sourceSyncBusy = false
    var sourceSyncWaiters: [CheckedContinuation<Void, Never>] = []
    var functionBreakpoints: [FunctionBreakpoint] = []
    var exceptionFilters: [String] = []
    private var knownThreads: Set<Int> = []
    private var lastStoppedThread: Int?
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextWaiter = 0

    init(descriptor: SessionDescriptor, connection: DAPConnection, process: SpawnedProcess?, watchdog: Watchdog?) {
        self.descriptor = descriptor
        self.connection = connection
        self.process = process
        self.watchdog = watchdog
    }

    nonisolated var id: String { descriptor.id }
    var adapterPID: Int32? { process?.pid }
    var isLive: Bool { !isClosed }

    func touch() {
        lastActivity = Date()
    }

    func idleSeconds(now: Date = Date()) -> Double {
        now.timeIntervalSince(lastActivity)
    }

    func capability(_ name: String) -> Bool {
        capabilities[name]?.boolValue ?? false
    }

    var declaredExceptionFilters: [(filter: String, label: String)] {
        (capabilities["exceptionBreakpointFilters"]?.arrayValue ?? []).compactMap { entry in
            guard let filter = entry["filter"]?.stringValue else { return nil }
            return (filter, entry["label"]?.stringValue ?? filter)
        }
    }

    // MARK: - Start-up

    /// Runs the DAP start sequence: `initialize`, `launch` or `attach`, the
    /// initial breakpoints once the adapter is `initialized`, then
    /// `configurationDone`, so breakpoints are in place before the program runs.
    func begin(
        request: String,
        arguments: [String: JSONValue],
        breakpoints: BreakpointRequest,
        budgetSeconds: Double = DebugLimits.setupBudgetSeconds
    ) async throws {
        let deadline = Date().addingTimeInterval(budgetSeconds)
        await connection.start(
            onEvent: { [weak self] name, body in await self?.handle(event: name, body: body) },
            onClose: { [weak self] in await self?.connectionClosed() }
        )
        if let process {
            let stream = process.stderr
            Task { [weak self] in
                for await chunk in stream {
                    await self?.appendOutput(category: "adapter", text: String(decoding: chunk, as: UTF8.self))
                }
            }
        }
        let initializeBody = try await connection.request(
            "initialize", AdapterArguments.initialize(kind: descriptor.adapter.kind),
            timeout: min(DebugLimits.requestTimeoutSeconds, budgetSeconds)
        )
        merge(capabilities: initializeBody)

        // The launch request is on the wire before any configuration request;
        // its answer may come only after `configurationDone`.
        await connection.post(request, .object(arguments), timeout: max(deadline.timeIntervalSinceNow, 1)) { [weak self] result in
            Task { await self?.setLaunchResult(result.map { _ in () }) }
        }

        // Adapters send `initialized` either right after `initialize` or once
        // `launch`/`attach` was received; some answer the launch first.
        while !initializedSeen, launchResult == nil, Date() < deadline, !isEnded {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if case let .failure(error)? = launchResult { throw error }
        if !initializedSeen, launchResult == nil, !isEnded {
            throw DebugToolsError.transport(
                "the adapter did not become ready (no 'initialized' event) within \(Int(budgetSeconds)) s."
            )
        }
        if initializedSeen {
            if !breakpoints.isEmpty {
                try await apply(breakpoints)
            }
            if capability("supportsConfigurationDoneRequest") {
                _ = try await connection.request("configurationDone", timeout: max(min(deadline.timeIntervalSinceNow, 15), 1))
            }
        }
        while launchResult == nil, Date() < deadline, !isEnded {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if case let .failure(error)? = launchResult { throw error }
        if launchResult == nil, !isEnded {
            throw DebugToolsError.transport("the adapter did not answer \(request) within \(Int(budgetSeconds)) s.")
        }
        if status == .starting { status = .running }
    }

    private func setLaunchResult(_ result: Result<Void, Error>) {
        launchResult = result
    }

    var isEnded: Bool {
        if case .ended = status { return true }
        return false
    }

    private func merge(capabilities body: JSONValue?) {
        for (key, value) in body?.objectValue ?? [:] { capabilities[key] = value }
    }

    // MARK: - Events

    func handle(event name: String, body: JSONValue?) {
        switch name {
        case "initialized":
            initializedSeen = true
        case "stopped":
            guard !isEnded else { return }
            let info = StopInfo(
                reason: body?["reason"]?.stringValue ?? "unknown",
                description: body?["description"]?.stringValue,
                text: body?["text"]?.stringValue,
                threadId: body?["threadId"]?.intValue,
                hitBreakpointIds: (body?["hitBreakpointIds"]?.arrayValue ?? []).compactMap(\.intValue)
            )
            if let threadId = info.threadId {
                lastStoppedThread = threadId
                knownThreads.insert(threadId)
            }
            status = .stopped(info)
            bump()
        case "thread":
            guard let threadId = body?["threadId"]?.intValue else { return }
            if body?["reason"]?.stringValue == "exited" {
                knownThreads.remove(threadId)
                if lastStoppedThread == threadId { lastStoppedThread = nil }
            } else {
                knownThreads.insert(threadId)
            }
        case "continued":
            if case .stopped = status { status = .running }
        case "exited":
            exitCode = body?["exitCode"]?.intValue
            status = .ended(exitCode: exitCode)
            bump()
            scheduleTeardown(after: 1.0)
        case "terminated":
            if !isEnded {
                status = .ended(exitCode: exitCode)
                bump()
            }
            scheduleTeardown(after: 0.3)
        case "output":
            let category = body?["category"]?.stringValue ?? "console"
            guard category != "telemetry", let text = body?["output"]?.stringValue else { return }
            appendOutput(category: category, text: text)
        case "breakpoint":
            if let breakpoint = body?["breakpoint"] { update(breakpoint: breakpoint) }
        case "process":
            if let pid = body?["systemProcessId"]?.intValue, pid > 1 { debuggeePID = Int32(pid) }
        case "capabilities":
            merge(capabilities: body?["capabilities"])
        default:
            break
        }
    }

    private func connectionClosed() {
        guard !isEnded else { return }
        endNote = "the adapter closed the connection"
        status = .ended(exitCode: exitCode)
        bump()
        scheduleTeardown(after: 0)
    }

    private func appendOutput(category: String, text: String) {
        output.append(category: category, text: text)
    }

    private func scheduleTeardown(after seconds: Double) {
        Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
            await self?.close(terminateDebuggee: nil)
        }
    }

    private func bump() {
        version += 1
        let pending = waiters
        waiters.removeAll()
        for waiter in pending.values { waiter.resume() }
    }

    // MARK: - Waiting

    /// Waits until a stop or the end of the program is observed after
    /// `version`, or until `timeout` expires. Never throws: on expiry the
    /// caller reports the current state. Returns true when something happened.
    func waitForStopOrEnd(after baseline: Int, timeout: Double) async -> Bool {
        if version > baseline { return await settleExitCode() }
        guard timeout > 0 else { return false }
        let waiterID = nextWaiter
        nextWaiter += 1
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters[waiterID] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(timeout * 1000)))
                await self?.expireWaiter(waiterID)
            }
        }
        guard version > baseline else { return false }
        return await settleExitCode()
    }

    private func expireWaiter(_ waiterID: Int) {
        waiters.removeValue(forKey: waiterID)?.resume()
    }

    /// `terminated` can precede `exited`: give the exit code a moment to arrive.
    private func settleExitCode() async -> Bool {
        var attempts = 0
        while isEnded, exitCode == nil, endNote == nil, !isClosed, attempts < 25 {
            try? await Task.sleep(for: .milliseconds(20))
            attempts += 1
        }
        if isEnded { status = .ended(exitCode: exitCode) }
        return true
    }

    // MARK: - Execution control

    private func requireStopped(_ action: String) throws -> StopInfo {
        switch status {
        case let .stopped(info): return info
        case .ended: throw DebugToolsError.invalidState("Session \(id) has ended; \(action) is not possible.")
        case .running, .starting:
            throw DebugToolsError.invalidState(
                "Session \(id) is running; \(action) needs a stopped program. Use debug.wait or debug.pause."
            )
        }
    }

    func requireActive(_ action: String) throws {
        if isEnded || isClosed {
            throw DebugToolsError.invalidState("Session \(id) has ended; \(action) is not possible.")
        }
    }

    private func resolveThread(_ threadId: Int?) async throws -> Int {
        if let threadId { return threadId }
        return try await defaultThreadID()
    }

    func defaultThreadID() async throws -> Int {
        if case let .stopped(info) = status, let threadId = info.threadId { return threadId }
        guard let first = try await threads().first else {
            throw DebugToolsError.invalidState("Session \(id) reports no threads.")
        }
        return first.id
    }

    /// Resumes and returns the state version to wait on.
    func resume(threadId: Int?) async throws -> Int {
        let previous = try requireStopped("continue")
        let thread = try await resolveThread(threadId)
        let baseline = version
        status = .running
        do {
            _ = try await connection.request("continue", .object(["threadId": .int(thread)]))
        } catch {
            if status == .running, version == baseline { status = .stopped(previous) }
            throw error
        }
        return baseline
    }

    func step(_ kind: String, threadId: Int?, granularity: String?) async throws -> Int {
        let previous = try requireStopped("step")
        let thread = try await resolveThread(threadId)
        let command: String
        switch kind {
        case "into": command = "stepIn"
        case "out": command = "stepOut"
        default: command = "next"
        }
        var arguments: [String: JSONValue] = ["threadId": .int(thread)]
        if let granularity {
            guard capability("supportsSteppingGranularity") else {
                throw DebugToolsError.unsupported("The \(descriptor.adapter.kind.rawValue) adapter does not support step granularity.")
            }
            arguments["granularity"] = .string(granularity)
        }
        let baseline = version
        status = .running
        do {
            _ = try await connection.request(command, .object(arguments))
        } catch {
            if status == .running, version == baseline { status = .stopped(previous) }
            throw error
        }
        return baseline
    }

    func pause(threadId: Int?) async throws -> Int {
        try requireActive("pause")
        if case .stopped = status {
            throw DebugToolsError.invalidState("Session \(id) is already stopped.")
        }
        // Some adapters (gdb) refuse `threads` while the program runs: use a
        // thread seen earlier and ask the adapter only as a last resort.
        let thread: Int
        if let known = threadId ?? lastStoppedThread ?? knownThreads.min() {
            thread = known
        } else {
            thread = (try? await threads())?.first?.id ?? 1
        }
        let baseline = version
        _ = try await connection.request("pause", .object(["threadId": .int(thread)]))
        return baseline
    }

    // MARK: - Inspection

    func threads() async throws -> [(id: Int, name: String)] {
        try requireActive("listing threads")
        let body = try await connection.request("threads")
        return (body["threads"]?.arrayValue ?? []).compactMap { thread in
            guard let id = thread["id"]?.intValue else { return nil }
            return (id, thread["name"]?.stringValue ?? "")
        }
    }

    func stack(threadId: Int?, startFrame: Int, levels: Int) async throws -> (frames: [StackFrameInfo], total: Int?) {
        _ = try requireStopped("reading the stack")
        let thread = try await resolveThread(threadId)
        let body = try await connection.request("stackTrace", .object([
            "threadId": .int(thread), "startFrame": .int(startFrame), "levels": .int(levels)
        ]))
        let frames = (body["stackFrames"]?.arrayValue ?? []).compactMap { frame -> StackFrameInfo? in
            guard let id = frame["id"]?.intValue else { return nil }
            return StackFrameInfo(
                id: id,
                name: frame["name"]?.stringValue ?? "?",
                path: frame["source"]?["path"]?.stringValue ?? frame["source"]?["name"]?.stringValue,
                line: frame["source"] == nil ? nil : frame["line"]?.intValue
            )
        }
        return (Array(frames.prefix(levels)), body["totalFrames"]?.intValue)
    }

    /// Resolves a frame id from an explicit id or a frame index on a thread.
    func frameID(explicit: Int?, index: Int?, threadId: Int?) async throws -> Int {
        if let explicit { return explicit }
        let position = max(index ?? 0, 0)
        let frames = try await stack(threadId: threadId, startFrame: position, levels: 1).frames
        guard let frame = frames.first else {
            throw DebugToolsError.invalidState("Session \(id) has no stack frame #\(position).")
        }
        return frame.id
    }

    func scopes(frameId: Int) async throws -> [(name: String, reference: Int, expensive: Bool)] {
        _ = try requireStopped("reading scopes")
        let body = try await connection.request("scopes", .object(["frameId": .int(frameId)]))
        return (body["scopes"]?.arrayValue ?? []).compactMap { scope in
            guard let reference = scope["variablesReference"]?.intValue else { return nil }
            // Registers are listed on request only, like scopes the adapter marks expensive.
            let expensive = scope["expensive"]?.boolValue ?? false || scope["presentationHint"]?.stringValue == "registers"
            return (scope["name"]?.stringValue ?? "scope", reference, expensive)
        }
    }

    func variables(reference: Int) async throws -> [VariableInfo] {
        _ = try requireStopped("reading variables")
        let body = try await connection.request("variables", .object(["variablesReference": .int(reference)]))
        return (body["variables"]?.arrayValue ?? []).map { variable in
            VariableInfo(
                name: variable["name"]?.stringValue ?? "?",
                value: variable["value"]?.stringValue ?? "",
                type: variable["type"]?.stringValue,
                reference: variable["variablesReference"]?.intValue ?? 0
            )
        }
    }

    func evaluate(expression: String, frameId: Int?, context: String) async throws -> VariableInfo {
        try requireActive("evaluate")
        if context == "hover", !capability("supportsEvaluateForHovers") {
            throw DebugToolsError.unsupported("The \(descriptor.adapter.kind.rawValue) adapter does not support the hover context.")
        }
        var arguments: [String: JSONValue] = ["expression": .string(expression), "context": .string(context)]
        if let frameId { arguments["frameId"] = .int(frameId) }
        let body = try await connection.request("evaluate", .object(arguments), timeout: 30)
        return VariableInfo(
            name: expression,
            value: body["result"]?.stringValue ?? "",
            type: body["type"]?.stringValue,
            reference: body["variablesReference"]?.intValue ?? 0
        )
    }

    func setVariable(reference: Int, name: String, value: String) async throws -> VariableInfo {
        _ = try requireStopped("setVariable")
        guard capability("supportsSetVariable") else {
            throw DebugToolsError.unsupported("The \(descriptor.adapter.kind.rawValue) adapter does not support setVariable.")
        }
        let body = try await connection.request("setVariable", .object([
            "variablesReference": .int(reference), "name": .string(name), "value": .string(value)
        ]))
        return VariableInfo(
            name: name,
            value: body["value"]?.stringValue ?? value,
            type: body["type"]?.stringValue,
            reference: body["variablesReference"]?.intValue ?? 0
        )
    }

    // MARK: - Output

    func readOutput(from offset: Int?, categories: Set<String>?, maxBytes: Int, maxLines: Int) -> OutputBuffer.Slice {
        let slice = output.read(
            from: offset ?? reportedOutputOffset, categories: categories, maxBytes: maxBytes, maxLines: maxLines
        )
        if offset == nil { reportedOutputOffset = slice.nextOffset }
        return slice
    }

    /// Program output not yet shown in a state summary, as a short tail.
    func takeNewProgramOutput(maxBytes: Int = 2_000, maxLines: Int = 20) -> (text: String, more: Bool, nextOffset: Int) {
        let slice = output.read(
            from: reportedOutputOffset, categories: ["stdout", "stderr"], maxBytes: maxBytes, maxLines: maxLines
        )
        reportedOutputOffset = slice.nextOffset
        return (slice.text, slice.nextOffset < slice.endOffset, slice.nextOffset)
    }

    // MARK: - Teardown

    /// Disconnects and makes sure no process started for this session
    /// survives. `terminateDebuggee` defaults to true for launch and false for
    /// attach. Idempotent.
    func close(terminateDebuggee: Bool?) async {
        guard !isClosed else { return }
        isClosed = true
        let launched = descriptor.mode == .launch
        let terminate = terminateDebuggee ?? launched

        // Snapshot before `disconnect`: helpers that left the adapter's process
        // group (macOS `debugserver --setsid`) are re-parented to pid 1 once
        // the adapter exits and could no longer be found.
        var victims: [Int32] = []
        if let process, process.isRunning {
            victims = ProcessTree.descendants(of: process.pid)
        }
        if launched, terminate, let debuggeePID, !victims.contains(debuggeePID), ProcessTree.isAlive(debuggeePID) {
            victims.append(debuggeePID)
        }

        if await !connection.isClosed {
            var arguments: [String: JSONValue] = [:]
            if capability("supportTerminateDebuggee") { arguments["terminateDebuggee"] = .bool(terminate) }
            _ = try? await connection.request("disconnect", .object(arguments), timeout: 3)
        }
        await connection.close()

        if let process {
            _ = await process.waitForExit(timeout: 2)
            if launched, !terminate {
                // The caller asked to leave a launched program alive: only the adapter itself goes.
                if process.isRunning { ProcessTree.terminate(group: nil, pids: [process.pid], graceSeconds: 1) }
            } else {
                let pids = (process.isRunning ? [process.pid] : []) + victims.filter(ProcessTree.isAlive)
                ProcessTree.terminate(group: process.pid, pids: pids, graceSeconds: 1.5)
            }
            watchdog?.unregister(process.pid)
        } else if launched, terminate, !victims.isEmpty {
            ProcessTree.terminate(group: nil, pids: victims, graceSeconds: 1.5)
        }

        if !isEnded {
            endNote = endNote ?? "the session was closed"
            status = .ended(exitCode: exitCode)
        }
        bump()
    }
}
