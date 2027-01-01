import Foundation
import ToolCore

/// What a program path looks like, for automatic adapter selection.
enum ProgramKind: String, Sendable {
    case machO, elf, goBinary, python, goSource, javascript, dotnet, unknown

    static func classify(_ path: String, _ environment: AdapterEnvironment) -> ProgramKind {
        let lower = path.lowercased()
        if environment.isDirectory(path) {
            return environment.fileExists(path + "/go.mod") ? .goSource : .unknown
        }
        if lower.hasSuffix(".py") || lower.hasSuffix(".pyw") { return .python }
        if lower.hasSuffix(".go") { return .goSource }
        if lower.hasSuffix(".js") || lower.hasSuffix(".mjs") || lower.hasSuffix(".cjs") || lower.hasSuffix(".ts") {
            return .javascript
        }
        if lower.hasSuffix(".dll") { return .dotnet }
        guard let head = environment.readHead(path, 256 * 1024), head.count >= 4 else { return .unknown }
        let magic = [UInt8](head.prefix(4))
        let machOMagics: [[UInt8]] = [
            [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE],
            [0xCA, 0xFE, 0xBA, 0xBE], [0xBE, 0xBA, 0xFE, 0xCA]
        ]
        let isELF = magic == [0x7F, 0x45, 0x4C, 0x46]
        if isELF || machOMagics.contains(magic) {
            if head.range(of: Data("Go build ID:".utf8)) != nil || head.range(of: Data("Go buildinf:".utf8)) != nil {
                return .goBinary
            }
            return isELF ? .elf : .machO
        }
        if magic[0] == 0x23, magic[1] == 0x21 {
            let firstLine = String(decoding: head.prefix(200), as: UTF8.self).split(whereSeparator: \.isNewline).first ?? ""
            if firstLine.contains("python") { return .python }
            if firstLine.contains("node") { return .javascript }
        }
        return .unknown
    }

    /// Preset adapters to try, in order.
    var candidates: [AdapterKind] {
        switch self {
        case .machO, .elf: return [.lldbDap, .gdb]
        case .goBinary: return [.dlv, .lldbDap, .gdb]
        case .python: return [.debugpy]
        case .goSource: return [.dlv]
        case .javascript: return [.jsDebug]
        case .dotnet: return [.netcoredbg]
        case .unknown: return []
        }
    }
}

enum AdapterSelector {
    /// Picks the adapter for `program`, or the requested preset.
    static func select(
        requested: AdapterKind?,
        program: String?,
        environment: AdapterEnvironment
    ) throws -> ResolvedAdapter {
        if let requested {
            let status = AdapterDetector.detect(requested, environment)
            guard let resolved = status.resolved else {
                throw DebugToolsError.adapterUnavailable(
                    "Debug adapter '\(requested.rawValue)' is not available. \(status.note ?? "") Nothing was installed."
                )
            }
            return resolved
        }
        // Attaching by pid without a program: a native debugger is the only sensible default.
        let kind = program.map { ProgramKind.classify($0, environment) } ?? .machO
        let subject = program ?? "the process"
        guard !kind.candidates.isEmpty else {
            throw DebugToolsError.adapterUnavailable(
                "Unable to choose a debug adapter for \(subject): it is not a Mach-O or ELF binary, a .py file, or a Go "
                    + "program. Pass adapter explicitly (\(AdapterKind.allCases.map(\.rawValue).joined(separator: ", ")))."
            )
        }
        var notes: [String] = []
        for candidate in kind.candidates {
            let status = AdapterDetector.detect(candidate, environment)
            if let resolved = status.resolved { return resolved }
            notes.append("\(candidate.rawValue): \(status.note ?? "unavailable")")
        }
        throw DebugToolsError.adapterUnavailable(
            "No debug adapter is available for \(subject) (\(kind.rawValue)). Nothing was installed.\n"
                + notes.map { "- \($0)" }.joined(separator: "\n")
        )
    }
}

/// Adapter-specific `launch` and `attach` arguments built from the common tool arguments.
enum AdapterArguments {
    static func launch(
        kind: AdapterKind,
        program: String,
        programKind: ProgramKind,
        args: [String],
        cwd: String,
        env: [String: String],
        stopOnEntry: Bool
    ) -> [String: JSONValue] {
        let envObject = JSONValue.object(env.mapValues { .string($0) })
        var result: [String: JSONValue] = [
            "program": .string(program),
            "args": .array(args.map { .string($0) }),
            "cwd": .string(cwd)
        ]
        switch kind {
        case .lldbDap:
            // Every lldb-dap and lldb-vscode release accepts the KEY=VALUE array form.
            result["env"] = .array(env.sorted { $0.key < $1.key }.map { .string("\($0.key)=\($0.value)") })
            result["stopOnEntry"] = .bool(stopOnEntry)
        case .gdb:
            result["env"] = envObject
            result["stopAtBeginningOfMainSubprogram"] = .bool(stopOnEntry)
        case .debugpy:
            result["env"] = envObject
            result["stopOnEntry"] = .bool(stopOnEntry)
            result["console"] = .string("internalConsole")
        case .dlv:
            result["env"] = envObject
            result["stopOnEntry"] = .bool(stopOnEntry)
            result["mode"] = .string(programKind == .goSource ? "debug" : "exec")
        case .jsDebug:
            result["env"] = envObject
            result["stopOnEntry"] = .bool(stopOnEntry)
            result["type"] = .string("pwa-node")
            result["console"] = .string("internalConsole")
        case .netcoredbg:
            result["env"] = envObject
            result["stopAtEntry"] = .bool(stopOnEntry)
        case .custom:
            result["env"] = envObject
            result["stopOnEntry"] = .bool(stopOnEntry)
        }
        return result
    }

    static func attach(kind: AdapterKind, pid: Int, program: String?) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        switch kind {
        case .lldbDap, .gdb, .custom:
            result["pid"] = .int(pid)
        case .debugpy:
            result["processId"] = .int(pid)
        case .dlv:
            result["mode"] = .string("local")
            result["processId"] = .int(pid)
        case .jsDebug:
            result["type"] = .string("pwa-node")
            result["processId"] = .string(String(pid))
        case .netcoredbg:
            result["processId"] = .int(pid)
        }
        if let program { result["program"] = .string(program) }
        return result
    }

    static func initialize(kind: AdapterKind) -> JSONValue {
        .object([
            "clientID": .string("zencode"),
            "clientName": .string("ZenCODE debug-tools"),
            "adapterID": .string(kind.adapterID),
            "locale": .string("en-US"),
            "linesStartAt1": .bool(true),
            "columnsStartAt1": .bool(true),
            "pathFormat": .string("path"),
            "supportsVariableType": .bool(true),
            "supportsVariablePaging": .bool(false),
            "supportsRunInTerminalRequest": .bool(false),
            "supportsStartDebuggingRequest": .bool(false),
            "supportsMemoryReferences": .bool(false),
            "supportsProgressReporting": .bool(false),
            "supportsInvalidatedEvent": .bool(false)
        ])
    }
}

/// Cooperative gate: which calls need `confirm=true`. The preflight of
/// `debug.start` asks for the user's approval of the same calls.
enum DebugGate {
    /// Fragments of passthrough keys that make an adapter run commands or
    /// executables other than `program` (lldb `initCommands`, debugpy
    /// `python`, dlv `dlvFlags`, cppdbg `miDebuggerPath`, `runtimeExecutable`, …).
    static let executableKeyFragments = [
        "command", "executable", "shell", "terminal", "python", "sudo", "flags", "debugger", "debugserver",
        "adapterpath", "pipe", "runtime", "binary", "script", "launcher"
    ]
    /// Short keys matched exactly, so harmless options such as `justMyCode` stay ungated.
    static let executableExactKeys: Set<String> = ["code", "module", "target", "console"]

    /// Passthrough keys that require confirmation, sorted.
    static func gatedKeys(in passthrough: [String: JSONValue], program: String?) -> [String] {
        passthrough.compactMap { key, value -> String? in
            let lower = key.lowercased()
            if lower == "program" {
                return value.stringValue == program ? nil : key
            }
            if executableExactKeys.contains(lower) { return key }
            return executableKeyFragments.contains { lower.contains($0) } ? key : nil
        }.sorted()
    }

    /// The reason a `debug.start` call needs confirmation, or nil.
    static func reason(
        mode: String,
        adapter: AdapterKind?,
        passthrough: [String: JSONValue],
        program: String?
    ) -> String? {
        var reasons: [String] = []
        if mode == "attach" { reasons.append("it attaches to an existing process") }
        if adapter == .custom { reasons.append("it runs a custom adapter command") }
        let keys = gatedKeys(in: passthrough, program: program)
        if !keys.isEmpty {
            reasons.append("the passthrough arguments (\(keys.joined(separator: ", "))) can run executables other than program")
        }
        return reasons.isEmpty ? nil : reasons.joined(separator: " and ")
    }
}
