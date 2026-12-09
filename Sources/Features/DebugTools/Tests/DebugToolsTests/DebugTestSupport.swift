import Foundation
import Synchronization
import ToolCore
@testable import DebugTools

/// In-process DAP adapter: receives the client's frames through the transport
/// and answers like a small debugger with one thread and two stack frames.
final class FakeAdapter: DAPTransport, Sendable {
    struct Options: Sendable {
        var capabilities: [String: JSONValue] = [
            "supportsConfigurationDoneRequest": .bool(true),
            "supportsFunctionBreakpoints": .bool(true),
            "supportsConditionalBreakpoints": .bool(true),
            "supportsHitConditionalBreakpoints": .bool(true),
            "supportsLogPoints": .bool(true),
            "supportsSetVariable": .bool(true),
            "supportTerminateDebuggee": .bool(true),
            "exceptionBreakpointFilters": .array([
                .object(["filter": .string("cpp_throw"), "label": .string("C++ Throw")]),
                .object(["filter": .string("swift_throw"), "label": .string("Swift Throw")])
            ])
        ]
        /// debugpy style: `initialized` only after `launch`, launch answered after `configurationDone`.
        var initializedAfterLaunch = false
        /// Stop at a breakpoint once configuration is done.
        var stopAfterConfiguration = true
        /// Error message for the launch request, when it must fail.
        var launchError: String?
        /// Never send `initialized` (a hung adapter).
        var neverInitialized = false
        /// What each `continue` does, in order; the last entry repeats.
        var continueScript: [ContinueAction] = [.stop, .exit(code: 3)]
        var shiftBreakpointLines = 0
        /// When set, source breakpoints are verified only for these source
        /// paths, compared as strings like a real debugger does.
        var verifiedSourcePaths: Set<String>?
    }

    enum ContinueAction: Sendable { case stop, exit(code: Int), run }

    private struct State: Sendable {
        var parser = DAPFraming.Parser()
        var seq = 1000
        var requests: [(command: String, arguments: JSONValue?)] = []
        var clientResponses: [JSONValue] = []
        var pendingLaunch: (seq: Int, command: String)?
        var continues = 0
        var closed = false
        var nextBreakpointID = 1
    }

    let incoming: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let state = Mutex(State())
    let options: Options

    init(_ options: Options = Options()) {
        self.options = options
        (incoming, continuation) = AsyncStream<Data>.makeStream()
    }

    var commands: [String] { state.withLock { $0.requests.map(\.command) } }
    var clientResponses: [JSONValue] { state.withLock { $0.clientResponses } }
    var isClosed: Bool { state.withLock { $0.closed } }

    func arguments(of command: String) -> [JSONValue] {
        state.withLock { $0.requests.filter { $0.command == command }.compactMap(\.arguments) }
    }

    func send(_ data: Data) throws {
        let messages = try state.withLock { state -> [JSONValue] in
            guard !state.closed else { throw POSIXError(.EPIPE) }
            return try state.parser.append(data)
        }
        for message in messages {
            guard let parsed = DAPMessage(message) else { continue }
            switch parsed {
            case let .request(seq, command, arguments):
                state.withLock { $0.requests.append((command, arguments)) }
                handle(seq: seq, command: command, arguments: arguments)
            case .response:
                state.withLock { $0.clientResponses.append(message) }
            case .event:
                break
            }
        }
    }

    func close() {
        let alreadyClosed = state.withLock { state -> Bool in
            let previous = state.closed
            state.closed = true
            return previous
        }
        if !alreadyClosed { continuation.finish() }
    }

    // MARK: - Adapter side

    func emit(event: String, body: JSONValue? = nil) {
        var object: [String: JSONValue] = ["type": .string("event"), "event": .string(event), "seq": .int(nextSeq())]
        if let body { object["body"] = body }
        write(.object(object))
    }

    func sendReverseRequest(_ command: String) {
        write(.object([
            "type": .string("request"), "seq": .int(nextSeq()), "command": .string(command),
            "arguments": .object(["kind": .string("integrated"), "args": .array([.string("prog")])])
        ]))
    }

    func emitStopped(reason: String, description: String? = nil) {
        var body: [String: JSONValue] = ["reason": .string(reason), "threadId": .int(1), "allThreadsStopped": .bool(true)]
        if let description { body["description"] = .string(description) }
        emit(event: "stopped", body: .object(body))
    }

    func emitExit(code: Int, output: String = "total=14\n") {
        emit(event: "output", body: .object(["category": .string("stdout"), "output": .string(output)]))
        emit(event: "exited", body: .object(["exitCode": .int(code)]))
        emit(event: "terminated")
    }

    private func nextSeq() -> Int {
        state.withLock { state in
            state.seq += 1
            return state.seq
        }
    }

    private func write(_ message: JSONValue) {
        guard !isClosed, let frame = try? DAPFraming.encode(message) else { return }
        // Split the frame to exercise the incremental parser.
        let middle = frame.count / 2
        continuation.yield(frame.prefix(middle))
        continuation.yield(frame.suffix(from: frame.startIndex + middle))
    }

    private func respond(_ seq: Int, _ command: String, body: JSONValue? = nil, error: String? = nil) {
        var object: [String: JSONValue] = [
            "type": .string("response"), "seq": .int(nextSeq()), "request_seq": .int(seq),
            "command": .string(command), "success": .bool(error == nil)
        ]
        if let error {
            object["message"] = .string("failed")
            object["body"] = .object(["error": .object([
                "id": .int(7), "format": .string("{reason}"), "variables": .object(["reason": .string(error)])
            ])])
        } else if let body {
            object["body"] = body
        }
        write(.object(object))
    }

    private func handle(seq: Int, command: String, arguments: JSONValue?) {
        switch command {
        case "initialize":
            respond(seq, command, body: .object(options.capabilities))
            if !options.initializedAfterLaunch, !options.neverInitialized { emit(event: "initialized") }
        case "launch", "attach":
            if let error = options.launchError {
                respond(seq, command, error: error)
                return
            }
            guard options.capabilities["supportsConfigurationDoneRequest"] == .bool(true) else {
                // No configuration phase: the program starts with the launch.
                respond(seq, command)
                return
            }
            state.withLock { $0.pendingLaunch = (seq, command) }
            if options.initializedAfterLaunch, !options.neverInitialized { emit(event: "initialized") }
        case "setBreakpoints":
            let requested = arguments?["breakpoints"]?.arrayValue ?? []
            let results: [JSONValue] = requested.map { breakpoint in
                let id = state.withLock { state -> Int in
                    defer { state.nextBreakpointID += 1 }
                    return state.nextBreakpointID
                }
                let line = (breakpoint["line"]?.intValue ?? 0) + options.shiftBreakpointLines
                let path = arguments?["source"]?["path"]?.stringValue ?? ""
                guard options.verifiedSourcePaths?.contains(path) ?? true else {
                    return .object(["id": .int(id), "verified": .bool(false), "message": .string("no location")])
                }
                return .object(["id": .int(id), "verified": .bool(true), "line": .int(line)])
            }
            respond(seq, command, body: .object(["breakpoints": .array(results)]))
        case "setFunctionBreakpoints":
            let requested = arguments?["breakpoints"]?.arrayValue ?? []
            respond(seq, command, body: .object(["breakpoints": .array(requested.enumerated().map { index, _ in
                .object(["id": .int(100 + index), "verified": .bool(false), "message": .string("pending")])
            })]))
        case "setExceptionBreakpoints":
            respond(seq, command)
        case "configurationDone":
            respond(seq, command)
            if let pending = state.withLock({ state -> (seq: Int, command: String)? in
                defer { state.pendingLaunch = nil }
                return state.pendingLaunch
            }) {
                respond(pending.seq, pending.command)
            }
            emit(event: "process", body: .object(["name": .string("prog"), "systemProcessId": .int(0)]))
            emit(event: "output", body: .object(["category": .string("stdout"), "output": .string("start\n")]))
            if options.stopAfterConfiguration { emitStopped(reason: "breakpoint", description: "breakpoint 1.1") }
        case "threads":
            respond(seq, command, body: .object(["threads": .array([
                .object(["id": .int(1), "name": .string("main")]), .object(["id": .int(2), "name": .string("worker")])
            ])]))
        case "stackTrace":
            respond(seq, command, body: .object([
                "stackFrames": .array([
                    .object([
                        "id": .int(1000), "name": .string("compute"), "line": .int(7),
                        "source": .object(["path": .string("/src/main.c"), "name": .string("main.c")])
                    ]),
                    .object([
                        "id": .int(1001), "name": .string("main"), "line": .int(15),
                        "source": .object(["path": .string("/src/main.c"), "name": .string("main.c")])
                    ]),
                    .object(["id": .int(1002), "name": .string("start"), "line": .int(0)])
                ].dropFirst(arguments?["startFrame"]?.intValue ?? 0).map(\.self)),
                "totalFrames": .int(3)
            ]))
        case "scopes":
            respond(seq, command, body: .object(["scopes": .array([
                .object(["name": .string("Locals"), "variablesReference": .int(10), "expensive": .bool(false)]),
                .object(["name": .string("Registers"), "variablesReference": .int(11), "expensive": .bool(true)])
            ])]))
        case "variables":
            let reference = arguments?["variablesReference"]?.intValue ?? 0
            let variables: [JSONValue]
            switch reference {
            case 10:
                variables = [
                    .object(["name": .string("a"), "value": .string("1"), "type": .string("int"), "variablesReference": .int(0)]),
                    .object(["name": .string("p"), "value": .string("{...}"), "type": .string("Point"), "variablesReference": .int(20)])
                ]
            case 20:
                variables = [
                    .object(["name": .string("x"), "value": .string("1"), "type": .string("int"), "variablesReference": .int(0)]),
                    .object(["name": .string("y"), "value": .string("2"), "type": .string("int"), "variablesReference": .int(0)])
                ]
            case 40:
                variables = [
                    .object(["name": .string("ptr"), "value": .string("0x0"), "type": .string("void *"), "variablesReference": .int(41)]),
                    .object(["name": .string("p"), "value": .string("{...}"), "type": .string("Point"), "variablesReference": .int(20)])
                ]
            case 41:
                respond(seq, command, error: "Attempt to dereference a generic pointer.")
                return
            case 30:
                variables = (0 ..< 500).map {
                    .object(["name": .string("[\($0)]"), "value": .string("\($0)"), "variablesReference": .int(0)])
                }
            default:
                variables = []
            }
            respond(seq, command, body: .object(["variables": .array(variables)]))
        case "evaluate":
            let expression = arguments?["expression"]?.stringValue ?? ""
            if expression == "fail" {
                respond(seq, command, error: "use of undeclared identifier 'fail'")
            } else {
                respond(seq, command, body: .object([
                    "result": .string("42"), "type": .string("int"), "variablesReference": .int(0)
                ]))
            }
        case "setVariable":
            respond(seq, command, body: .object(["value": arguments?["value"] ?? .string(""), "type": .string("int")]))
        case "continue":
            respond(seq, command, body: .object(["allThreadsContinued": .bool(true)]))
            emit(event: "continued", body: .object(["threadId": .int(1), "allThreadsContinued": .bool(true)]))
            let index = state.withLock { state -> Int in
                defer { state.continues += 1 }
                return state.continues
            }
            let script = options.continueScript
            switch script.isEmpty ? .run : script[min(index, script.count - 1)] {
            case .stop: emitStopped(reason: "breakpoint", description: "breakpoint 1.1")
            case let .exit(code): emitExit(code: code)
            case .run: break
            }
        case "next", "stepIn", "stepOut":
            respond(seq, command)
            emitStopped(reason: "step")
        case "pause":
            respond(seq, command)
            emitStopped(reason: "pause")
        case "disconnect":
            respond(seq, command)
            close()
        default:
            respond(seq, command, error: "unsupported command \(command)")
        }
    }
}

/// Counts launches and hands out fake adapters.
final class FakeLauncher: Sendable {
    private let state: Mutex<(adapters: [FakeAdapter], launched: [ResolvedAdapter])>
    private let make: @Sendable () -> FakeAdapter

    init(_ options: FakeAdapter.Options = FakeAdapter.Options()) {
        state = Mutex(([], []))
        make = { FakeAdapter(options) }
    }

    var adapters: [FakeAdapter] { state.withLock { $0.adapters } }
    var launched: [ResolvedAdapter] { state.withLock { $0.launched } }
    var last: FakeAdapter { adapters.last! }

    var launcher: AdapterLauncher {
        { [self] adapter, _, _ in
            let fake = make()
            state.withLock {
                $0.adapters.append(fake)
                $0.launched.append(adapter)
            }
            return AdapterLaunch(transport: fake, process: nil)
        }
    }
}

enum Fixture {
    static let machO = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
    static let elf = Data([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00])

    /// A simulated machine: which executables exist, what probes print, what files contain.
    static func environment(
        platform: AdapterEnvironment.Platform = .macOS,
        onPath: [String: String] = [:],
        executables: Set<String> = [],
        probes: [String: (status: Int32, output: String)] = [:],
        files: [String: Data] = [:],
        directories: Set<String> = [],
        symlinks: [String: String] = [:],
        variables: [String: String] = [:],
        developerMode: DeveloperMode? = nil
    ) -> AdapterEnvironment {
        let allExecutables = executables.union(onPath.values)
        return AdapterEnvironment(
            platform: platform,
            variables: variables,
            which: { name in name.contains("/") ? (allExecutables.contains(name) ? name : nil) : onPath[name] },
            isExecutable: { allExecutables.contains($0) },
            resolveSymlinks: { symlinks[$0] ?? $0 },
            run: { executable, arguments in
                let key = ([executable] + arguments).joined(separator: " ")
                if let probe = probes[key] { return .init(status: probe.status, output: probe.output) }
                // Installed executables answer --version unless a probe says otherwise.
                if arguments == ["--version"], allExecutables.contains(executable) { return .init(status: 0, output: "") }
                return nil
            },
            readHead: { path, count in files[path].map { $0.prefix(count) } },
            isDirectory: { directories.contains($0) },
            fileExists: { files[$0] != nil || directories.contains($0) || allExecutables.contains($0) },
            developerMode: { developerMode ?? (platform == .macOS ? .enabled : .notApplicable) }
        )
    }

    /// macOS with lldb-dap from Xcode and a Mach-O program at /work/prog.
    static var macWithLLDB: AdapterEnvironment {
        environment(
            onPath: ["xcrun": "/usr/bin/xcrun"],
            executables: ["/Xcode/usr/bin/lldb-dap"],
            probes: [
                "/usr/bin/xcrun -f lldb-dap": (0, "/Xcode/usr/bin/lldb-dap\n"),
                "/Xcode/usr/bin/lldb-dap --version": (0, "lldb-dap: LLVM (http://llvm.org/):\n  LLVM version 21.0.0\n")
            ],
            files: ["/work/prog": machO, "/work/main.c": Data("int main(){}".utf8)]
        )
    }

    static func runtime(
        _ launcher: FakeLauncher,
        environment: AdapterEnvironment = macWithLLDB,
        persistent: Bool = true,
        maximumSessions: Int = DebugLimits.maximumSessions,
        idleTimeout: Double = DebugLimits.idleTimeoutSeconds,
        setupBudget: Double = DebugLimits.setupBudgetSeconds,
        processIDs: @escaping @Sendable (String) -> [Int] = { _ in [] }
    ) -> DebugRuntime {
        var runtime = DebugRuntime(
            manager: DebugSessionManager(
                maximumSessions: maximumSessions, idleTimeout: idleTimeout, launcher: launcher.launcher, watchdog: nil
            ),
            adapters: environment,
            isPersistent: persistent,
            workingDirectory: URL(fileURLWithPath: "/work"),
            environment: [:],
            processIDs: processIDs
        )
        runtime.setupBudgetSeconds = setupBudget
        return runtime
    }

    static func args(_ text: String) -> DebugArgs {
        try! JSONDecoder().decode(DebugArgs.self, from: Data(text.utf8))
    }

    static func json(_ text: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    /// A unique scratch directory under the system temporary directory.
    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("debug-tools-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Runs `body` and returns the thrown error's description, or nil.
func errorMessage(_ body: () async throws -> some Any) async -> String? {
    do {
        _ = try await body()
        return nil
    } catch {
        return error.localizedDescription
    }
}

/// Polls until `condition` holds or the timeout expires.
func eventually(timeout: Double = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}
