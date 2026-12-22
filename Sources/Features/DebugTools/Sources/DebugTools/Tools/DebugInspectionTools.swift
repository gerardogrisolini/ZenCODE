import FeatureKit
import Foundation
import ToolCore

struct DebugThreadsTool: DebugTool {
    static let spec = FeatureToolSpec(
        name: "debug.threads",
        description: "Lists the threads of the debugged program with their ids; the thread of the last stop is marked.",
        params: [.session],
        title: "Threads", action: "List", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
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
    static let spec = FeatureToolSpec(
        name: "debug.stack",
        description: "Shows the call stack of a stopped thread: frame index, frame id, function, and source file:line.",
        params: [
            .session, .threadId,
            FeatureToolParameter("startFrame", .integer, "First frame index (default 0)."),
            FeatureToolParameter("levels", .integer, "Number of frames, 1-100 (default 20).")
        ],
        title: "Call stack", action: "Read", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let start = max(args.int("startFrame") ?? 0, 0)
        let levels = FeatureText.clamp(args.int("levels"), default: 20, in: 1 ... 100)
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
    static let spec = FeatureToolSpec(
        name: "debug.variables",
        description: "Shows the scopes and variables of a stack frame of a stopped thread, or expands a structured value "
            + "through its variablesReference (the [ref N] shown next to a value). depth expands children "
            + "recursively; limit caps the variables per level.",
        params: [
            .session, .threadId,
            FeatureToolParameter("frame", .integer, "Frame index in the thread's stack (default 0, the top frame)."),
            FeatureToolParameter("frameId", .integer, "Frame id from debug.stack, instead of frame."),
            FeatureToolParameter("variablesReference", .integer, "Expand this reference instead of listing a frame's scopes."),
            FeatureToolParameter("scope", .string, "Only the scope with this name (for example Locals, Globals, Registers)."),
            FeatureToolParameter("depth", .integer, "Levels of children to expand, 0-3 (default 0)."),
            FeatureToolParameter("limit", .integer, "Variables per level, 1-200 (default 50).")
        ],
        title: "Variables", action: "Read", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let depth = FeatureText.clamp(args.int("depth"), default: 0, in: 0 ... 3)
        let limit = FeatureText.clamp(args.int("limit"), default: 50, in: 1 ... 200)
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
    static let spec = FeatureToolSpec(
        name: "debug.evaluate",
        description: "Evaluates an expression in a stack frame of a stopped thread. context: watch (default) evaluates an "
            + "expression in the program's language; repl sends the text to the adapter's debug console — with "
            + "lldb-dap that accepts lldb commands (for example `bt`, `frame variable`, `register read`; prefix an "
            + "expression with `expression --` or `p`); hover evaluates without side effects when the adapter "
            + "supports it. Evaluation can call functions in the program and change its state.",
        params: [
            .session,
            FeatureToolParameter("expression", .string, "Expression, or debugger command with context=repl."),
            FeatureToolParameter("context", .string, "watch (default), repl, or hover.", allowed: ["watch", "repl", "hover"]),
            .threadId,
            FeatureToolParameter("frame", .integer, "Frame index in the thread's stack (default 0)."),
            FeatureToolParameter("frameId", .integer, "Frame id from debug.stack, instead of frame.")
        ],
        required: ["expression"],
        title: "Debugger", action: "Evaluate", kind: .other, target: ["expression"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let expression = try args.requireString("expression")
        let context = try args.option("context", ["watch", "repl", "hover"]) ?? "watch"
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
    static let spec = FeatureToolSpec(
        name: "debug.setVariable",
        description: "Assigns a new value to a variable of a stopped program. The variable is looked up by name in the scopes "
            + "of the frame (arguments, locals), or in the container given by variablesReference.",
        params: [
            .session,
            FeatureToolParameter("name", .string, "Variable name."),
            FeatureToolParameter("value", .string, "New value, as an expression in the program's language."),
            FeatureToolParameter("variablesReference", .integer, "Container reference (a scope or a structured value); default: the frame scope that declares the variable."),
            .threadId,
            FeatureToolParameter("frame", .integer, "Frame index in the thread's stack (default 0)."),
            FeatureToolParameter("frameId", .integer, "Frame id from debug.stack, instead of frame.")
        ],
        required: ["name", "value"],
        title: "Variable", action: "Set", kind: .edit, target: ["name"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let name = try args.requireString("name")
        guard let value = args.value("value")?.flexibleStringValue else { throw FeatureArgumentError.missing("value") }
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
    static let spec = FeatureToolSpec(
        name: "debug.output",
        description: "Reads the output captured in a session: the program's stdout and stderr, the adapter's console messages, "
            + "and the adapter's own stderr. The buffer keeps the last \(DebugLimits.outputBufferBytes / 1024) KiB. "
            + "Without offset it continues from the last output already reported; the reply ends with the offset to continue from.",
        params: [
            .session,
            FeatureToolParameter("offset", .integer, "Byte offset to read from (0 for the oldest output still buffered)."),
            FeatureToolParameter("category", .string, "all (default), stdout, stderr, console, or adapter.", allowed: ["all", "stdout", "stderr", "console", "adapter"]),
            FeatureToolParameter("maxBytes", .integer, "Byte budget, 256-\(DebugLimits.maximumOutputBytes) (default \(DebugLimits.defaultOutputBytes))."),
            FeatureToolParameter("maxLines", .integer, "Line budget, 1-2000 (default \(DebugLimits.defaultOutputLines)).")
        ],
        title: "Debug output", action: "Read", kind: .read, target: ["sessionId"]
    )

    func perform(_ args: FeatureArguments, _ runtime: DebugRuntime) async throws -> String {
        let session = try await runtime.manager.session(args.string("sessionId"))
        let category = try args.option("category", ["all", "stdout", "stderr", "console", "adapter"]) ?? "all"
        let slice = await session.readOutput(
            from: args.int("offset"),
            categories: category == "all" ? nil : [category],
            maxBytes: FeatureText.clamp(args.int("maxBytes"), default: DebugLimits.defaultOutputBytes, in: 256 ... DebugLimits.maximumOutputBytes),
            maxLines: FeatureText.clamp(args.int("maxLines"), default: DebugLimits.defaultOutputLines, in: 1 ... 2000)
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
