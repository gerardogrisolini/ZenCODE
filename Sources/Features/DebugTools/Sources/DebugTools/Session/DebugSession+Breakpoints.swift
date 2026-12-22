import Foundation
import ToolCore

extension DebugSession {
    // MARK: - Breakpoints

    var breakpointSnapshot: (source: [String: [SourceBreakpoint]], functions: [FunctionBreakpoint], exceptions: [String]) {
        var source: [String: [SourceBreakpoint]] = [:]
        for file in sourceFiles { source[file.path] = file.breakpoints }
        return (source, functionBreakpoints, exceptionFilters)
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
    func update(breakpoint: JSONValue) {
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
}
