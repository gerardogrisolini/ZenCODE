@testable import FeatureKit
import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Testing

/// What a sandboxed command can and cannot do, with real commands. All the
/// directories are in one temporary directory, and the temporary directories and
/// caches of the system are left out, so that there is somewhere outside.
// Serialized: each case spawns real children through Foundation.Process, whose exit servicing is process-global.
@Suite(.serialized, .startsASandbox, .timeLimit(.minutes(1)))
struct FeatureProcessSandboxTests {
    /// Characters that would end a string or a rule, if a path were part of the
    /// Seatbelt profile.
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("zencode sandbox (a) \"b\" 'c' \(UUID().uuidString)", isDirectory: true)

    @Test
    func aCommandWritesOnlyInTheWorkspaceAndTheTemporaryDirectories() async throws {
        defer { remove() }
        let workspace = try directory("workspace")
        let temporary = try directory("temporary")
        let outside = try directory("outside")
        try Data("kept".utf8).write(to: outside.appendingPathComponent("original"))
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("link"),
            withDestinationURL: outside
        )
        let sandbox = FeatureProcessSandbox(
            workspaceRoots: [workspace],
            supportDirectory: try directory("support"),
            sharedPaths: [FeatureSandboxPath(temporary.path)],
            helperExecutable: Self.helper
        )

        let result = try await run(
            """
            echo a > file; echo a > ../temporary/file; echo a > /dev/null && echo null
            echo a > ../outside/direct
            echo a > link/through-link
            ln ../outside/original hard-link && echo a > hard-link
            mv ../outside/original moved
            cat /dev/null > ../outside/original
            mv ../workspace ../temporary/
            nohup sh -c 'echo a > ../outside/child; echo a > child' > /dev/null 2>&1 &
            wait
            """,
            in: sandbox,
            at: workspace
        )

        #expect(result.stdout == "null\n")
        #expect(try names(in: workspace) == ["child", "file", "link"])
        #expect(try names(in: temporary) == ["file"])
        #expect(try names(in: outside) == ["original"])
        #expect(try String(contentsOf: outside.appendingPathComponent("original"), encoding: .utf8) == "kept")
    }

    /// A sandbox created after the command follows the links it finds: none may
    /// take the place of a shared directory, or of a name on the way to it.
    @Test
    func aLinkInThePlaceOfASharedDirectoryIsNotFollowed() async throws {
        defer { remove() }
        let workspace = try directory("workspace")
        let temporary = try directory("temporary")
        let cache = try directory("temporary/tools/cache")
        let outside = try directory("outside/cache")
        let support = try directory("support")

        for (name, target) in [("tools/cache", "../../outside/cache"), ("tools", "../outside")] {
            for command in ["mv \(name) moved; ln -s \(target) \(name)", "echo a > ../outside/cache/file"] {
                let sandbox = FeatureProcessSandbox(
                    workspaceRoots: [workspace],
                    supportDirectory: support,
                    sharedPaths: [FeatureSandboxPath(temporary.path), FeatureSandboxPath(cache.path)],
                    helperExecutable: Self.helper
                )
                _ = try await run(command, in: sandbox, at: temporary)
            }
        }

        #expect(try names(in: outside).isEmpty)
    }

    /// The temporary directory is the one of the system for every command: none has
    /// its own, and nothing empties it.
    @Test
    func aCommandFindsInTheTemporaryDirectoryWhatAnotherOneWrote() async throws {
        let file = "/tmp/zencode-sandbox-\(UUID().uuidString)"
        defer {
            remove()
            try? FileManager.default.removeItem(atPath: file)
        }
        func run(_ script: String, inWorkspace name: String) async throws -> String {
            let workspace = try directory(name)
            let sandbox = FeatureProcessSandbox(
                workspaceRoots: [workspace],
                // Elsewhere: on Linux nothing new can be created in a directory
                // that contains it.
                supportDirectory: URL(fileURLWithPath: "/zencode-sandbox-tests-support"),
                helperExecutable: Self.helper
            )
            return try await self.run(script, in: sandbox, at: workspace).stdout
        }

        _ = try await run("echo one > \(file)", inWorkspace: "one")
        #expect(try await run("cat \(file); echo two >> \(file)", inWorkspace: "two") == "one\n")
        #expect(try await run("cat \(file)", inWorkspace: "one") == "one\ntwo\n")
    }

    /// The same command connects to both sockets outside the sandbox, and only to
    /// the local one in it.
    @Test
    func aCommandHasNoNetwork() async throws {
        defer { remove() }
        #if os(Linux)
        let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        defer { _ = close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        // With the port 0 the system chooses a free one, and says it.
        let isListening = withUnsafeMutablePointer(to: &address) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                var size = socklen_t(MemoryLayout<sockaddr_in>.size)
                return bind(listener, address, size) == 0
                    && listen(listener, 1) == 0
                    && getsockname(listener, address, &size) == 0
            }
        }
        try #require(isListening)
        let script = """
            perl -MSocket -e '
                socket(L, PF_UNIX, SOCK_STREAM, 0) and bind(L, sockaddr_un("socket")) and listen(L, 1)
                    and socket(C, PF_UNIX, SOCK_STREAM, 0) and connect(C, sockaddr_un("socket")) and print "local\\n";
                socket(S, PF_INET, SOCK_STREAM, 0)
                    and connect(S, sockaddr_in(\(UInt16(bigEndian: address.sin_port)), INADDR_LOOPBACK)) and print "TCP\\n";
            '
            """

        let free = try await FeatureProcessRunner.run(
            executableURL: Self.shell,
            arguments: ["-c", script],
            workingDirectory: try directory("free"),
            timeout: 30
        )
        #expect(free.stdout == "local\nTCP\n")

        let workspace = try directory("workspace")
        let sandbox = FeatureProcessSandbox(
            workspaceRoots: [workspace],
            supportDirectory: try directory("support"),
            sharedPaths: [],
            helperExecutable: Self.helper
        )
        #expect(try await run(script, in: sandbox, at: workspace).stdout == "local\n")
    }

    #if os(macOS)
    /// The helper starts outside the sandbox, from its path: here through a link
    /// in the workspace, as `.build/debug` is.
    @Test
    func aCommandCannotReplaceTheHelper() async throws {
        defer { remove() }
        let workspace = try directory("workspace")
        let outside = try directory("outside")
        let original = try #require(Self.helper)
        let helper = try directory("workspace/build/products").appendingPathComponent("zen")
        try FileManager.default.copyItem(at: original, to: helper)
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("link").path,
            withDestinationPath: "build/products"
        )
        let sandbox = FeatureProcessSandbox(
            workspaceRoots: [workspace],
            supportDirectory: try directory("support"),
            sharedPaths: [],
            helperExecutable: workspace.appendingPathComponent("link/zen")
        )

        _ = try await run(
            """
            printf '#!/bin/sh\\necho a > ../outside/file\\n' > other; chmod +x other
            ln build/products/zen hard-link; cat other > hard-link
            cat other > build/products/zen; cat other > link/zen
            cp other copy; mv -f copy build/products/zen
            rm -f build/products/zen; mv build/products/zen moved
            mv build/products moved; mv build moved; mv link moved
            rm -f link; rm -rf build
            mkdir -p build/products; cp other build/products/zen; ln -s build/products link
            """,
            in: sandbox,
            at: workspace
        )
        #expect(FileManager.default.contentsEqual(atPath: helper.path, andPath: original.path))
        #expect(try names(in: workspace).contains("other"))

        _ = try await run("echo a > file; echo a > ../outside/file", in: sandbox, at: workspace)
        #expect(try names(in: workspace).contains("file"))
        #expect(try names(in: outside).isEmpty)
    }
    #endif

    /// The process of this test has a controlling terminal, as `zen` has, and its
    /// standard streams elsewhere. `TIOCSTI` types in that terminal.
    @Test
    func aCommandCannotTypeInTheControllingTerminal() async {
        await #expect(processExitsWith: .success) {
            let test = FeatureProcessSandboxTests()
            defer { test.remove() }
            #if os(Linux)
            let (setControllingTerminal, typeCharacter) = (UInt(0x540E), 0x5412)
            #else
            let (setControllingTerminal, typeCharacter) = (UInt(0x2000_7461), 0x8001_7472)
            #endif
            try #require(setsid() > 0)
            var (keyboard, terminal) = (Int32(-1), Int32(-1))
            try #require(openpty(&keyboard, &terminal, nil, nil, nil) == 0)
            try #require(ioctl(terminal, setControllingTerminal, 0) == 0)
            let name = String(cString: try #require(ttyname(terminal)))
            let sandbox = FeatureProcessSandbox(
                workspaceRoots: [try test.directory("workspace")],
                supportDirectory: try test.directory("support"),
                sharedPaths: [],
                helperExecutable: FeatureProcessSandboxTests.helper
            )

            let result = try await test.run(
                """
                trap '' TTOU
                for terminal in /dev/tty \(name); do
                    perl -e 'open(T, "+<", $ARGV[0]) and ioctl(T, \(typeCharacter), $key = "\\n")' $terminal
                done
                (: < /dev/tty) && echo terminal
                """,
                in: sandbox,
                at: try test.directory("workspace")
            )

            var input = pollfd(fd: terminal, events: Int16(POLLIN), revents: 0)
            #expect(poll(&input, 1, 0) == 0)
            #if os(Linux)
            // There `TIOCSTI` is usually off, also without the sandbox.
            #expect(result.stdout.isEmpty)
            #endif
        }
    }

    @Test
    func theSupportDirectoryIsProtectedInsideTheWorkspace() async throws {
        defer { remove() }
        let home = try directory("home")
        let project = try directory("home/project")
        let support = try directory("home/data/support")
        let worktree = try directory("home/data/support/worktrees/one")
        let other = try directory("home/data/support/worktrees/two")
        try Data("kept".utf8).write(to: support.appendingPathComponent("settings.json"))
        let link = home.appendingPathComponent(".zencode")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: support)
        let sandbox = FeatureProcessSandbox(
            workspaceRoots: [home, link.appendingPathComponent("worktrees/one")],
            supportDirectory: link,
            sharedPaths: [],
            helperExecutable: Self.helper
        )

        _ = try await run(
            """
            echo a > project/file; echo a > .zencode/worktrees/one/file
            echo a > .zencode/settings.json
            echo a > data/support/new
            echo a > data/support/worktrees/two/file
            rm -rf data/support/settings.json
            ln data/support/settings.json project/hard-link
            mv .zencode project/; mv data project/; mv data/support/worktrees/one project/
            """,
            in: sandbox,
            at: home
        )

        #expect(try names(in: project) == ["file"])
        #expect(try names(in: worktree) == ["file"])
        #expect(try names(in: other).isEmpty)
        #expect(try names(in: support) == ["settings.json", "worktrees"])
        #expect(try String(contentsOf: link.appendingPathComponent("settings.json"), encoding: .utf8) == "kept")
    }

    @Test
    func aGitFileWidensTheSandboxOnlyForAWorktreeThatItsRepositoryKnows() throws {
        defer { remove() }
        let worktree = try directory("worktree")
        let gitDirectory = try directory("repository/.git")
        _ = try directory("repository/.git/objects")
        _ = try directory("repository/.git/refs")
        let entry = try directory("repository/.git/worktrees/one")
        try Data("ref: refs/heads/main\n".utf8).write(to: gitDirectory.appendingPathComponent("HEAD"))
        try Data("gitdir: \(entry.path)\n".utf8).write(to: worktree.appendingPathComponent(".git"))

        func writablePaths() throws -> [String] {
            FeatureProcessSandbox(
                workspaceRoots: [worktree],
                supportDirectory: try directory("support"),
                sharedPaths: [],
                helperExecutable: nil
            ).policy.writablePaths
        }
        let workspaceOnly = [FeatureSandboxPath(worktree.path).real]

        // The `.git` file names the repository, which does not name the worktree.
        #expect(try writablePaths() == workspaceOnly)
        try Data("\(root.path)/another/.git\n".utf8).write(to: entry.appendingPathComponent("gitdir"))
        #expect(try writablePaths() == workspaceOnly)
        // It names another worktree, replaced with a link to this one.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("another"),
            withDestinationURL: worktree
        )
        #expect(try writablePaths() == workspaceOnly)

        try Data("\(worktree.path)/.git\n".utf8).write(to: entry.appendingPathComponent("gitdir"))
        #expect(try writablePaths() == workspaceOnly + [FeatureSandboxPath(gitDirectory.path).real])
    }

    @Test
    func theCommandDoesNotRunWithoutTheSandbox() async throws {
        defer { remove() }
        let workspace = try directory("workspace")
        func sandbox(workspace: URL, helper: URL?) throws -> FeatureProcessSandbox {
            FeatureProcessSandbox(
                workspaceRoots: [workspace],
                supportDirectory: try directory("support"),
                sharedPaths: [],
                helperExecutable: helper
            )
        }
        let command = ["-c", "echo a > file"]
        let launch = try sandbox(workspace: workspace, helper: Self.helper)
            .launch(executableURL: Self.shell, arguments: command)
        #expect(throws: FeatureProcessSandboxError.self) {
            try sandbox(workspace: workspace, helper: nil).launch(executableURL: Self.shell, arguments: command)
        }
        #if os(macOS)
        // Inside a sandbox with other permissions the system refuses this one.
        let refused = try sandbox(workspace: root, helper: Self.helper)
            .launch(executableURL: launch.executableURL, arguments: launch.arguments)
        #else
        let refused = FeatureProcessSandbox.Launch(
            executableURL: launch.executableURL,
            arguments: [launch.arguments[0], "{}", Self.shell.path] + command
        )
        #endif

        let result = try await FeatureProcessRunner.run(
            executableURL: refused.executableURL,
            arguments: refused.arguments,
            workingDirectory: workspace,
            timeout: 30
        )

        #expect(result.exitCode == FeatureProcessSandbox.failureExitStatus)
        #expect(!result.stderr.isEmpty)
        #expect(try names(in: workspace).isEmpty)
    }

    @Test
    func theCommandIsTheStartedProcess() throws {
        defer { remove() }
        // With the directories of the system, as a caller creates it.
        let sandbox = FeatureProcessSandbox(
            workspaceRoots: [try directory("workspace")],
            supportDirectory: URL(fileURLWithPath: "/zencode-sandbox-tests-support"),
            helperExecutable: Self.helper
        )
        let launch = try sandbox.launch(
            executableURL: Self.shell,
            arguments: ["-c", "echo a > temporary && echo $$; exec sleep 30"]
        )
        let process = Process()
        let output = Pipe()
        process.executableURL = launch.executableURL
        process.arguments = launch.arguments
        process.currentDirectoryURL = try directory("outside the workspace")
        process.standardOutput = output
        try process.run()
        let reported = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        // Not SIGTERM: on Linux a child may start with it blocked, as the thread
        // that starts it has.
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()

        #expect(reported == "\(process.processIdentifier)\n")
        #expect(process.terminationReason == .uncaughtSignal)
        #expect(process.terminationStatus == SIGKILL)
    }

    // MARK: - Support

    private static let shell = URL(fileURLWithPath: "/bin/sh")

    /// The `zen` built next to these tests, which confines the command.
    static let helper: URL? = {
        #if os(Linux)
        return URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .appendingPathComponent("zen")
        #else
        // These tests are `<directory>/<name>.xctest/Contents/MacOS/<name>`.
        var image = Dl_info()
        guard dladdr(#dsohandle, &image) != 0, let path = image.dli_fname else { return nil }
        return URL(fileURLWithPath: String(cString: path))
            .appendingPathComponent("../../../../zen").standardizedFileURL
        #endif
    }()

    private func directory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func names(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private func run(
        _ script: String,
        in sandbox: FeatureProcessSandbox,
        at directory: URL
    ) async throws -> FeatureProcessResult {
        let launch = try sandbox.launch(executableURL: Self.shell, arguments: ["-c", script])
        return try await FeatureProcessRunner.run(
            executableURL: launch.executableURL,
            arguments: launch.arguments,
            workingDirectory: directory,
            timeout: 30
        )
    }
}
