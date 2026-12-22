import Foundation
import ToolCore

enum AdapterKind: String, CaseIterable, Sendable {
    case lldbDap = "lldb-dap"
    case gdb
    case debugpy
    case dlv
    case jsDebug = "js-debug"
    case netcoredbg
    case custom

    static let presets: [AdapterKind] = [.lldbDap, .gdb, .debugpy, .dlv, .jsDebug, .netcoredbg]

    var languages: [String] {
        switch self {
        case .lldbDap: return ["Swift", "C", "C++", "Objective-C", "Rust"]
        case .gdb: return ["C", "C++", "Rust", "Go", "Fortran"]
        case .debugpy: return ["Python"]
        case .dlv: return ["Go"]
        case .jsDebug: return ["JavaScript", "TypeScript (Node.js)"]
        case .netcoredbg: return [".NET (C#, F#)"]
        case .custom: return ["any language with a DAP adapter"]
        }
    }

    /// `adapterID` sent in the `initialize` request.
    var adapterID: String {
        switch self {
        case .lldbDap: return "lldb-dap"
        case .gdb: return "gdb"
        case .debugpy: return "debugpy"
        case .dlv: return "go"
        case .jsDebug: return "pwa-node"
        case .netcoredbg: return "coreclr"
        case .custom: return "custom"
        }
    }

    func installHint(_ platform: AdapterEnvironment.Platform) -> String {
        switch (self, platform) {
        case (.lldbDap, .macOS):
            return "lldb-dap ships with Xcode and the Command Line Tools (xcode-select --install)."
        case (.lldbDap, .linux):
            return "lldb-dap ships with the swift.org toolchains (next to swift) and with the distribution's lldb package (for example apt install lldb)."
        case (.gdb, .macOS):
            return "gdb 14 or newer: brew install gdb (it must also be code-signed to debug on macOS)."
        case (.gdb, .linux):
            return "gdb 14 or newer with Python support: for example apt install gdb."
        case (.debugpy, _):
            return "python3 -m pip install debugpy (in the Python environment on PATH)."
        case (.dlv, _):
            return "go install github.com/go-delve/delve/cmd/dlv@latest"
        case (.jsDebug, _):
            return "Install vscode-js-debug's DAP server and put js-debug-adapter on PATH, or set ZENCODE_JS_DEBUG_SERVER to its dapDebugServer.js."
        case (.netcoredbg, _):
            return "Install netcoredbg from github.com/Samsung/netcoredbg and put it on PATH."
        case (.custom, _):
            return "Pass adapterCommand (and adapterArgs) for any DAP adapter."
        }
    }
}

/// Everything adapter detection reads from the machine; tests inject a simulated one.
struct AdapterEnvironment: Sendable {
    enum Platform: String, Sendable { case macOS, linux }

    struct CommandResult: Sendable {
        let status: Int32
        let output: String
    }

    var platform: Platform
    var variables: [String: String]
    /// Absolute path of an executable found on PATH.
    var which: @Sendable (String) -> String?
    var isExecutable: @Sendable (String) -> Bool
    var resolveSymlinks: @Sendable (String) -> String
    /// Runs a probe command with a short timeout; nil when it cannot start.
    var run: @Sendable (_ executable: String, _ arguments: [String]) -> CommandResult?
    /// First bytes of a file, for program classification.
    var readHead: @Sendable (_ path: String, _ count: Int) -> Data?
    var isDirectory: @Sendable (String) -> Bool
    var fileExists: @Sendable (String) -> Bool
    /// macOS "Developer mode" (DevToolsSecurity); `.notApplicable` elsewhere.
    var developerMode: @Sendable () -> DeveloperMode = { .notApplicable }

    static var currentPlatform: Platform {
        #if os(Linux)
        return .linux
        #else
        return .macOS
        #endif
    }

    static func live(_ variables: [String: String]) -> AdapterEnvironment {
        let pathEntries = (variables["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        return AdapterEnvironment(
            platform: currentPlatform,
            variables: variables,
            which: { name in
                if name.contains("/") {
                    return FileManager.default.isExecutableFile(atPath: name) ? name : nil
                }
                for entry in pathEntries {
                    let candidate = entry + "/" + name
                    var isDirectory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue,
                       FileManager.default.isExecutableFile(atPath: candidate) {
                        return candidate
                    }
                }
                return nil
            },
            isExecutable: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
                    && FileManager.default.isExecutableFile(atPath: path)
            },
            resolveSymlinks: { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            run: { executable, arguments in ProbeRunner.run(executable, arguments, environment: variables) },
            readHead: { path, count in
                guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
                defer { try? handle.close() }
                return try? handle.read(upToCount: count)
            },
            isDirectory: { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            },
            fileExists: { FileManager.default.fileExists(atPath: $0) },
            developerMode: {
                guard currentPlatform == .macOS else { return .notApplicable }
                let tool = "/usr/sbin/DevToolsSecurity"
                guard FileManager.default.isExecutableFile(atPath: tool),
                      let result = ProbeRunner.run(tool, ["-status"], environment: variables, timeout: 5)
                else { return .unknown }
                return DeveloperMode.parse(result.output)
            }
        )
    }
}

/// State of the macOS setting that lets debuggers take control of a process
/// without an interactive authorization. Read with `DevToolsSecurity -status`,
/// which needs no privileges and shows no dialog.
enum DeveloperMode: String, Sendable {
    case enabled, disabled, unknown, notApplicable

    static func parse(_ output: String) -> DeveloperMode {
        let lower = output.lowercased()
        if lower.contains("currently enabled") { return .enabled }
        if lower.contains("currently disabled") { return .disabled }
        return .unknown
    }

    static let remedy = "Enable it once with `sudo DevToolsSecurity -enable` (an administrator password is required), "
        + "or approve the \"Developer Tools Access\" authorization window that macOS shows when a debugger starts."

    static let disabledExplanation = "macOS Developer mode is disabled (DevToolsSecurity -status), so debugserver waits "
        + "for an interactive \"Developer Tools Access\" authorization and the program never starts under lldb. " + remedy
}

/// Short, bounded probe commands (`--version`, `xcrun -f`).
enum ProbeRunner {
    static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String],
        timeout: Double = 8,
        workingDirectory: String? = nil
    ) -> AdapterEnvironment.CommandResult? {
        guard let process = try? ProcessSpawner.spawn(
            executable: executable, arguments: arguments, environment: environment, workingDirectory: workingDirectory
        ) else { return nil }
        process.closeStdin()
        let collected = CollectedOutput()
        let group = DispatchGroup()
        for stream in [process.stdout, process.stderr] {
            group.enter()
            Task.detached {
                for await chunk in stream { collected.append(chunk) }
                group.leave()
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        if process.isRunning {
            ProcessTree.terminate(group: process.pid, pids: [process.pid], graceSeconds: 0.5)
            return nil
        }
        _ = group.wait(timeout: .now() + 2)
        return .init(status: process.exitCode ?? -1, output: collected.text)
    }

    private final class CollectedOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            if data.count < 256 * 1024 { data.append(chunk) }
            lock.unlock()
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }
}

enum AdapterTransportKind: Sendable, Equatable {
    case stdio
    /// The adapter listens on a loopback port; `{port}` in its arguments is replaced.
    case tcp(host: String, port: Int?)
}

/// A concrete adapter command line.
struct ResolvedAdapter: Sendable, Equatable {
    var kind: AdapterKind
    var executable: String
    var arguments: [String]
    var transport: AdapterTransportKind
    var version: String?
}

struct AdapterStatus: Sendable {
    let kind: AdapterKind
    let resolved: ResolvedAdapter?
    /// Why the adapter is unavailable, with the install hint.
    let note: String?
}

enum AdapterDetector {
    static let portPlaceholder = "{port}"

    static func detectAll(_ environment: AdapterEnvironment) -> [AdapterStatus] {
        AdapterKind.presets.map { detect($0, environment) }
    }

    static func detect(_ kind: AdapterKind, _ environment: AdapterEnvironment) -> AdapterStatus {
        switch kind {
        case .lldbDap: return detectLLDB(environment)
        case .gdb: return detectGDB(environment)
        case .debugpy: return detectDebugpy(environment)
        case .dlv: return detectDelve(environment)
        case .jsDebug: return detectJSDebug(environment)
        case .netcoredbg: return detectNetcoredbg(environment)
        case .custom:
            return AdapterStatus(kind: .custom, resolved: nil, note: AdapterKind.custom.installHint(environment.platform))
        }
    }

    private static func unavailable(_ kind: AdapterKind, _ reason: String, _ environment: AdapterEnvironment) -> AdapterStatus {
        AdapterStatus(kind: kind, resolved: nil, note: "\(reason) Install hint: \(kind.installHint(environment.platform))")
    }

    static func firstVersionLine(_ output: String?) -> String? {
        guard let output else { return nil }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return (lines.first { $0.lowercased().contains("version") } ?? lines.first)?.nilIfBlank
    }

    private static func detectLLDB(_ environment: AdapterEnvironment) -> AdapterStatus {
        let names = ["lldb-dap", "lldb-vscode"]
        var candidates: [String] = []
        if environment.platform == .macOS, let xcrun = environment.which("xcrun") {
            for name in names {
                if let result = environment.run(xcrun, ["-f", name]), result.status == 0,
                   let path = result.output.split(whereSeparator: \.isNewline).first.map(String.init)?.nilIfBlank {
                    candidates.append(path)
                }
            }
        }
        for name in names {
            if let path = environment.which(name) { candidates.append(path) }
        }
        if let swift = environment.which("swift") {
            let directory = (environment.resolveSymlinks(swift) as NSString).deletingLastPathComponent
            candidates.append(contentsOf: names.map { directory + "/" + $0 })
        }
        // Distribution packages install versioned names such as lldb-dap-19.
        for version in stride(from: 25, through: 14, by: -1) {
            for name in names {
                if let path = environment.which("\(name)-\(version)") { candidates.append(path) }
            }
        }
        // A binary that is present but cannot run (for example a toolchain's
        // lldb-dap whose libpython is missing) is reported and skipped.
        var broken: [String] = []
        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted && environment.isExecutable(path) {
            let probe = environment.run(path, ["--version"])
            guard let result = probe, result.status == 0 else {
                let reason = probe?.output.split(whereSeparator: \.isNewline).first.map(String.init) ?? "it did not start"
                broken.append("\(path) does not run (\(DebugText.oneLine(reason, max: 240)))")
                continue
            }
            return AdapterStatus(
                kind: .lldbDap,
                resolved: ResolvedAdapter(
                    kind: .lldbDap, executable: path, arguments: [], transport: .stdio, version: firstVersionLine(result.output)
                ),
                note: nil
            )
        }
        let reason = broken.isEmpty
            ? "lldb-dap (or lldb-vscode) was not found."
            : "No working lldb-dap: " + broken.joined(separator: "; ") + "."
        return unavailable(.lldbDap, reason, environment)
    }

    /// Major version from a line such as `GNU gdb (Debian 16.3-1) 16.3`.
    static func gdbMajorVersion(_ output: String) -> Int? {
        guard let line = output.split(whereSeparator: \.isNewline).first else { return nil }
        for token in line.split(separator: " ").reversed() {
            let digits = token.prefix { $0.isNumber }
            if !digits.isEmpty, token.first?.isNumber == true, let major = Int(digits) { return major }
        }
        return nil
    }

    private static func detectGDB(_ environment: AdapterEnvironment) -> AdapterStatus {
        guard let path = environment.which("gdb") else {
            return unavailable(.gdb, "gdb was not found on PATH.", environment)
        }
        guard let result = environment.run(path, ["--version"]), result.status == 0,
              let major = gdbMajorVersion(result.output)
        else {
            return unavailable(.gdb, "gdb at \(path) did not report a version.", environment)
        }
        // The first line is the version; later lines mention the licence "version".
        let version = result.output.split(whereSeparator: \.isNewline).first.map(String.init)?.nilIfBlank
        guard major >= 14 else {
            return unavailable(.gdb, "gdb at \(path) is version \(major); the DAP interpreter needs gdb 14 or newer.", environment)
        }
        return AdapterStatus(
            kind: .gdb,
            resolved: ResolvedAdapter(kind: .gdb, executable: path, arguments: ["-q", "-i", "dap"], transport: .stdio, version: version),
            note: nil
        )
    }

    private static func detectDebugpy(_ environment: AdapterEnvironment) -> AdapterStatus {
        guard let python = environment.which("python3") ?? environment.which("python") else {
            return unavailable(.debugpy, "python3 was not found on PATH.", environment)
        }
        guard let result = environment.run(python, ["-c", "import debugpy; print(debugpy.__version__)"]),
              result.status == 0
        else {
            return unavailable(.debugpy, "The debugpy module is not importable by \(python).", environment)
        }
        let version = result.output.split(whereSeparator: \.isNewline).last.map { "debugpy \($0)" }
        return AdapterStatus(
            kind: .debugpy,
            resolved: ResolvedAdapter(
                kind: .debugpy, executable: python, arguments: ["-m", "debugpy.adapter"], transport: .stdio, version: version
            ),
            note: nil
        )
    }

    private static func detectDelve(_ environment: AdapterEnvironment) -> AdapterStatus {
        guard let path = environment.which("dlv") else {
            return unavailable(.dlv, "dlv was not found on PATH.", environment)
        }
        let version = firstVersionLine(environment.run(path, ["version"])?.output)
        return AdapterStatus(
            kind: .dlv,
            resolved: ResolvedAdapter(
                kind: .dlv,
                executable: path,
                arguments: ["dap", "--listen=127.0.0.1:\(portPlaceholder)"],
                transport: .tcp(host: LoopbackPolicy.defaultHost, port: nil),
                version: version
            ),
            note: nil
        )
    }

    private static func detectJSDebug(_ environment: AdapterEnvironment) -> AdapterStatus {
        if let server = environment.variables["ZENCODE_JS_DEBUG_SERVER"]?.nilIfBlank, environment.fileExists(server) {
            guard let node = environment.which("node") else {
                return unavailable(.jsDebug, "ZENCODE_JS_DEBUG_SERVER is set but node was not found on PATH.", environment)
            }
            return AdapterStatus(
                kind: .jsDebug,
                resolved: ResolvedAdapter(
                    kind: .jsDebug,
                    executable: node,
                    arguments: [server, portPlaceholder, LoopbackPolicy.defaultHost],
                    transport: .tcp(host: LoopbackPolicy.defaultHost, port: nil),
                    version: firstVersionLine(environment.run(node, ["--version"])?.output).map { "node \($0)" }
                ),
                note: nil
            )
        }
        guard let path = environment.which("js-debug-adapter") else {
            return unavailable(.jsDebug, "js-debug-adapter was not found on PATH.", environment)
        }
        return AdapterStatus(
            kind: .jsDebug,
            resolved: ResolvedAdapter(
                kind: .jsDebug,
                executable: path,
                arguments: [portPlaceholder, LoopbackPolicy.defaultHost],
                transport: .tcp(host: LoopbackPolicy.defaultHost, port: nil),
                version: nil
            ),
            note: nil
        )
    }

    private static func detectNetcoredbg(_ environment: AdapterEnvironment) -> AdapterStatus {
        guard let path = environment.which("netcoredbg") else {
            return unavailable(.netcoredbg, "netcoredbg was not found on PATH.", environment)
        }
        return AdapterStatus(
            kind: .netcoredbg,
            resolved: ResolvedAdapter(
                kind: .netcoredbg,
                executable: path,
                arguments: ["--interpreter=vscode"],
                transport: .stdio,
                version: firstVersionLine(environment.run(path, ["--version"])?.output)
            ),
            note: nil
        )
    }
}
