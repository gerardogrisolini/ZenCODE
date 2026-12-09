import Foundation
import Testing
import ToolCore
@testable import DebugTools

/// A real file reached through a real symlink, in a scratch directory.
private struct LinkedSource {
    let root: URL
    /// Path through the symlinked directory, as a user would type it.
    let linked: String
    /// `realpath(3)` of the same file.
    let real: String

    init() throws {
        root = try Fixture.temporaryDirectory()
        let directory = root.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("int main(void) { return 0; }\n".utf8).write(to: directory.appendingPathComponent("main.c"))
        // The scratch root may itself sit behind a symlink (/var on macOS):
        // build the link path from the root as given, never resolved.
        try FileManager.default.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: directory.path)
        linked = SourcePaths.lexical(root.path + "/link/main.c", relativeTo: "/")
        real = try #require(SourcePaths.realPath(linked))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite
struct SourcePathTests {
    @Test
    func lexicalNormalisationKeepsSymlinksAndThePrivatePrefix() {
        #expect(SourcePaths.lexical("/private/tmp/x/prog.swift", relativeTo: "/work") == "/private/tmp/x/prog.swift")
        #expect(SourcePaths.lexical("/tmp/x/prog.swift", relativeTo: "/work") == "/tmp/x/prog.swift")
        #expect(SourcePaths.lexical("/private/tmp/x/../y/./a.swift", relativeTo: "/work") == "/private/tmp/y/a.swift")
        #expect(SourcePaths.lexical("//private//var/a.c/", relativeTo: "/work") == "/private/var/a.c")
        #expect(SourcePaths.lexical("src/../main.c", relativeTo: "/private/var/work") == "/private/var/work/main.c")
        #expect(SourcePaths.lexical("../../../main.c", relativeTo: "/work") == "/main.c")
        #expect(SourcePaths.lexical("~/src/a.c", relativeTo: "/work") == NSString(string: "~").expandingTildeInPath + "/src/a.c")

        let runtime = Fixture.runtime(FakeLauncher())
        #expect(runtime.resolveSourcePath("/private/tmp/x/prog.swift") == "/private/tmp/x/prog.swift")
        #expect(runtime.resolveSourcePath("main.c") == "/work/main.c")
    }

    @Test
    func lexicalNormalisationDoesNotResolveARealSymlink() throws {
        let source = try LinkedSource()
        defer { source.remove() }
        #expect(source.linked.hasSuffix("/link/main.c"))
        #expect(source.real.hasSuffix("/real/main.c"))
        #expect(SourcePaths.lexical(source.linked, relativeTo: "/work") == source.linked)
    }

    @Test
    func aliasesNameTheSameFileThroughARealSymlink() throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let aliases = SourcePaths.aliases(of: source.linked)
        #expect(aliases.first == source.linked)
        #expect(aliases.contains(source.real))
        #expect(Set(aliases).count == aliases.count)
        let identity = try #require(SourcePaths.identity(of: source.linked))
        for alias in aliases { #expect(SourcePaths.identity(of: alias) == identity) }

        // Starting from the real path the symlink cannot be discovered, but the real path stays first.
        let fromReal = SourcePaths.aliases(of: source.real)
        #expect(fromReal.first == source.real)
        #expect(!fromReal.contains(source.linked))

        #if os(macOS)
        // realpath keeps /private; the variant without it is the same file and is offered too.
        if source.real.hasPrefix("/private/") {
            let short = String(source.real.dropFirst("/private".count))
            #expect(aliases.contains(short))
            #expect(SourcePaths.aliases(of: short) == [short, source.real])
            #expect(SourcePaths.aliases(of: source.real) == [source.real, short])
        }
        #endif
    }

    @Test
    func aliasesKeepOnlyExistingPathsOfTheSameFile() throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let missing = source.root.path + "/link/missing.c"
        #expect(SourcePaths.aliases(of: missing) == [missing])
        #expect(SourcePaths.aliases(of: "/nonexistent-\(UUID().uuidString)/a.c").count == 1)

        // Another file with the same name is not an alias.
        let other = source.root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: other.appendingPathComponent("main.c"))
        let otherPath = SourcePaths.lexical(source.root.path + "/other/main.c", relativeTo: "/")
        #expect(!SourcePaths.aliases(of: source.linked).contains(otherPath))
        #expect(Set(SourcePaths.aliases(of: otherPath)).isDisjoint(with: SourcePaths.aliases(of: source.linked)))
    }
}

/// Breakpoints on a file with several paths, against the fake adapter.
@Suite
struct BreakpointAliasFlowTests {
    private func start(_ launcher: FakeLauncher, _ arguments: String) async throws -> (DebugRuntime, String) {
        let runtime = Fixture.runtime(launcher)
        return (runtime, try await DebugStartTool().execute(Fixture.args(arguments), runtime: runtime))
    }

    private func list(_ runtime: DebugRuntime) async throws -> String {
        try await DebugBreakpointsTool().execute(DebugArgs(), runtime: runtime)
    }

    /// Lines of `output` that report a breakpoint of the scratch source (frames of the fake program live in /src).
    private func breakpointLines(_ output: String, _ source: LinkedSource, line: Int? = nil) -> Int {
        output.split(separator: "\n").count { text in
            text.hasPrefix("  \(source.linked):") && (line.map { text.hasPrefix("  \(source.linked):\($0) ") } ?? true)
        }
    }

    /// Last `setBreakpoints` lines the adapter received for each source path.
    private func adapterState(_ adapter: FakeAdapter) -> [String: [Int]] {
        var state: [String: [Int]] = [:]
        for request in adapter.arguments(of: "setBreakpoints") {
            guard let path = request["source"]?["path"]?.stringValue else { continue }
            state[path] = (request["breakpoints"]?.arrayValue ?? []).compactMap { $0["line"]?.intValue }
        }
        return state
    }

    @Test
    func breakpointSetThroughASymlinkIsVerifiedByTheRealPath() async throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let launcher = FakeLauncher(.init(verifiedSourcePaths: [source.real]))
        let (runtime, output) = try await start(
            launcher, #"{"program":"prog","breakpoints":[{"file":"\#(source.linked)","line":1}]}"#
        )
        // Reported once, with the path the user gave and the alias that resolved.
        #expect(breakpointLines(output, source, line: 1) == 1)
        let id = try #require(await verifiedID(runtime, source.linked))
        #expect(id > 1)
        #expect(output.contains("  \(source.linked):1 verified as \(source.real) (id \(id))"))
        #expect(!output.contains("unverified"))

        // Every alias was offered to the adapter before the program ran.
        let commands = launcher.last.commands
        let sent = launcher.last.arguments(of: "setBreakpoints").compactMap { $0["source"]?["path"]?.stringValue }
        #expect(sent.first == source.linked)
        #expect(Set(sent) == Set(SourcePaths.aliases(of: source.linked)))
        #expect(try #require(commands.lastIndex(of: "setBreakpoints")) < (try #require(commands.firstIndex(of: "configurationDone"))))

        let listed = try await list(runtime)
        #expect(breakpointLines(listed, source, line: 1) == 1)
        #expect(listed.contains("  \(source.linked):1 verified as \(source.real)"))
    }

    private func verifiedID(_ runtime: DebugRuntime, _ path: String) async throws -> Int? {
        let session = try await runtime.manager.session(nil)
        return await session.breakpointSnapshot.source[path]?.first?.id
    }

    @Test
    func aliasesThatAllResolveAreListedOnceAndKeptOnceInTheAdapter() async throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let launcher = FakeLauncher()  // verifies every path
        let (runtime, output) = try await start(
            launcher, #"{"program":"prog","breakpoints":[{"file":"\#(source.linked)","line":1},{"file":"\#(source.linked)","line":3,"logMessage":"x"}]}"#
        )
        #expect(breakpointLines(output, source) == 2)
        #expect(output.contains("  \(source.linked):1 verified (id 1)"))
        #expect(output.contains("  \(source.linked):3 verified (id 2) logMessage: x"))
        #expect(!output.contains(" as "))
        // The duplicates were withdrawn: only the first alias still holds the breakpoints.
        let state = adapterState(launcher.last)
        #expect(state[source.linked] == [1, 3])
        #expect(state.count == SourcePaths.aliases(of: source.linked).count)
        for (path, lines) in state where path != source.linked { #expect(lines.isEmpty) }

        // Adding a line keeps the resolved ones where they are and offers only the new one to every alias.
        let added = try await DebugBreakpointsTool().execute(
            Fixture.args(#"{"action":"set","file":"\#(source.real)","line":2}"#), runtime: runtime
        )
        #expect(breakpointLines(added, source) == 3)
        #expect(added.contains("  \(source.linked):2 verified"))
        #expect(!added.contains("  \(source.real):"))
        let after = adapterState(launcher.last)
        #expect(after[source.linked] == [1, 2, 3])
        for (path, lines) in after where path != source.linked { #expect(lines.isEmpty) }
    }

    @Test
    func setAndClearThroughAnyAliasActOnOneLogicalFile() async throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let launcher = FakeLauncher(.init(verifiedSourcePaths: [source.real]))
        let (runtime, _) = try await start(launcher, #"{"program":"prog"}"#)
        let tool = DebugBreakpointsTool()
        _ = try await tool.execute(Fixture.args(#"{"action":"set","file":"\#(source.linked)","line":1}"#), runtime: runtime)
        // The same line through the real path replaces the breakpoint instead of adding one.
        let replaced = try await tool.execute(
            Fixture.args(#"{"action":"set","file":"\#(source.real)","line":1,"condition":"a > 0"}"#), runtime: runtime
        )
        #expect(breakpointLines(replaced, source) == 1)
        #expect(replaced.contains("  \(source.linked):1 verified as \(source.real)"))
        #expect(replaced.contains("condition: a > 0"))
        let second = try await tool.execute(Fixture.args(#"{"action":"set","file":"\#(source.real)","line":2}"#), runtime: runtime)
        #expect(breakpointLines(second, source) == 2)
        // Verified breakpoints live under the alias that resolved them only.
        #expect(adapterState(launcher.last)[source.real] == [1, 2])
        // The new line stayed pending under the other aliases, the resolved one was not repeated there.
        #expect(adapterState(launcher.last)[source.linked] == [2])
        #expect(!second.contains("  \(source.real):"))

        // Clearing one line through one alias, then the file through another.
        let one = try await tool.execute(Fixture.args(#"{"action":"clear","file":"\#(source.real)","line":1}"#), runtime: runtime)
        #expect(breakpointLines(one, source) == 1)
        #expect(one.contains("  \(source.linked):2 verified as \(source.real)"))
        let cleared = try await tool.execute(Fixture.args(#"{"action":"clear","file":"\#(source.linked)"}"#), runtime: runtime)
        #expect(cleared.hasPrefix("No breakpoints are set in session s1."))
        let state = adapterState(launcher.last)
        #expect(Set(state.keys) == Set(SourcePaths.aliases(of: source.linked)))
        for lines in state.values { #expect(lines.isEmpty) }
        let session = try await runtime.manager.session(nil)
        #expect(await session.sourceFileAliases.isEmpty)
    }

    @Test
    func clearAllRemovesTheBreakpointsOfEveryAlias() async throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let launcher = FakeLauncher(.init(verifiedSourcePaths: []))
        let (runtime, output) = try await start(
            launcher, #"{"program":"prog","breakpoints":[{"file":"\#(source.linked)","line":1}]}"#
        )
        #expect(output.contains("  \(source.linked):1 unverified (id 1) — no location"))
        // Unverified everywhere: it stays pending under every alias.
        for lines in adapterState(launcher.last).values { #expect(lines == [1]) }
        let all = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear","all":true}"#), runtime: runtime)
        #expect(all.hasPrefix("No breakpoints are set in session s1."))
        let state = adapterState(launcher.last)
        #expect(state.count == SourcePaths.aliases(of: source.linked).count)
        for lines in state.values { #expect(lines.isEmpty) }
    }

    @Test
    func breakpointEventForAnAliasUpdatesTheLogicalBreakpoint() async throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let launcher = FakeLauncher(.init(verifiedSourcePaths: []))
        let (runtime, output) = try await start(
            launcher, #"{"program":"prog","breakpoints":[{"file":"\#(source.linked)","line":1}]}"#
        )
        #expect(output.contains("  \(source.linked):1 unverified (id 1)"))
        // The fake numbers breakpoints in request order: the one sent with the real path.
        let sent = launcher.last.arguments(of: "setBreakpoints").compactMap { $0["source"]?["path"]?.stringValue }
        let realID = try #require(sent.firstIndex(of: source.real)) + 1
        #expect(realID > 1)
        launcher.last.emit(
            event: "breakpoint",
            body: Fixture.json(#"{"reason":"changed","breakpoint":{"id":\#(realID),"verified":true,"line":2}}"#)
        )
        let expected = "  \(source.linked):1 → actual line 2 verified as \(source.real) (id \(realID))"
        #expect(await eventually { (try? await list(runtime))?.contains(expected) == true })
        let listed = try await list(runtime)
        #expect(breakpointLines(listed, source, line: 1) == 1)
        #expect(!listed.contains("no location"))

        // An event for an id of no breakpoint changes nothing.
        launcher.last.emit(event: "breakpoint", body: Fixture.json(#"{"reason":"changed","breakpoint":{"id":999,"verified":false}}"#))
        launcher.last.emit(event: "breakpoint", body: Fixture.json(#"{"reason":"changed","breakpoint":{"id":\#(realID),"verified":false}}"#))
        #expect(await eventually { (try? await list(runtime))?.contains("  \(source.linked):1 unverified (id 1)") == true })
    }

    @Test
    func aliasesVerifiedLaterByEventsAreKeptOnceInTheAdapter() async throws {
        let source = try LinkedSource()
        defer { source.remove() }
        let launcher = FakeLauncher(.init(verifiedSourcePaths: []))
        let (runtime, _) = try await start(
            launcher, #"{"program":"prog","breakpoints":[{"file":"\#(source.linked)","line":1,"logMessage":"x"}]}"#
        )
        let aliases = SourcePaths.aliases(of: source.linked)
        // Like gdb once the symbols are loaded: every pending alias resolves.
        for id in 1 ... aliases.count {
            launcher.last.emit(event: "breakpoint", body: Fixture.json(#"{"reason":"changed","breakpoint":{"id":\#(id),"verified":true,"line":1}}"#))
        }
        #expect(await eventually {
            let state = adapterState(launcher.last)
            return state[source.linked] == [1] && state.filter { $0.key != source.linked }.allSatisfy(\.value.isEmpty)
        })
        let listed = try await list(runtime)
        #expect(breakpointLines(listed, source) == 1)
        #expect(listed.contains("  \(source.linked):1 verified (id 1) logMessage: x"))
        let session = try await runtime.manager.session(nil)
        #expect(await session.breakpointSnapshot.source[source.linked]?.first?.aliasStates.map(\.path) == [source.linked])
    }

    @Test
    func missingFileKeepsWorkingWithTheLexicalPathOnly() async throws {
        let launcher = FakeLauncher()
        let missing = "/private/tmp/debug-tools-missing-\(UUID().uuidString)/src/../prog.swift"
        let expected = SourcePaths.lexical(missing, relativeTo: "/")
        #expect(expected.hasPrefix("/private/tmp/") && expected.hasSuffix("/prog.swift") && !expected.contains(".."))
        let (runtime, output) = try await start(launcher, #"{"program":"prog","breakpoints":[{"file":"\#(missing)","line":4}]}"#)
        #expect(output.contains("  \(expected):4 verified (id 1)"))
        #expect(launcher.last.arguments(of: "setBreakpoints").compactMap { $0["source"]?["path"]?.stringValue } == [expected])

        let cleared = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear","file":"\#(missing)"}"#), runtime: runtime)
        #expect(cleared.hasPrefix("No breakpoints are set in session s1."))
        #expect(adapterState(launcher.last) == [expected: []])
        // Clearing a file that never had breakpoints still reaches the adapter, as before.
        _ = try await DebugBreakpointsTool().execute(Fixture.args(#"{"action":"clear","file":"/work/never.c"}"#), runtime: runtime)
        #expect(adapterState(launcher.last)["/work/never.c"] == [])
    }
}
