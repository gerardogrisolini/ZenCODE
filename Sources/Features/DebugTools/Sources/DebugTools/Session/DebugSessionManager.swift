import Foundation
import ToolCore

/// A started adapter: the DAP byte pipe and, when this process spawned it, the child.
struct AdapterLaunch: Sendable {
    let transport: any DAPTransport
    let process: SpawnedProcess?
}

typealias AdapterLauncher = @Sendable (
    _ adapter: ResolvedAdapter, _ environment: [String: String], _ workingDirectory: String
) async throws -> AdapterLaunch

enum LiveAdapterLauncher {
    static let launch: AdapterLauncher = { adapter, environment, workingDirectory in
        switch adapter.transport {
        case .stdio:
            let process = try ProcessSpawner.spawn(
                executable: adapter.executable, arguments: adapter.arguments,
                environment: environment, workingDirectory: workingDirectory
            )
            return AdapterLaunch(transport: StdioDAPTransport(process: process), process: process)
        case let .tcp(host, fixedPort):
            let address = try LoopbackPolicy.validate(host)
            let port = try fixedPort ?? LoopbackPolicy.freePort()
            guard !adapter.executable.isEmpty else {
                // Connect-only: an adapter already listening on loopback.
                return AdapterLaunch(transport: try await TCPDAPTransport.dial(host: address, port: port, timeout: 5), process: nil)
            }
            let arguments = adapter.arguments.map {
                $0.replacingOccurrences(of: AdapterDetector.portPlaceholder, with: String(port))
            }
            let process = try ProcessSpawner.spawn(
                executable: adapter.executable, arguments: arguments,
                environment: environment, workingDirectory: workingDirectory
            )
            let stdout = process.stdout
            Task { for await _ in stdout {} }
            do {
                let transport = try await TCPDAPTransport.dial(host: address, port: port, timeout: 10)
                return AdapterLaunch(transport: transport, process: process)
            } catch {
                ProcessTree.terminate(
                    group: process.pid, pids: [process.pid] + ProcessTree.descendants(of: process.pid), graceSeconds: 1
                )
                throw error
            }
        }
    }
}

struct StartRequest: Sendable {
    var adapter: ResolvedAdapter
    var mode: SessionDescriptor.Mode
    var program: String?
    var arguments: [String: JSONValue]
    var breakpoints: BreakpointRequest
    var environment: [String: String]
    var workingDirectory: String
}

/// Owns every debug session of this feature process.
actor DebugSessionManager {
    static let shared = DebugSessionManager()

    let maximumSessions: Int
    let idleTimeout: Double
    private let launcher: AdapterLauncher
    private let watchdog: Watchdog?
    private var sessions: [DebugSession] = []
    private var counter = 0
    private var reaper: Task<Void, Never>?
    private var isShutDown = false

    init(
        maximumSessions: Int = DebugLimits.maximumSessions,
        idleTimeout: Double = DebugLimits.idleTimeoutSeconds,
        launcher: @escaping AdapterLauncher = LiveAdapterLauncher.launch,
        watchdog: Watchdog? = .shared
    ) {
        self.maximumSessions = maximumSessions
        self.idleTimeout = idleTimeout
        self.launcher = launcher
        self.watchdog = watchdog
    }

    func start(
        _ request: StartRequest,
        budgetSeconds: Double = DebugLimits.setupBudgetSeconds
    ) async throws -> DebugSession {
        guard !isShutDown else { throw DebugToolsError.invalidState("The debug feature is shutting down.") }
        var live = 0
        for session in sessions where await session.isLive { live += 1 }
        guard live < maximumSessions else { throw DebugToolsError.tooManySessions(limit: maximumSessions) }
        await pruneClosedRecords(keeping: 8)

        // Reserve the id before the first suspension that can interleave another start.
        counter += 1
        let id = "s\(counter)"
        let launch = try await launcher(request.adapter, request.environment, request.workingDirectory)
        if let process = launch.process { watchdog?.register(process.pid) }
        let session = DebugSession(
            descriptor: SessionDescriptor(
                id: id, adapter: request.adapter, mode: request.mode, program: request.program, createdAt: Date()
            ),
            connection: DAPConnection(transport: launch.transport),
            process: launch.process,
            watchdog: watchdog
        )
        sessions.append(session)
        do {
            try await session.begin(
                request: request.mode.rawValue, arguments: request.arguments, breakpoints: request.breakpoints,
                budgetSeconds: budgetSeconds
            )
        } catch {
            let diagnostics = await session.readOutput(from: 0, categories: nil, maxBytes: 2_000, maxLines: 30).text
            await session.close(terminateDebuggee: nil)
            sessions.removeAll { $0.id == id }
            if diagnostics.isEmpty { throw error }
            // Keep the error kind: callers tell a silent adapter from a rejected request.
            let suffix = "\nAdapter output:\n\(diagnostics)"
            switch error as? DebugToolsError {
            case let .transport(message)?: throw DebugToolsError.transport(message + suffix)
            case let .adapter(command, message)?: throw DebugToolsError.adapter(command: command, message: message + suffix)
            default: throw DebugToolsError.invalidState(error.localizedDescription + suffix)
            }
        }
        startReaperIfNeeded()
        return session
    }

    /// The session with `id`, or the only one when `id` is nil.
    func session(_ id: String?) async throws -> DebugSession {
        if let id {
            guard let session = sessions.first(where: { $0.id == id }) else {
                throw DebugToolsError.sessionNotFound(
                    "No debug session '\(id)'. " + (sessions.isEmpty
                        ? "There are no sessions; start one with debug.start."
                        : "Known sessions: \(sessions.map(\.id).joined(separator: ", ")).")
                )
            }
            await session.touch()
            return session
        }
        var live: [DebugSession] = []
        for session in sessions where await session.isLive { live.append(session) }
        let candidates = live.isEmpty ? sessions : live
        guard let session = candidates.first, candidates.count == 1 else {
            throw DebugToolsError.sessionNotFound(
                sessions.isEmpty
                    ? "There are no debug sessions; start one with debug.start."
                    : "Several debug sessions exist (\(candidates.map(\.id).joined(separator: ", "))); pass sessionId."
            )
        }
        await session.touch()
        return session
    }

    func all() -> [DebugSession] { sessions }

    func remove(_ id: String) {
        sessions.removeAll { $0.id == id }
    }

    /// Closes sessions idle for longer than the timeout. Returns their ids.
    @discardableResult
    func reapIdle(now: Date = Date()) async -> [String] {
        var reaped: [String] = []
        for session in sessions where await session.idleSeconds(now: now) > idleTimeout {
            await session.close(terminateDebuggee: nil)
            reaped.append(session.id)
        }
        sessions.removeAll { reaped.contains($0.id) }
        return reaped
    }

    /// Closes every session; called at feature shutdown and on stdin end of file.
    func shutdown() async {
        isShutDown = true
        reaper?.cancel()
        let closing = sessions
        sessions.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for session in closing {
                group.addTask { await session.close(terminateDebuggee: nil) }
            }
        }
    }

    private func pruneClosedRecords(keeping limit: Int) async {
        var closed: [String] = []
        for session in sessions where await !session.isLive { closed.append(session.id) }
        guard closed.count > limit else { return }
        let drop = Set(closed.prefix(closed.count - limit))
        sessions.removeAll { drop.contains($0.id) }
    }

    private func startReaperIfNeeded() {
        guard reaper == nil else { return }
        let interval = min(max(idleTimeout / 4, 1), 60)
        reaper = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(interval * 1000)))
                guard let self else { return }
                await self.reapIdle()
            }
        }
    }
}

/// Text reports shared by the tools.
enum DebugReport {
    static func location(_ descriptor: SessionDescriptor) -> String {
        let target = descriptor.program.map { " \($0)" } ?? ""
        return "\(descriptor.adapter.kind.rawValue), \(descriptor.mode.rawValue)\(target)"
    }

    /// The compact state summary every execution-control tool returns.
    static func state(
        _ session: DebugSession,
        frames: Int = 5,
        includeLocals: Bool = false,
        waitedSeconds: Double? = nil
    ) async -> String {
        let status = await session.status
        var lines: [String] = []
        switch status {
        case .starting:
            lines.append("Session \(session.id) is starting.")
        case .running:
            var line = "Session \(session.id) is running."
            if let waitedSeconds {
                line += " No stop or exit within \(format(waitedSeconds)) s; call debug.wait to keep waiting or debug.pause to interrupt."
            }
            lines.append(line)
        case let .stopped(info):
            var line = "Session \(session.id) stopped: \(info.reason)"
            if let description = info.description?.nilIfBlank, description != info.reason { line += " — \(description)" }
            if let text = info.text?.nilIfBlank { line += " (\(DebugText.oneLine(text)))" }
            if let threadId = info.threadId { line += " [thread \(threadId)]" }
            lines.append(line)
            if frames > 0, let stack = try? await session.stack(threadId: info.threadId, startFrame: 0, levels: frames) {
                for (index, frame) in stack.frames.enumerated() {
                    lines.append("  #\(index) \(frame.name)  \(frame.location)")
                }
                if let total = stack.total, total > stack.frames.count {
                    lines.append("  … \(total - stack.frames.count) more frames (debug.stack)")
                }
                if includeLocals, let top = stack.frames.first {
                    lines.append(contentsOf: await locals(session, frameId: top.id))
                }
            }
        case let .ended(exitCode):
            var line = "Session \(session.id) ended: "
            line += exitCode.map { "exit code \($0)." } ?? "exit code unknown."
            if let note = await session.endNote { line += " (\(note))" }
            lines.append(line)
        }
        let tail = await session.takeNewProgramOutput()
        if !tail.text.isEmpty {
            lines.append("Program output since the last report:")
            lines.append(tail.text.hasSuffix("\n") ? String(tail.text.dropLast()) : tail.text)
            if tail.more { lines.append("… more output: debug.output offset=\(tail.nextOffset)") }
        }
        return lines.joined(separator: "\n")
    }

    /// Scopes that hold a frame's own variables. Adapters name them
    /// differently: lldb-dap has "Locals"; gdb splits "Arguments" and "Locals".
    static func isLocalScope(_ name: String) -> Bool {
        ["locals", "local", "arguments", "args", "parameters"].contains(name.lowercased())
    }

    private static func locals(_ session: DebugSession, frameId: Int) async -> [String] {
        guard let scopes = try? await session.scopes(frameId: frameId) else { return [] }
        var chosen = scopes.filter { isLocalScope($0.name) }
        // Never fall back to an expensive scope (registers): a frame without
        // debug info simply has no locals to show.
        if chosen.isEmpty, let fallback = scopes.first(where: { !$0.expensive }) { chosen = [fallback] }
        guard !chosen.isEmpty else { return ["(frame #0 has no local variables)"] }
        var lines: [String] = []
        for scope in chosen {
            guard let variables = try? await variableLines(session, reference: scope.reference, depth: 0, limit: 30, indent: "  ")
            else { continue }
            lines.append("\(scope.name) of #0:")
            lines.append(contentsOf: variables.isEmpty ? ["  (none)"] : variables)
        }
        return lines
    }

    static func describe(_ variable: VariableInfo) -> String {
        var line = variable.name
        if let type = variable.type?.nilIfBlank { line += ": \(type)" }
        line += " = \(DebugText.oneLine(variable.value, max: 300))"
        if variable.reference > 0 { line += " [ref \(variable.reference)]" }
        return line
    }

    /// Variables of a reference as indented lines, expanding children down to
    /// `depth` with at most `limit` variables per level and 400 lines overall.
    static func variableLines(
        _ session: DebugSession,
        reference: Int,
        depth: Int,
        limit: Int,
        indent: String,
        budget: LineBudget = LineBudget(400)
    ) async throws -> [String] {
        let variables = try await session.variables(reference: reference)
        var lines: [String] = []
        for variable in variables.prefix(limit) {
            guard budget.take() else {
                lines.append("\(indent)… output limit reached")
                return lines
            }
            lines.append(indent + describe(variable))
            if depth > 0, variable.reference > 0 {
                // One child that cannot be expanded (gdb: a `void *`) must not fail the whole listing.
                do {
                    lines.append(contentsOf: try await variableLines(
                        session, reference: variable.reference, depth: depth - 1, limit: limit,
                        indent: indent + "  ", budget: budget
                    ))
                } catch let error as DebugToolsError {
                    guard case let .adapter(_, message) = error else { throw error }
                    lines.append("\(indent)  (cannot expand: \(DebugText.oneLine(message)))")
                }
            }
        }
        if variables.count > limit {
            lines.append("\(indent)… \(variables.count - limit) more (raise limit, or expand with variablesReference)")
        }
        return lines
    }

    static func format(_ seconds: Double) -> String {
        seconds.rounded() == seconds ? String(Int(seconds)) : String(format: "%.1f", seconds)
    }
}

/// Shared line counter for recursive variable expansion.
final class LineBudget: @unchecked Sendable {
    private var remaining: Int

    init(_ limit: Int) {
        remaining = limit
    }

    func take() -> Bool {
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}
