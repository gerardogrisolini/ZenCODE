import Foundation
import ToolCore

/// Bounded log of program and adapter output with absolute byte offsets, so a
/// caller can page through it even after old entries were dropped.
struct OutputBuffer: Sendable {
    struct Entry: Sendable {
        let offset: Int
        let category: String
        let text: String
    }

    struct Slice: Sendable, Equatable {
        var text: String
        var nextOffset: Int
        var firstAvailableOffset: Int
        var endOffset: Int
        /// True when `offset` pointed at output that was already dropped.
        var skippedDropped: Bool
    }

    let capacity: Int
    private(set) var entries: [Entry] = []
    private(set) var endOffset = 0
    private var storedBytes = 0

    init(capacity: Int = DebugLimits.outputBufferBytes) {
        self.capacity = capacity
    }

    var firstAvailableOffset: Int { entries.first?.offset ?? endOffset }

    mutating func append(category: String, text: String) {
        guard !text.isEmpty else { return }
        var text = text
        if text.utf8.count > capacity {
            text = String(decoding: Array(text.utf8.suffix(capacity)), as: UTF8.self)
        }
        let size = text.utf8.count
        entries.append(Entry(offset: endOffset, category: category, text: text))
        endOffset += size
        storedBytes += size
        while storedBytes > capacity, entries.count > 1 {
            storedBytes -= entries.removeFirst().text.utf8.count
        }
    }

    /// Output from `offset`, limited in bytes and lines. A `[category]` header
    /// line marks every change of category; headers do not consume offsets.
    func read(from offset: Int, categories: Set<String>? = nil, maxBytes: Int, maxLines: Int) -> Slice {
        let start = max(offset, 0)
        var slice = Slice(
            text: "", nextOffset: max(start, firstAvailableOffset), firstAvailableOffset: firstAvailableOffset,
            endOffset: endOffset, skippedDropped: start < firstAvailableOffset
        )
        var usedBytes = 0
        var usedLines = 0
        var lastCategory: String?
        for entry in entries {
            let size = entry.text.utf8.count
            guard entry.offset + size > start else { continue }
            guard categories?.contains(entry.category) ?? true else {
                slice.nextOffset = entry.offset + size
                continue
            }
            var text = Substring(entry.text)
            var entryStart = entry.offset
            if start > entry.offset {
                let bytes = Array(entry.text.utf8.dropFirst(start - entry.offset))
                text = Substring(String(decoding: bytes, as: UTF8.self))
                entryStart = start
            }
            let (piece, complete) = Self.prefix(text, maxBytes: maxBytes - usedBytes, maxLines: maxLines - usedLines)
            if !piece.isEmpty {
                if lastCategory != entry.category {
                    if !slice.text.isEmpty, !slice.text.hasSuffix("\n") { slice.text += "\n" }
                    slice.text += "[\(entry.category)]\n"
                    lastCategory = entry.category
                }
                slice.text += piece
                usedBytes += piece.utf8.count
                usedLines += piece.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
            }
            slice.nextOffset = entryStart + piece.utf8.count
            if !complete { break }
        }
        return slice
    }

    /// The longest prefix within both budgets, cut at a character boundary.
    private static func prefix(_ text: Substring, maxBytes: Int, maxLines: Int) -> (String, complete: Bool) {
        var result = ""
        var bytes = 0
        var lines = 0
        for character in text {
            let size = String(character).utf8.count
            if bytes + size > maxBytes || lines >= maxLines { return (result, false) }
            result.append(character)
            bytes += size
            if character == "\n" { lines += 1 }
        }
        return (result, true)
    }
}

struct StopInfo: Sendable, Equatable {
    var reason: String
    var description: String?
    var text: String?
    var threadId: Int?
    var hitBreakpointIds: [Int] = []
}

enum SessionStatus: Sendable, Equatable {
    case starting
    case running
    case stopped(StopInfo)
    case ended(exitCode: Int?)

    var label: String {
        switch self {
        case .starting: return "starting"
        case .running: return "running"
        case .stopped: return "stopped"
        case .ended: return "ended"
        }
    }
}

struct SourceBreakpoint: Sendable, Equatable {
    var line: Int
    var condition: String?
    var hitCondition: String?
    var logMessage: String?
    var id: Int?
    var verified: Bool?
    var actualLine: Int?
    var message: String?
    /// The alias of the file the adapter verified the breakpoint with, when
    /// it is not the path the breakpoint was set with.
    var resolvedPath: String?
    /// What the adapter answered for each alias of the file the breakpoint
    /// was sent with, in alias order. `id`, `verified`, `actualLine` and
    /// `message` above summarise them as one logical breakpoint.
    var aliasStates: [BreakpointAliasState] = []

    /// The alias that defines the logical state: the first verified one,
    /// otherwise the first the breakpoint was sent with.
    var primaryState: BreakpointAliasState? {
        aliasStates.first { $0.verified == true } ?? aliasStates.first
    }

    var verifiedAlias: String? { aliasStates.first { $0.verified == true }?.path }

    mutating func summarise(displayPath: String) {
        let primary = primaryState
        id = primary?.id
        verified = primary?.verified
        actualLine = primary?.line
        message = primary?.message
        resolvedPath = primary?.verified == true && primary?.path != displayPath ? primary?.path : nil
    }
}

/// The adapter's answer for a source breakpoint under one path of its file.
struct BreakpointAliasState: Sendable, Equatable {
    var path: String
    var id: Int?
    var verified: Bool?
    var line: Int?
    var message: String?
}

/// One source file with breakpoints: the path the user named it with and
/// every path that names the same file.
struct SourceFileBreakpoints: Sendable, Equatable {
    var path: String
    var aliases: [String]
    var breakpoints: [SourceBreakpoint] = []
}

struct FunctionBreakpoint: Sendable, Equatable {
    var name: String
    var condition: String?
    var hitCondition: String?
    var id: Int?
    var verified: Bool?
    var message: String?
}

/// Breakpoints requested in one call (`debug.start` or `debug.breakpoints`).
struct BreakpointRequest: Sendable, Equatable {
    var source: [(file: String, breakpoint: SourceBreakpoint)] = []
    var functions: [FunctionBreakpoint] = []
    var exceptionFilters: [String]?

    var isEmpty: Bool { source.isEmpty && functions.isEmpty && exceptionFilters == nil }

    static func == (lhs: BreakpointRequest, rhs: BreakpointRequest) -> Bool {
        lhs.source.map(\.file) == rhs.source.map(\.file) && lhs.source.map(\.breakpoint) == rhs.source.map(\.breakpoint)
            && lhs.functions == rhs.functions && lhs.exceptionFilters == rhs.exceptionFilters
    }
}

struct StackFrameInfo: Sendable, Equatable {
    var id: Int
    var name: String
    var path: String?
    var line: Int?

    var location: String {
        guard let path else { return "<no source>" }
        return line.map { "\(path):\($0)" } ?? path
    }
}

struct VariableInfo: Sendable, Equatable {
    var name: String
    var value: String
    var type: String?
    var reference: Int
}

struct SessionDescriptor: Sendable {
    enum Mode: String, Sendable { case launch, attach }

    let id: String
    let adapter: ResolvedAdapter
    let mode: Mode
    let program: String?
    let createdAt: Date
}

/// One debug session: a DAP connection, the adapter process, and the state
/// derived from the adapter's events.
actor DebugSession {
    nonisolated let descriptor: SessionDescriptor
    private let connection: DAPConnection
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
    private var sourceFiles: [SourceFileBreakpoints] = []
    private var sourceSyncBusy = false
    private var sourceSyncWaiters: [CheckedContinuation<Void, Never>] = []
    private var functionBreakpoints: [FunctionBreakpoint] = []
    private var exceptionFilters: [String] = []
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

    private var isEnded: Bool {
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

    private func requireActive(_ action: String) throws {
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

    // MARK: - Breakpoints

    var breakpointSnapshot: (source: [String: [SourceBreakpoint]], functions: [FunctionBreakpoint], exceptions: [String]) {
        var source: [String: [SourceBreakpoint]] = [:]
        for file in sourceFiles { source[file.path] = file.breakpoints }
        return (source, functionBreakpoints, exceptionFilters)
    }

    /// The aliases each file with breakpoints is known to the adapter by.
    var sourceFileAliases: [String: [String]] {
        var result: [String: [String]] = [:]
        for file in sourceFiles { result[file.path] = file.aliases }
        return result
    }

    /// Index of the entry for `file` (a lexical path): the entry set with
    /// that path, or with any other path of the same file.
    private func sourceFileIndex(_ file: String, aliases: [String]) -> Int? {
        sourceFiles.firstIndex { $0.path == file }
            ?? sourceFiles.firstIndex { entry in entry.aliases.contains { aliases.contains($0) } }
    }

    /// Adds or replaces breakpoints, then synchronises every touched file.
    func apply(_ request: BreakpointRequest) async throws {
        try requireActive("setting breakpoints")
        var touched: [String] = []
        for (file, breakpoint) in request.source {
            if breakpoint.condition != nil, !capability("supportsConditionalBreakpoints") {
                throw unsupportedBreakpoint("conditional breakpoints")
            }
            if breakpoint.hitCondition != nil, !capability("supportsHitConditionalBreakpoints") {
                throw unsupportedBreakpoint("hit-count breakpoints")
            }
            if breakpoint.logMessage != nil, !capability("supportsLogPoints") {
                throw unsupportedBreakpoint("logpoints")
            }
            let aliases = SourcePaths.aliases(of: file)
            let index: Int
            if let existing = sourceFileIndex(file, aliases: aliases) {
                index = existing
                for alias in aliases where !sourceFiles[index].aliases.contains(alias) {
                    sourceFiles[index].aliases.append(alias)
                }
            } else {
                sourceFiles.append(SourceFileBreakpoints(path: file, aliases: aliases))
                index = sourceFiles.count - 1
            }
            var list = sourceFiles[index].breakpoints
            list.removeAll { $0.line == breakpoint.line }
            list.append(breakpoint)
            sourceFiles[index].breakpoints = list.sorted { $0.line < $1.line }
            let path = sourceFiles[index].path
            if !touched.contains(path) { touched.append(path) }
        }
        if !request.functions.isEmpty {
            guard capability("supportsFunctionBreakpoints") else { throw unsupportedBreakpoint("function breakpoints") }
            for function in request.functions {
                functionBreakpoints.removeAll { $0.name == function.name }
                functionBreakpoints.append(function)
            }
        }
        if let filters = request.exceptionFilters {
            let declared = declaredExceptionFilters.map(\.filter)
            let unknown = filters.filter { !declared.contains($0) }
            guard unknown.isEmpty else {
                throw DebugToolsError.invalidArgument(
                    "unknown exception filters \(unknown.joined(separator: ", ")). The adapter declares: "
                        + (declared.isEmpty ? "none" : declared.joined(separator: ", ")) + "."
                )
            }
            exceptionFilters = filters
        }
        for file in touched { try await syncSource(file) }
        if !request.functions.isEmpty { try await syncFunctions() }
        if request.exceptionFilters != nil { try await syncExceptions() }
    }

    /// Removes breakpoints. With no selector, removes everything.
    func clear(file: String?, line: Int?, function: String?, exceptions: Bool, all: Bool) async throws {
        try requireActive("clearing breakpoints")
        if all {
            for path in sourceFiles.map(\.path) {
                if let index = sourceFiles.firstIndex(where: { $0.path == path }) { sourceFiles[index].breakpoints = [] }
                try await syncSource(path)
            }
            sourceFiles.removeAll()
            if !functionBreakpoints.isEmpty {
                functionBreakpoints.removeAll()
                try await syncFunctions()
            }
            if !exceptionFilters.isEmpty {
                exceptionFilters.removeAll()
                try await syncExceptions()
            }
            return
        }
        if let file {
            if let index = sourceFileIndex(file, aliases: SourcePaths.aliases(of: file)) {
                let path = sourceFiles[index].path
                if let line {
                    sourceFiles[index].breakpoints.removeAll { $0.line == line || $0.actualLine == line }
                } else {
                    sourceFiles[index].breakpoints.removeAll()
                }
                try await syncSource(path)
                sourceFiles.removeAll { $0.path == path && $0.breakpoints.isEmpty }
            } else {
                // Nothing recorded for this file: still tell the adapter, as before.
                _ = try await sendSourceBreakpoints(file, [])
            }
        }
        if let function {
            functionBreakpoints.removeAll { $0.name == function }
            try await syncFunctions()
        }
        if exceptions {
            exceptionFilters.removeAll()
            try await syncExceptions()
        }
    }

    private func unsupportedBreakpoint(_ what: String) -> DebugToolsError {
        .unsupported("The \(descriptor.adapter.kind.rawValue) adapter does not support \(what).")
    }

    /// Sends the breakpoints of one file to the adapter under every alias of
    /// the file, so the adapter resolves the one its debug symbols record.
    /// A breakpoint already verified under an alias is sent only under that
    /// one; when several aliases verify the same breakpoint, one is kept, so
    /// a logical breakpoint never stops (or logs) twice.
    private func syncSource(_ path: String) async throws {
        await acquireSourceSync()
        defer { releaseSourceSync() }
        for attempt in 0 ..< 2 {
            guard let entry = sourceFiles.first(where: { $0.path == path }) else { return }
            let known = Dictionary(entry.breakpoints.map { ($0.line, $0.verifiedAlias) }, uniquingKeysWith: { first, _ in first })
            for alias in entry.aliases {
                guard let current = sourceFiles.first(where: { $0.path == path }) else { return }
                let list = current.breakpoints.filter { breakpoint in
                    guard let verifiedAlias = known[breakpoint.line] ?? nil else { return true }
                    return verifiedAlias == alias
                }
                let results = try await sendSourceBreakpoints(alias, list)
                record(results, for: list.map(\.line), alias: alias, path: path)
            }
            // A breakpoint that lost its verification is offered again under every alias.
            let lost = sourceFiles.first { $0.path == path }?.breakpoints.contains { breakpoint in
                (known[breakpoint.line] ?? nil) != nil && breakpoint.verifiedAlias == nil
            } ?? false
            if attempt == 0, !lost { break }
        }
        try await withdrawDuplicates(path)
    }

    /// Keeps a breakpoint that several aliases verified under the first of
    /// them only. The caller holds the source synchronisation.
    private func withdrawDuplicates(_ path: String) async throws {
        guard let entry = sourceFiles.first(where: { $0.path == path }) else { return }
        for alias in entry.aliases {
            guard let current = sourceFiles.first(where: { $0.path == path }) else { return }
            let sent = current.breakpoints.filter { breakpoint in breakpoint.aliasStates.contains { $0.path == alias } }
            let kept = sent.filter { breakpoint in
                breakpoint.verifiedAlias == alias || breakpoint.aliasStates.first { $0.path == alias }?.verified != true
            }
            guard kept.count != sent.count else { continue }
            let results = try await sendSourceBreakpoints(alias, kept)
            record(results, for: kept.map(\.line), alias: alias, path: path)
        }
    }

    /// Same clean-up when the aliases were verified later, by `breakpoint`
    /// events (gdb resolves pending breakpoints once the symbols are loaded).
    private func withdrawDuplicatesAfterEvent(_ path: String) async {
        await acquireSourceSync()
        defer { releaseSourceSync() }
        guard !isEnded, !isClosed else { return }
        try? await withdrawDuplicates(path)
    }

    /// Source synchronisations run one at a time: each spans several
    /// requests, and the actor is re-entrant while it waits for the answers.
    private func acquireSourceSync() async {
        guard sourceSyncBusy else {
            sourceSyncBusy = true
            return
        }
        await withCheckedContinuation { sourceSyncWaiters.append($0) }
    }

    private func releaseSourceSync() {
        if sourceSyncWaiters.isEmpty {
            sourceSyncBusy = false
        } else {
            sourceSyncWaiters.removeFirst().resume()
        }
    }

    private func sendSourceBreakpoints(_ file: String, _ list: [SourceBreakpoint]) async throws -> [JSONValue] {
        let payload: [JSONValue] = list.map { breakpoint in
            var object: [String: JSONValue] = ["line": .int(breakpoint.line)]
            if let condition = breakpoint.condition { object["condition"] = .string(condition) }
            if let hitCondition = breakpoint.hitCondition { object["hitCondition"] = .string(hitCondition) }
            if let logMessage = breakpoint.logMessage { object["logMessage"] = .string(logMessage) }
            return .object(object)
        }
        let body = try await connection.request("setBreakpoints", .object([
            "source": .object(["path": .string(file), "name": .string((file as NSString).lastPathComponent)]),
            "breakpoints": .array(payload),
            "lines": .array(list.map { .int($0.line) }),
            "sourceModified": .bool(false)
        ]))
        return body["breakpoints"]?.arrayValue ?? []
    }

    /// Stores the adapter's answer for `alias`: the breakpoints on `lines`
    /// get the matching result, every other breakpoint of the file is no
    /// longer set under that alias.
    private func record(_ results: [JSONValue], for lines: [Int], alias: String, path: String) {
        guard let fileIndex = sourceFiles.firstIndex(where: { $0.path == path }) else { return }
        for index in sourceFiles[fileIndex].breakpoints.indices {
            var breakpoint = sourceFiles[fileIndex].breakpoints[index]
            let position = lines.firstIndex(of: breakpoint.line)
            let existing = breakpoint.aliasStates.firstIndex { $0.path == alias }
            if let position {
                let result = position < results.count ? results[position] : nil
                let state = BreakpointAliasState(
                    path: alias,
                    id: result?["id"]?.intValue,
                    verified: result?["verified"]?.boolValue,
                    line: result?["line"]?.intValue,
                    message: result?["message"]?.stringValue
                )
                if let existing { breakpoint.aliasStates[existing] = state } else { breakpoint.aliasStates.append(state) }
            } else if let existing {
                breakpoint.aliasStates.remove(at: existing)
            }
            breakpoint.summarise(displayPath: path)
            sourceFiles[fileIndex].breakpoints[index] = breakpoint
        }
    }

    private func syncFunctions() async throws {
        let payload: [JSONValue] = functionBreakpoints.map { breakpoint in
            var object: [String: JSONValue] = ["name": .string(breakpoint.name)]
            if let condition = breakpoint.condition { object["condition"] = .string(condition) }
            if let hitCondition = breakpoint.hitCondition { object["hitCondition"] = .string(hitCondition) }
            return .object(object)
        }
        let body = try await connection.request("setFunctionBreakpoints", .object(["breakpoints": .array(payload)]))
        let results = body["breakpoints"]?.arrayValue ?? []
        for index in functionBreakpoints.indices where index < results.count {
            functionBreakpoints[index].id = results[index]["id"]?.intValue
            functionBreakpoints[index].verified = results[index]["verified"]?.boolValue
            functionBreakpoints[index].message = results[index]["message"]?.stringValue
        }
    }

    private func syncExceptions() async throws {
        _ = try await connection.request(
            "setExceptionBreakpoints", .object(["filters": .array(exceptionFilters.map { .string($0) })])
        )
    }

    /// Applies a `breakpoint` event (for example a pending breakpoint resolved
    /// when a library is loaded).
    private func update(breakpoint: JSONValue) {
        guard let id = breakpoint["id"]?.intValue else { return }
        for fileIndex in sourceFiles.indices {
            for index in sourceFiles[fileIndex].breakpoints.indices {
                guard let stateIndex = sourceFiles[fileIndex].breakpoints[index].aliasStates.firstIndex(where: { $0.id == id })
                else { continue }
                var updated = sourceFiles[fileIndex].breakpoints[index]
                if let verified = breakpoint["verified"]?.boolValue { updated.aliasStates[stateIndex].verified = verified }
                if let line = breakpoint["line"]?.intValue { updated.aliasStates[stateIndex].line = line }
                if let message = breakpoint["message"]?.stringValue {
                    updated.aliasStates[stateIndex].message = message
                } else if breakpoint["verified"]?.boolValue == true {
                    // The message explained why it was not verified.
                    updated.aliasStates[stateIndex].message = nil
                }
                let path = sourceFiles[fileIndex].path
                updated.summarise(displayPath: path)
                sourceFiles[fileIndex].breakpoints[index] = updated
                if updated.aliasStates.count(where: { $0.verified == true }) > 1 {
                    Task { await withdrawDuplicatesAfterEvent(path) }
                }
                return
            }
        }
        if let index = functionBreakpoints.firstIndex(where: { $0.id == id }) {
            if let verified = breakpoint["verified"]?.boolValue { functionBreakpoints[index].verified = verified }
        }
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
