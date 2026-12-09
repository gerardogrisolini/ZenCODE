import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import DebugTools

@Suite
struct DebugCatalogTests {
    @Test
    func everyToolIsInTheDebugNamespaceWithAUniqueName() {
        let names = DebugToolCatalog.tools.map(\.descriptor.name)
        #expect(names == DebugToolCatalog.specs.map(\.name))
        #expect(Set(names).count == names.count)
        #expect(names.count == 15)
        for name in names { #expect(name.hasPrefix("debug."), "\(name)") }
    }

    /// Project convention: only `local.exec` presents itself as `.execute`.
    @Test
    func noToolUsesTheExecutePresentationKind() {
        for tool in DebugToolCatalog.tools {
            #expect(tool.descriptor.presentation?.kind != .execute, "\(tool.descriptor.name)")
        }
        for spec in DebugToolCatalog.specs { #expect(spec.kind != .execute, "\(spec.name)") }
    }

    @Test
    func schemasAreValidJSONObjectsAndRequiredArgumentsAreDeclared() throws {
        for spec in DebugToolCatalog.specs {
            let schema = try #require(try JSONSerialization.jsonObject(with: Data(spec.inputSchema.utf8)) as? [String: Any])
            #expect(schema["type"] as? String == "object")
            let properties = try #require(schema["properties"] as? [String: Any])
            for name in spec.required { #expect(properties[name] != nil, "\(spec.name).\(name)") }
        }
    }

    @Test
    func descriptionsExplainHowToBuildWithDebugSymbols() {
        for description in [DebugStartTool.spec.description, DebugAdaptersTool.spec.description] {
            for hint in ["swift build", "clang -g", "cargo build", #"go build -gcflags=all="-N -l""#] {
                #expect(description.contains(hint), "\(hint)")
            }
        }
        #expect(DebugStartTool.spec.description.contains("confirm=true"))
        #expect(DebugEvaluateTool.spec.description.contains("lldb commands"))
    }

    /// The host kills a persistent request after the manifest timeout: every
    /// wait must end well before it.
    @Test
    func waitsStayBelowTheHostInvocationTimeout() throws {
        let manifestURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("feature-distribution.json")
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        #expect(manifest["supportsPersistentSession"] as? Bool == true)
        let hostTimeout = try #require(manifest["invocationTimeoutSeconds"] as? Double)
        #expect(hostTimeout == DebugLimits.hostInvocationTimeoutSeconds)
        #expect(DebugLimits.maximumWaitSeconds + DebugLimits.setupBudgetSeconds + 15 <= hostTimeout)
        #expect(DebugLimits.defaultWaitSeconds < DebugLimits.maximumWaitSeconds)
        #expect(DebugLimits.waitSeconds(nil) == DebugLimits.defaultWaitSeconds)
        #expect(DebugLimits.waitSeconds(10_000) == DebugLimits.maximumWaitSeconds)
        #expect(DebugLimits.waitSeconds(-5) == 0)
        #expect(DebugLimits.waitSeconds(.infinity) == DebugLimits.defaultWaitSeconds)
        #expect(DebugStartTool.startDefaultWaitSeconds <= DebugLimits.defaultWaitSeconds)
    }
}

@Suite
struct OneShotModeTests {
    @Test
    func sessionToolsRefuseToRunWithoutThePersistentProcess() async {
        let launcher = FakeLauncher()
        let runtime = Fixture.runtime(launcher, persistent: false)
        let message = await errorMessage { try await DebugStartTool().execute(Fixture.args(#"{"program":"prog"}"#), runtime: runtime) }
        #expect(message?.contains("needs the persistent debug-tools process") == true)
        #expect(message?.contains("Nothing was started") == true)
        #expect(launcher.adapters.isEmpty)
        for spec in DebugToolCatalog.specs where spec.name != "debug.adapters" {
            #expect(spec.needsSessionProcess, "\(spec.name)")
        }
        let wait = await errorMessage { try await DebugWaitTool().execute(DebugArgs(), runtime: runtime) }
        #expect(wait?.contains("debug.wait needs the persistent") == true)
    }

    @Test
    func adapterDetectionWorksOneShot() async throws {
        let output = try await DebugAdaptersTool().execute(DebugArgs(), runtime: Fixture.runtime(FakeLauncher(), persistent: false))
        #expect(output.contains("- lldb-dap: available — /Xcode/usr/bin/lldb-dap — LLVM version 21.0.0 — Swift, C, C++, Objective-C, Rust"))
        #expect(output.contains("- gdb: not available"))
        #expect(output.contains("macOS Developer mode: enabled"))
        #expect(output.contains("this call ran one-shot"))
    }
}

@Suite
struct DebugGateTests {
    @Test
    func onlyAttachCustomAndExecutablePassthroughNeedConfirmation() {
        #expect(DebugGate.reason(mode: "launch", adapter: nil, passthrough: [:], program: "/w/prog") == nil)
        #expect(DebugGate.reason(mode: "launch", adapter: .lldbDap, passthrough: ["sourceMap": .array([])], program: "/w/prog") == nil)
        #expect(DebugGate.reason(mode: "launch", adapter: .debugpy, passthrough: ["justMyCode": .bool(false)], program: "/w/a.py") == nil)
        #expect(DebugGate.reason(mode: "launch", adapter: nil, passthrough: ["program": .string("/w/prog")], program: "/w/prog") == nil)
        #expect(DebugGate.reason(mode: "attach", adapter: nil, passthrough: [:], program: nil)?.contains("attaches") == true)
        #expect(DebugGate.reason(mode: "launch", adapter: .custom, passthrough: [:], program: "/w/prog")?.contains("custom adapter") == true)
        #expect(DebugGate.gatedKeys(
            in: [
                "initCommands": .array([]), "preRunCommands": .array([]), "launchCommands": .array([]),
                "python": .string("/x/python"), "module": .string("http.server"), "code": .string("print(1)"),
                "dlvFlags": .array([]), "miDebuggerPath": .string("/x/gdb"), "runtimeExecutable": .string("/x/node"),
                "program": .string("/other"), "console": .string("integratedTerminal"), "sourceMap": .array([]),
                "disableASLR": .bool(false)
            ],
            program: "/w/prog"
        ) == [
            "code", "console", "dlvFlags", "initCommands", "launchCommands", "miDebuggerPath", "module",
            "preRunCommands", "program", "python", "runtimeExecutable"
        ])
    }

    @Test(arguments: [
        #"{"mode":"attach","pid":4242}"#,
        #"{"mode":"attach","processName":"server"}"#,
        #"{"program":"prog","adapter":"custom","adapterCommand":"/bin/echo"}"#,
        #"{"program":"prog","launchArguments":{"initCommands":["platform shell touch /tmp/x"]}}"#,
        #"{"program":"prog","launchArguments":{"program":"/bin/sh"}}"#,
        #"{"program":"prog","launchArguments":"{\"preRunCommands\":[\"x\"]}"}"#,
        #"{"program":"prog","adapter":"custom","adapterCommand":"/bin/echo","confirm":false}"#,
        #"{"mode":"attach","pid":4242,"confirm":"no"}"#
    ])
    func gatedCallsRefuseWithoutConfirmAndStartNothing(arguments: String) async {
        let launcher = FakeLauncher()
        let probes = ProbeCounter()
        var environment = Fixture.macWithLLDB
        let which = environment.which
        environment.which = { name in
            probes.increment()
            return which(name)
        }
        let runtime = Fixture.runtime(launcher, environment: environment, processIDs: { _ in
            probes.increment()
            return [4242]
        })
        let message = await errorMessage { try await DebugStartTool().execute(Fixture.args(arguments), runtime: runtime) }
        #expect(message?.contains("requires confirm=true") == true, "\(message ?? "no error")")
        #expect(message?.contains("Nothing was started") == true)
        #expect(message?.contains("explicit approval") == true)
        #expect(launcher.adapters.isEmpty)
        #expect(probes.count == 0, "the gate must run before any probe")
        #expect(await runtime.manager.all().isEmpty)
    }

    final class ProbeCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    @Test
    func launchingAProgramWithAPresetNeedsNoConfirmation() async throws {
        let launcher = FakeLauncher()
        let output = try await DebugStartTool().execute(
            Fixture.args(#"{"program":"prog","launchArguments":{"sourceMap":[["/a","/b"]],"program":"/work/prog"}}"#),
            runtime: Fixture.runtime(launcher)
        )
        #expect(output.hasPrefix("Started debug session s1 (lldb-dap, launch /work/prog)."))
        #expect(launcher.last.arguments(of: "launch").first?["sourceMap"] != nil)
    }

    @Test
    func confirmedAttachSendsThePidAndDetachesOnStop() async throws {
        let launcher = FakeLauncher()
        let runtime = Fixture.runtime(launcher, processIDs: { $0 == "server" ? [4242] : [] })
        let output = try await DebugStartTool().execute(
            Fixture.args(#"{"mode":"attach","processName":"server","confirm":true}"#), runtime: runtime
        )
        #expect(output.contains("(lldb-dap, attach)"))
        #expect(launcher.last.commands.contains("attach"))
        #expect(launcher.last.arguments(of: "attach").first?["pid"]?.intValue == 4242)
        _ = try await DebugStopTool().execute(DebugArgs(), runtime: runtime)
        #expect(launcher.last.arguments(of: "disconnect").first?["terminateDebuggee"] == .bool(false))
    }

    @Test
    func attachByNameNeedsExactlyOneProcess() async {
        let none = await errorMessage {
            try await DebugStartTool().execute(
                Fixture.args(#"{"mode":"attach","processName":"ghost","confirm":true}"#), runtime: Fixture.runtime(FakeLauncher())
            )
        }
        #expect(none?.contains("no process named 'ghost'") == true)
        let many = await errorMessage {
            try await DebugStartTool().execute(
                Fixture.args(#"{"mode":"attach","processName":"zsh","confirm":true}"#),
                runtime: Fixture.runtime(FakeLauncher(), processIDs: { _ in [10, 11] })
            )
        }
        #expect(many?.contains("matches 2 processes (10, 11); pass pid") == true)
    }

    @Test
    func aConfirmedCustomAdapterRunsTheGivenCommandOnLoopbackOnly() async throws {
        let launcher = FakeLauncher()
        let environment = Fixture.environment(executables: ["/opt/my-dap"], files: ["/work/prog": Fixture.machO])
        _ = try await DebugStartTool().execute(
            Fixture.args(#"{"program":"prog","adapter":"custom","adapterCommand":"/opt/my-dap","adapterArgs":["--port","{port}"],"adapterTransport":"tcp","adapterHost":"::1","confirm":true}"#),
            runtime: Fixture.runtime(launcher, environment: environment)
        )
        #expect(launcher.launched.first == ResolvedAdapter(
            kind: .custom, executable: "/opt/my-dap", arguments: ["--port", "{port}"], transport: .tcp(host: "::1", port: nil), version: nil
        ))
        let remote = await errorMessage {
            try await DebugStartTool().execute(
                Fixture.args(#"{"program":"prog","adapter":"custom","adapterCommand":"/opt/my-dap","adapterTransport":"tcp","adapterHost":"10.0.0.5","confirm":true}"#),
                runtime: Fixture.runtime(launcher, environment: environment)
            )
        }
        #expect(remote?.contains("only on loopback") == true)
        #expect(launcher.adapters.count == 1)
        let missing = await errorMessage {
            try await DebugStartTool().execute(
                Fixture.args(#"{"program":"prog","adapter":"custom","adapterCommand":"/opt/nope","confirm":true}"#),
                runtime: Fixture.runtime(launcher, environment: environment)
            )
        }
        #expect(missing?.contains("not found or not executable") == true)
    }
}

@Suite
struct DeveloperModeTests {
    private var disabled: AdapterEnvironment {
        var environment = Fixture.macWithLLDB
        environment.developerMode = { .disabled }
        return environment
    }

    @Test
    func adaptersReportADisabledDeveloperMode() async throws {
        let output = try await DebugAdaptersTool().execute(DebugArgs(), runtime: Fixture.runtime(FakeLauncher(), environment: disabled))
        #expect(output.contains("macOS Developer mode: DISABLED"))
        #expect(output.contains("sudo DevToolsSecurity -enable"))
        #expect(output.contains("Developer Tools Access"))
    }

    @Test(arguments: [#"{"program":"prog"}"#, #"{"mode":"attach","pid":4242,"confirm":true}"#])
    func startFailsAtOnceWithTheFixInsteadOfTimingOut(arguments: String) async {
        let launcher = FakeLauncher()
        let started = Date()
        let message = await errorMessage {
            try await DebugStartTool().execute(Fixture.args(arguments), runtime: Fixture.runtime(launcher, environment: disabled))
        }
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(message?.contains("macOS Developer mode is disabled") == true)
        #expect(message?.contains("sudo DevToolsSecurity -enable") == true)
        #expect(message?.contains("Developer Tools Access") == true)
        #expect(message?.contains("Nothing was started") == true)
        #expect(launcher.adapters.isEmpty)
    }

    @Test
    func theCheckAppliesOnlyToLLDBOnMacOSAndCanBeOverridden() async throws {
        let launcher = FakeLauncher()
        let overridden = try await DebugStartTool().execute(
            Fixture.args(#"{"program":"prog","ignoreDeveloperMode":true}"#), runtime: Fixture.runtime(launcher, environment: disabled)
        )
        #expect(overridden.contains("Started debug session s1"))

        var python = Fixture.environment(
            onPath: ["python3": "/usr/bin/python3"],
            probes: ["/usr/bin/python3 -c import debugpy; print(debugpy.__version__)": (0, "1.8.2")],
            files: ["/work/app.py": Data("print(1)".utf8)]
        )
        python.developerMode = { .disabled }
        let output = try await DebugStartTool().execute(
            Fixture.args(#"{"program":"app.py"}"#), runtime: Fixture.runtime(FakeLauncher(), environment: python)
        )
        #expect(output.contains("(debugpy, launch /work/app.py)"))
    }

    @Test
    func aStartTimeoutExplainsDeveloperModeWhenItsStateIsUnknown() async {
        var environment = Fixture.macWithLLDB
        environment.developerMode = { .unknown }
        let launcher = FakeLauncher(.init(neverInitialized: true))
        let runtime = Fixture.runtime(launcher, environment: environment, setupBudget: 0.3)
        let message = await errorMessage { try await DebugStartTool().execute(Fixture.args(#"{"program":"prog"}"#), runtime: runtime) }
        #expect(message?.contains("did not become ready") == true)
        #expect(message?.contains("Possible cause: macOS Developer mode may be disabled") == true)
        #expect(message?.contains("sudo DevToolsSecurity -enable") == true)
        #expect(await runtime.manager.all().isEmpty)
        #expect(launcher.last.isClosed)
    }
}
