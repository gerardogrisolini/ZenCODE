import FeatureKit
import Foundation
import Synchronization
import ToolCore

/// Whether this process is the host's persistent `--serve` service.
enum DebugProcessMode {
    private static let persistent = Mutex(false)

    static var isPersistent: Bool {
        get { persistent.withLock { $0 } }
        set { persistent.withLock { $0 = newValue } }
    }
}

/// Everything a tool needs at run time; tests build it with fakes.
struct DebugRuntime: Sendable {
    let manager: DebugSessionManager
    let adapters: AdapterEnvironment
    let isPersistent: Bool
    let workingDirectory: URL
    let environment: [String: String]
    /// Pids of the processes whose name matches exactly.
    let processIDs: @Sendable (String) -> [Int]
    /// Time allowed for the adapter start-up sequence.
    var setupBudgetSeconds = DebugLimits.setupBudgetSeconds

    static func live(_ context: FeatureContext) -> DebugRuntime {
        let environment = context.environment
        return DebugRuntime(
            manager: .shared,
            adapters: .live(environment),
            isPersistent: DebugProcessMode.isPersistent,
            workingDirectory: context.workingDirectory,
            environment: environment,
            processIDs: { name in
                guard let result = ProbeRunner.run("/usr/bin/pgrep", ["-x", name], environment: environment),
                      result.status == 0
                else { return [] }
                return result.output.split(whereSeparator: \.isNewline).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            }
        )
    }

    func resolvePath(_ path: String) -> String {
        let expanded = NSString(string: path).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL.path }
        return workingDirectory.appendingPathComponent(expanded).standardizedFileURL.path
    }

    /// Path of a source file for breakpoints: absolute and lexically
    /// normalised only, because the adapter compares it with the path in the
    /// debug symbols. `resolvePath` would rewrite it (on macOS it drops
    /// `/private`).
    func resolveSourcePath(_ path: String) -> String {
        SourcePaths.lexical(path, relativeTo: workingDirectory.path)
    }
}

protocol DebugTool: FeatureTool where Input == DebugArgs, Output == String {
    static var spec: DebugToolSpec { get }
    func perform(_ args: DebugArgs, _ runtime: DebugRuntime) async throws -> String
}

extension DebugTool {
    static var name: String { spec.name }
    static var description: String { spec.description }
    static var inputSchema: String { spec.inputSchema }
    static var presentation: ToolPresentationDefinition { spec.presentation }

    func run(_ input: DebugArgs, context: FeatureContext) async throws -> String {
        try await execute(input, runtime: DebugRuntime.live(context))
    }

    func execute(_ args: DebugArgs, runtime: DebugRuntime) async throws -> String {
        if Self.spec.needsSessionProcess, !runtime.isPersistent {
            throw DebugToolsError.persistentSessionRequired(tool: Self.spec.name)
        }
        let output = try await perform(args, runtime)
        return DebugText.truncate(output, maxBytes: DebugLimits.maximumResultBytes)
    }
}

/// Parsing shared by `debug.start` and `debug.breakpoints`.
enum BreakpointArguments {
    static let description = "Breakpoints as objects: {\"file\": path, \"line\": n, \"condition\"?, \"hitCondition\"?, "
        + "\"logMessage\"?} for a source line, or {\"function\": name, \"condition\"?, \"hitCondition\"?} for a function."

    static func parse(_ args: DebugArgs, runtime: DebugRuntime, allowShorthand: Bool) throws -> BreakpointRequest {
        var request = BreakpointRequest()
        var objects = try args.objects("breakpoints") ?? []
        if allowShorthand, args.string("file") != nil || args.string("function") != nil {
            var shorthand: [String: JSONValue] = [:]
            for key in ["file", "line", "function", "condition", "hitCondition", "logMessage"] {
                if let value = args.value(key) { shorthand[key] = value }
            }
            objects.append(shorthand)
        }
        for object in objects {
            let entry = DebugArgs(object)
            if let function = entry.string("function") {
                request.functions.append(FunctionBreakpoint(
                    name: function, condition: entry.string("condition"), hitCondition: entry.string("hitCondition")
                ))
                continue
            }
            guard let file = entry.string("file") ?? entry.string("path") else {
                throw DebugToolsError.invalidArgument("each breakpoint needs file and line, or function.")
            }
            guard let line = entry.int("line"), line > 0 else {
                throw DebugToolsError.invalidArgument("breakpoint in \(file) needs a positive line.")
            }
            request.source.append((runtime.resolveSourcePath(file), SourceBreakpoint(
                line: line,
                condition: entry.string("condition"),
                hitCondition: entry.string("hitCondition"),
                logMessage: entry.string("logMessage")
            )))
        }
        request.exceptionFilters = args.strings("exceptionFilters")
        return request
    }

    static func render(_ session: DebugSession) async -> String {
        let snapshot = await session.breakpointSnapshot
        var lines: [String] = []
        let files = snapshot.source.keys.sorted().filter { !(snapshot.source[$0] ?? []).isEmpty }
        if !files.isEmpty {
            lines.append("Source breakpoints:")
            for file in files {
                for breakpoint in snapshot.source[file] ?? [] {
                    var line = "  \(file):\(breakpoint.line)"
                    if let actual = breakpoint.actualLine, actual != breakpoint.line { line += " → actual line \(actual)" }
                    line += " " + verification(breakpoint.verified)
                    if let resolved = breakpoint.resolvedPath { line += " as \(resolved)" }
                    if let id = breakpoint.id { line += " (id \(id))" }
                    if let condition = breakpoint.condition { line += " condition: \(condition)" }
                    if let hitCondition = breakpoint.hitCondition { line += " hitCondition: \(hitCondition)" }
                    if let logMessage = breakpoint.logMessage { line += " logMessage: \(logMessage)" }
                    if let message = breakpoint.message?.nilIfBlank { line += " — \(message)" }
                    lines.append(line)
                }
            }
        }
        if !snapshot.functions.isEmpty {
            lines.append("Function breakpoints:")
            for breakpoint in snapshot.functions {
                var line = "  \(breakpoint.name) " + verification(breakpoint.verified)
                if let id = breakpoint.id { line += " (id \(id))" }
                if let condition = breakpoint.condition { line += " condition: \(condition)" }
                if let message = breakpoint.message?.nilIfBlank { line += " — \(message)" }
                lines.append(line)
            }
        }
        let declared = await session.declaredExceptionFilters
        if !snapshot.exceptions.isEmpty {
            lines.append("Exception filters enabled: \(snapshot.exceptions.joined(separator: ", "))")
        }
        if !declared.isEmpty {
            lines.append("Exception filters the adapter declares: "
                + declared.map { "\($0.filter) (\($0.label))" }.joined(separator: ", "))
        }
        if files.isEmpty, snapshot.functions.isEmpty, snapshot.exceptions.isEmpty {
            lines.insert("No breakpoints are set in session \(session.id).", at: 0)
        }
        return lines.joined(separator: "\n")
    }

    private static func verification(_ verified: Bool?) -> String {
        switch verified {
        case true?: return "verified"
        case false?: return "unverified"
        case nil: return "pending"
        }
    }
}

extension DebugArgs {
    var frameCount: Int { DebugText.clamp(int("frames"), default: 5, in: 0 ... 20) }
    var includeLocals: Bool { bool("includeLocals") ?? false }
}
