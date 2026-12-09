import Foundation
import Testing
import ToolCore
@testable import DebugTools

@Suite
struct AdapterDetectionTests {
    @Test
    func macOSFindsLLDBThroughXcrunAndReportsItsVersion() {
        let status = AdapterDetector.detect(.lldbDap, Fixture.macWithLLDB)
        #expect(status.resolved?.executable == "/Xcode/usr/bin/lldb-dap")
        #expect(status.resolved?.version == "LLVM version 21.0.0")
        #expect(status.resolved?.transport == .stdio)
        #expect(AdapterKind.lldbDap.languages == ["Swift", "C", "C++", "Objective-C", "Rust"])
    }

    @Test
    func macOSFallsBackToPathWhenXcrunFails() {
        let environment = Fixture.environment(
            onPath: ["xcrun": "/usr/bin/xcrun", "lldb-dap": "/opt/llvm/bin/lldb-dap"],
            probes: ["/usr/bin/xcrun -f lldb-dap": (72, "xcrun: error: unable to find utility")]
        )
        #expect(AdapterDetector.detect(.lldbDap, environment).resolved?.executable == "/opt/llvm/bin/lldb-dap")
    }

    @Test
    func linuxFindsLLDBNextToTheResolvedSwift() {
        let environment = Fixture.environment(
            platform: .linux,
            onPath: ["swift": "/usr/local/bin/swift"],
            executables: ["/opt/swift-6.4/usr/bin/lldb-dap"],
            symlinks: ["/usr/local/bin/swift": "/opt/swift-6.4/usr/bin/swift"]
        )
        #expect(AdapterDetector.detect(.lldbDap, environment).resolved?.executable == "/opt/swift-6.4/usr/bin/lldb-dap")
    }

    @Test
    func linuxAcceptsTheLegacyAndVersionedNames() {
        let legacy = Fixture.environment(platform: .linux, onPath: ["lldb-vscode": "/usr/bin/lldb-vscode"])
        #expect(AdapterDetector.detect(.lldbDap, legacy).resolved?.executable == "/usr/bin/lldb-vscode")
        let versioned = Fixture.environment(platform: .linux, onPath: ["lldb-dap-19": "/usr/bin/lldb-dap-19"])
        #expect(AdapterDetector.detect(.lldbDap, versioned).resolved?.executable == "/usr/bin/lldb-dap-19")
        // xcrun is never consulted on Linux.
        let withXcrun = Fixture.environment(
            platform: .linux, onPath: ["xcrun": "/usr/bin/xcrun"], executables: ["/x/lldb-dap"],
            probes: ["/usr/bin/xcrun -f lldb-dap": (0, "/x/lldb-dap")]
        )
        #expect(!AdapterDetector.detect(.lldbDap, withXcrun).isAvailable)
    }

    /// Seen on Debian trixie with a swift.org toolchain: lldb-dap exists but
    /// its libpython is missing, so it cannot start.
    @Test
    func anLLDBThatCannotRunIsSkippedAndReported() throws {
        let loaderError = "/opt/swift/usr/bin/lldb-dap: error while loading shared libraries: libpython3.11.so.1.0: cannot open shared object file"
        let environment = Fixture.environment(
            platform: .linux,
            onPath: ["swift": "/opt/swift/usr/bin/swift", "gdb": "/usr/bin/gdb", "lldb-dap-19": "/usr/bin/lldb-dap-19"],
            executables: ["/opt/swift/usr/bin/lldb-dap"],
            probes: [
                "/opt/swift/usr/bin/lldb-dap --version": (127, loaderError + "\n"),
                "/usr/bin/gdb --version": (0, "GNU gdb (Debian 16.3-1) 16.3\n"),
                "/usr/bin/lldb-dap-19 --version": (0, "lldb-dap: LLVM version 19.1.7\n")
            ],
            files: ["/w/prog": Fixture.elf]
        )
        // The next working candidate wins.
        #expect(AdapterDetector.detect(.lldbDap, environment).resolved?.executable == "/usr/bin/lldb-dap-19")

        var onlyBroken = environment
        onlyBroken.which = { ["swift": "/opt/swift/usr/bin/swift", "gdb": "/usr/bin/gdb"][$0] }
        let status = AdapterDetector.detect(.lldbDap, onlyBroken)
        #expect(!status.isAvailable)
        #expect(status.note?.contains("No working lldb-dap: /opt/swift/usr/bin/lldb-dap does not run") == true)
        #expect(status.note?.contains("libpython3.11.so.1.0") == true)
        // Automatic selection falls through to gdb.
        #expect(try AdapterSelector.select(requested: nil, program: "/w/prog", environment: onlyBroken).kind == .gdb)
    }

    @Test
    func missingLLDBComesWithAnInstallHint() {
        let status = AdapterDetector.detect(.lldbDap, Fixture.environment(platform: .linux))
        #expect(!status.isAvailable)
        #expect(status.note?.contains("was not found") == true)
        #expect(status.note?.contains("Install hint") == true)
    }

    @Test(arguments: [
        ("GNU gdb (GDB) 14.2\nCopyright", 14),
        ("GNU gdb (Debian 16.3-1) 16.3", 16),
        ("GNU gdb (Ubuntu 15.0.50.20240403-0ubuntu1) 15.0.50.20240403-git", 15),
        ("GNU gdb (GDB) Red Hat Enterprise Linux 8.2-20.el8", 8)
    ])
    func parsesTheGDBMajorVersion(output: String, major: Int) {
        #expect(AdapterDetector.gdbMajorVersion(output) == major)
    }

    @Test
    func gdbNeedsVersion14() {
        func environment(_ version: String) -> AdapterEnvironment {
            Fixture.environment(
                platform: .linux, onPath: ["gdb": "/usr/bin/gdb"],
                probes: ["/usr/bin/gdb --version": (0, "GNU gdb (Debian) \(version)\n")]
            )
        }
        let old = AdapterDetector.detect(.gdb, environment("13.1"))
        #expect(!old.isAvailable)
        #expect(old.note?.contains("needs gdb 14 or newer") == true)
        let recent = AdapterDetector.detect(.gdb, environment("16.3"))
        #expect(recent.resolved?.arguments == ["-q", "-i", "dap"])
        #expect(recent.resolved?.transport == .stdio)
    }

    @Test
    func debugpyNeedsAnImportableModule() {
        let probe = "/usr/bin/python3 -c import debugpy; print(debugpy.__version__)"
        let missing = Fixture.environment(onPath: ["python3": "/usr/bin/python3"], probes: [probe: (1, "ModuleNotFoundError")])
        #expect(!AdapterDetector.detect(.debugpy, missing).isAvailable)
        #expect(AdapterDetector.detect(.debugpy, missing).note?.contains("pip install debugpy") == true)
        let present = Fixture.environment(onPath: ["python3": "/usr/bin/python3"], probes: [probe: (0, "1.8.2\n")])
        let resolved = AdapterDetector.detect(.debugpy, present).resolved
        #expect(resolved?.arguments == ["-m", "debugpy.adapter"])
        #expect(resolved?.version == "debugpy 1.8.2")
    }

    @Test
    func delveListensOnLoopbackOnly() {
        let environment = Fixture.environment(
            onPath: ["dlv": "/go/bin/dlv"], probes: ["/go/bin/dlv version": (0, "Delve Debugger\nVersion: 1.22.0\n")]
        )
        let resolved = AdapterDetector.detect(.dlv, environment).resolved
        #expect(resolved?.arguments == ["dap", "--listen=127.0.0.1:{port}"])
        #expect(resolved?.transport == .tcp(host: "127.0.0.1", port: nil))
        #expect(resolved?.version == "Version: 1.22.0")
    }

    @Test
    func jsDebugAndNetcoredbgAreUsedOnlyWhenFound() {
        let none = Fixture.environment()
        #expect(!AdapterDetector.detect(.jsDebug, none).isAvailable)
        #expect(!AdapterDetector.detect(.netcoredbg, none).isAvailable)
        let both = Fixture.environment(onPath: ["js-debug-adapter": "/bin/js-debug-adapter", "netcoredbg": "/bin/netcoredbg"])
        #expect(AdapterDetector.detect(.jsDebug, both).resolved?.arguments == ["{port}", "127.0.0.1"])
        #expect(AdapterDetector.detect(.netcoredbg, both).resolved?.arguments == ["--interpreter=vscode"])
        let server = Fixture.environment(
            onPath: ["node": "/bin/node"], files: ["/js/dapDebugServer.js": Data()],
            variables: ["ZENCODE_JS_DEBUG_SERVER": "/js/dapDebugServer.js"]
        )
        #expect(AdapterDetector.detect(.jsDebug, server).resolved?.arguments == ["/js/dapDebugServer.js", "{port}", "127.0.0.1"])
    }

    @Test
    func detectAllCoversEveryPresetInOrder() {
        #expect(AdapterDetector.detectAll(Fixture.environment()).map(\.kind) == [.lldbDap, .gdb, .debugpy, .dlv, .jsDebug, .netcoredbg])
    }

    @Test
    func parsesTheDeveloperModeStatus() {
        #expect(DeveloperMode.parse("Developer mode is currently disabled.\n") == .disabled)
        #expect(DeveloperMode.parse("Developer mode is currently enabled.\n") == .enabled)
        #expect(DeveloperMode.parse("") == .unknown)
    }
}

@Suite
struct AdapterSelectionTests {
    private let gdbProbe = ["/usr/bin/gdb --version": (status: Int32(0), output: "GNU gdb (GDB) 15.1\n")]

    @Test
    func classifiesPrograms() {
        var goBinary = Fixture.elf
        goBinary.append(Data(repeating: 0, count: 64))
        goBinary.append(Data("\u{FF} Go build ID: \"abc\"".utf8))
        let environment = Fixture.environment(
            files: [
                "/w/mac": Fixture.machO, "/w/linux": Fixture.elf, "/w/gobin": goBinary,
                "/w/tool": Data("#!/usr/bin/env python3\nprint(1)".utf8), "/w/text": Data("hello world".utf8),
                "/w/pkg/go.mod": Data()
            ],
            directories: ["/w/pkg", "/w/dir"]
        )
        #expect(ProgramKind.classify("/w/mac", environment) == .machO)
        #expect(ProgramKind.classify("/w/linux", environment) == .elf)
        #expect(ProgramKind.classify("/w/gobin", environment) == .goBinary)
        #expect(ProgramKind.classify("/w/app.py", environment) == .python)
        #expect(ProgramKind.classify("/w/tool", environment) == .python)
        #expect(ProgramKind.classify("/w/main.go", environment) == .goSource)
        #expect(ProgramKind.classify("/w/pkg", environment) == .goSource)
        #expect(ProgramKind.classify("/w/app.dll", environment) == .dotnet)
        #expect(ProgramKind.classify("/w/app.mjs", environment) == .javascript)
        #expect(ProgramKind.classify("/w/text", environment) == .unknown)
        #expect(ProgramKind.classify("/w/dir", environment) == .unknown)
        #expect(ProgramKind.classify("/w/missing", environment) == .unknown)
    }

    @Test
    func nativeBinariesPreferLLDBThenGDB() throws {
        let both = Fixture.environment(
            platform: .linux, onPath: ["lldb-dap": "/usr/bin/lldb-dap", "gdb": "/usr/bin/gdb"],
            probes: gdbProbe, files: ["/w/prog": Fixture.elf]
        )
        #expect(try AdapterSelector.select(requested: nil, program: "/w/prog", environment: both).kind == .lldbDap)
        let onlyGDB = Fixture.environment(
            platform: .linux, onPath: ["gdb": "/usr/bin/gdb"], probes: gdbProbe, files: ["/w/prog": Fixture.elf]
        )
        #expect(try AdapterSelector.select(requested: nil, program: "/w/prog", environment: onlyGDB).kind == .gdb)
        #expect(try AdapterSelector.select(requested: nil, program: "/work/prog", environment: Fixture.macWithLLDB).kind == .lldbDap)
    }

    @Test
    func pythonAndGoSelectTheirAdapters() throws {
        let environment = Fixture.environment(
            onPath: ["python3": "/usr/bin/python3", "dlv": "/go/bin/dlv", "lldb-dap": "/usr/bin/lldb-dap"],
            probes: ["/usr/bin/python3 -c import debugpy; print(debugpy.__version__)": (0, "1.8.2")],
            files: ["/w/gobin": Fixture.machO + Data(" Go build ID: \"x\"".utf8)]
        )
        #expect(try AdapterSelector.select(requested: nil, program: "/w/app.py", environment: environment).kind == .debugpy)
        #expect(try AdapterSelector.select(requested: nil, program: "/w/main.go", environment: environment).kind == .dlv)
        #expect(try AdapterSelector.select(requested: nil, program: "/w/gobin", environment: environment).kind == .dlv)
    }

    @Test
    func noAdapterGivesInstallHintsAndInstallsNothing() {
        let environment = Fixture.environment(platform: .linux, files: ["/w/prog": Fixture.elf])
        #expect {
            _ = try AdapterSelector.select(requested: nil, program: "/w/prog", environment: environment)
        } throws: { error in
            let text = error.localizedDescription
            return text.contains("No debug adapter is available") && text.contains("Nothing was installed")
                && text.contains("lldb-dap:") && text.contains("gdb:") && text.contains("Install hint")
        }
        #expect {
            _ = try AdapterSelector.select(requested: .dlv, program: "/w/prog", environment: environment)
        } throws: { $0.localizedDescription.contains("'dlv' is not available") && $0.localizedDescription.contains("go install") }
    }

    @Test
    func anUnknownProgramAsksForAnExplicitAdapter() {
        let environment = Fixture.environment(files: ["/w/notes.txt": Data("hello".utf8)])
        #expect {
            _ = try AdapterSelector.select(requested: nil, program: "/w/notes.txt", environment: environment)
        } throws: { $0.localizedDescription.contains("Pass adapter explicitly") }
    }

    @Test
    func buildsAdapterSpecificLaunchAndAttachArguments() {
        func launch(_ kind: AdapterKind, _ programKind: ProgramKind = .elf) -> [String: JSONValue] {
            AdapterArguments.launch(
                kind: kind, program: "/w/prog", programKind: programKind, args: ["-v"], cwd: "/w",
                env: ["B": "2", "A": "1"], stopOnEntry: true
            )
        }
        #expect(launch(.lldbDap)["env"] == .array([.string("A=1"), .string("B=2")]))
        #expect(launch(.lldbDap)["stopOnEntry"] == .bool(true))
        #expect(launch(.gdb)["stopAtBeginningOfMainSubprogram"] == .bool(true))
        #expect(launch(.gdb)["env"] == .object(["A": .string("1"), "B": .string("2")]))
        #expect(launch(.debugpy)["console"] == .string("internalConsole"))
        #expect(launch(.dlv, .goSource)["mode"] == .string("debug"))
        #expect(launch(.dlv, .goBinary)["mode"] == .string("exec"))
        #expect(launch(.netcoredbg)["stopAtEntry"] == .bool(true))
        #expect(launch(.custom)["args"] == .array([.string("-v")]))

        #expect(AdapterArguments.attach(kind: .lldbDap, pid: 42, program: nil) == ["pid": .int(42)])
        #expect(AdapterArguments.attach(kind: .debugpy, pid: 42, program: nil) == ["processId": .int(42)])
        #expect(AdapterArguments.attach(kind: .dlv, pid: 42, program: nil)["mode"] == .string("local"))
    }

    @Test
    func theInitializeRequestDeclinesReverseRequests() {
        let arguments = AdapterArguments.initialize(kind: .lldbDap)
        #expect(arguments["supportsRunInTerminalRequest"] == .bool(false))
        #expect(arguments["supportsStartDebuggingRequest"] == .bool(false))
        #expect(arguments["linesStartAt1"] == .bool(true))
        #expect(arguments["adapterID"] == .string("lldb-dap"))
    }
}

@Suite
struct LoopbackPolicyTests {
    @Test(arguments: ["127.0.0.1", "localhost", "::1", "[::1]", " LOCALHOST "])
    func acceptsLoopback(host: String) throws {
        let address = try LoopbackPolicy.validate(host)
        #expect(address == "127.0.0.1" || address == "::1")
    }

    @Test(arguments: ["0.0.0.0", "192.168.1.10", "example.com", "10.0.0.1", "::", "127.0.0.1.example.com", ""])
    func rejectsEverythingElse(host: String) {
        #expect(throws: DebugToolsError.self) { _ = try LoopbackPolicy.validate(host) }
    }

    @Test
    func defaultsToIPv4LoopbackAndReservesAPort() throws {
        #expect(try LoopbackPolicy.validate(nil) == "127.0.0.1")
        #expect((1024 ... 65_535).contains(try LoopbackPolicy.freePort()))
    }

    @Test
    func dialingRefusesANonLoopbackHostBeforeAnyConnection() async {
        let message = await errorMessage { try await TCPDAPTransport.dial(host: "example.com", port: 4711, timeout: 0.1) }
        #expect(message?.contains("only on loopback") == true)
    }
}
