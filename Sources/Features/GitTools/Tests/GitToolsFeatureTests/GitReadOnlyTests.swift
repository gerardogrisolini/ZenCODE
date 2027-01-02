import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import GitToolsFeature

/// The git tools run outside the sandbox and without consent: they only read,
/// and a read must not run a program the repository chooses.
@Suite
struct GitReadOnlyTests {
    @Test
    func theFeatureServesFiveObservationTools() {
        let descriptors = GitToolsFeatureRunner.tools.map(\.descriptor)
        #expect(descriptors.map(\.name).sorted() == ["git.blame", "git.diff", "git.log", "git.show", "git.status"])
        for descriptor in descriptors {
            #expect(descriptor.hostContract == ToolHostContract(effect: .observation), "\(descriptor.name)")
        }
    }

    @Test
    func noToolRunsAProgramTheRepositoryChooses() async throws {
        var fixture = try HostileRepository()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await fixture.build()
        let missingObject = String(repeating: "1", count: 40)

        // The repository is hostile: unprotected git runs every program.
        var ran = Set<String>()
        var commands = [["status"], ["show", "HEAD"], ["show", missingObject]]
        commands += HostileRepository.files.map { ["diff", "--", $0] }
        for command in commands {
            try fixture.makeFilesLookChanged()
            try await fixture.git(command)
            ran.formUnion(try fixture.takeMarkers())
        }
        try await fixture.git(["status"], path: fixture.hostilePath)
        ran.formUnion(try fixture.takeMarkers())
        var expected: Set<String> = [
            "clean", "driver", "environment-filter", "external", "fsmonitor", "global-filter", "gpg", "hook",
            "lfs-extension", "path", "process", "ssh", "submodule-diff", "submodule-filter", "textconv"
        ]
        if try await fixture.runsConfiguredHooks() {
            expected.insert("configured-hook")
        }
        #expect(ran == expected)

        // The tools run none of them, and still read the repository. The
        // filters of the user, not of the repository, stay in use.
        let context = FeatureContext(
            workingDirectory: fixture.repository,
            environment: try fixture.callEnvironment(path: fixture.hostilePath)
        )
        var calls = [
            ("git.status", "{}"),
            ("git.diff", "{}"),
            ("git.diff", #"{"baseRevision":"HEAD~1"}"#),
            ("git.diff", #"{"staged":true,"stat":true}"#),
            ("git.show", "{}"),
            ("git.show", #"{"stat":true}"#),
            ("git.show", #"{"revision":"\#(missingObject)"}"#),
            ("git.log", "{}"),
            ("git.log", #"{"path":"clean.txt"}"#)
        ]
        calls += HostileRepository.files.map { ("git.blame", #"{"file":"\#($0)"}"#) }
        var userPrograms = Set<String>()
        for (name, arguments) in calls {
            try fixture.makeFilesLookChanged()
            let tool = try #require(GitToolsFeatureRunner.tools.first { $0.descriptor.name == name })
            let output = try JSONDecoder().decode(
                String.self, from: try await tool.invoke(inputData: Data(arguments.utf8), context: context)
            )
            let markers = try fixture.takeMarkers()
            userPrograms.formUnion(markers)
            #expect(markers.isSubset(of: ["environment-filter", "global-filter"]), "\(name) \(arguments)")
            #expect(output.hasPrefix("exit_code: 0") != arguments.contains(missingObject), "\(name) \(arguments): \(output)")
        }
        #expect(userPrograms == ["environment-filter", "global-filter"])
    }
}

/// A repository whose configuration names a program for every way a read could
/// run one without the network. Each program leaves a marker with its name.
private struct HostileRepository {
    static let files = [
        "clean.txt", "conv.txt", "drv.txt", "env.txt", "kept.txt", "lfs.txt", "plain.txt", "process.txt", "same.txt"
    ]

    let root: URL
    let repository: URL
    let environment: [String: String]
    private let markers: URL
    private var secondsAgo = 0

    var hostilePath: String { ":" + (environment["PATH"] ?? "") }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-read-only-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        repository = root.appendingPathComponent("repo", isDirectory: true)
        markers = root.appendingPathComponent("markers", isDirectory: true)
        for directory in [repository, markers, root.appendingPathComponent("programs")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Nothing of the user's git configuration takes part in the test.
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin")
            .split(separator: ":").filter { $0.hasPrefix("/") }.joined(separator: ":")
        environment["HOME"] = root.path
        environment["XDG_CONFIG_HOME"] = root.path
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = root.appendingPathComponent("gitconfig").path
        for role in ["AUTHOR", "COMMITTER"] {
            environment["GIT_\(role)_NAME"] = "test"
            environment["GIT_\(role)_EMAIL"] = "test@example.invalid"
        }
        self.environment = environment
    }

    func build() async throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        try await setUp(["init", "-q", "-b", "main", library.path], in: root)
        try write("lib\n", to: "library/l.txt")
        try await setUp(["add", "-A"], in: library)
        try await setUp(["commit", "-q", "-m", "library"], in: library)

        try await setUp(["init", "-q", "-b", "main"])
        for file in Self.files {
            try write("one\n", to: "repo/\(file)")
        }
        try await setUp(["add", "-A"])
        try await setUp(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", library.path, "sub"])
        try await setUp(["commit", "-q", "-m", "base"])
        let submodule = repository.appendingPathComponent("sub")
        try write("lib2\n", to: "repo/sub/l.txt")
        try await setUp(["commit", "-q", "-a", "-m", "library"], in: submodule)
        // HEAD carries a signature, changes a file and moves the submodule.
        try write("two\n", to: "repo/conv.txt")
        try await setUp(["add", "conv.txt", "sub"])
        let tree = try await setUp(["write-tree"])
        let parent = try await setUp(["rev-parse", "HEAD"])
        let commit = """
        tree \(tree)
        parent \(parent)
        author test <test@example.invalid> 1700000000 +0000
        committer test <test@example.invalid> 1700000000 +0000
        gpgsig -----BEGIN PGP SIGNATURE-----
        \(" ")
         abcd
         -----END PGP SIGNATURE-----

        signed

        """
        let signed = try await setUp(["hash-object", "-t", "commit", "-w", "--stdin"], input: commit)
        try await setUp(["update-ref", "HEAD", signed])

        for file in Self.files where file != "same.txt" {
            try write("six\n", to: "repo/\(file)")
        }
        try write("lib3\n", to: "repo/sub/l.txt")
        try await configure()
    }

    private func configure() async throws {
        // The filters and the external diff of the user. `lfs` stands for
        // git-lfs, which runs the extensions it finds in the configuration.
        try write(
            """
            [filter "kept"]
                clean = \(try program("global-filter"))
            [filter "lfs"]
                clean = \(try program("git-lfs", then: #"extension=$(git config lfs.extension.x.clean) && "$extension" </dev/null >/dev/null; exec cat"#, leavesMarker: false))
            """,
            to: "gitconfig"
        )
        try write(
            """
            [filter "a=b"]
                clean = \(try program("clean"))
                required = true
            """,
            to: "repo/.git/extra.cfg"
        )
        var settings = [
            ("include.path", "extra.cfg"),
            ("extensions.worktreeConfig", "true"),
            ("core.fsmonitor", try program("fsmonitor")),
            // Fails at once: `cat` would wait for the other end of the fetch.
            ("core.sshCommand", try program("ssh", then: "exit 1")),
            ("hook.evil.command", try program("configured-hook")),
            ("hook.evil.event", "post-index-change"),
            ("diff.external", try program("external")),
            ("diff.drv.command", try program("driver")),
            ("diff.conv.textconv", try program("textconv")),
            ("diff.submodule", "diff"),
            ("log.showSignature", "true"),
            ("format.pretty", "format:%G?"),
            ("gpg.program", try program("gpg")),
            ("lfs.extension.x.clean", try program("lfs-extension")),
            ("remote.origin.url", "ssh://example.invalid/repository"),
            ("remote.origin.promisor", "true")
        ]
        for (key, value) in settings {
            try await setUp(["config", key, value])
        }
        try await setUp(["config", "--worktree", "filter.process.process", try program("process")])
        settings = [("filter.sub.clean", try program("submodule-filter")), ("diff.external", try program("submodule-diff"))]
        for (key, value) in settings {
            try await setUp(["config", key, value], in: repository.appendingPathComponent("sub"))
        }
        try write(
            """
            clean.txt filter=a=b
            process.txt filter=process
            conv.txt diff=conv
            drv.txt diff=drv
            lfs.txt filter=lfs
            kept.txt filter=kept
            env.txt filter=env
            """,
            to: "repo/.git/info/attributes"
        )
        try write("*.txt filter=sub\n", to: "repo/.git/modules/sub/info/attributes")
        _ = try program("hook", at: "repo/.git/hooks/post-index-change")
        // Found only through a relative entry of PATH.
        _ = try program("path", at: "repo/git")
    }

    /// The environment of the calls, which also configures a filter of the user.
    func callEnvironment(path: String?) throws -> [String: String] {
        var environment = environment
        environment["GIT_CONFIG_COUNT"] = "1"
        environment["GIT_CONFIG_KEY_0"] = "filter.env.clean"
        environment["GIT_CONFIG_VALUE_0"] = try program("environment-filter")
        if let path {
            environment["PATH"] = path
        }
        return environment
    }

    /// Unprotected git in the repository.
    func git(_ arguments: [String], path: String? = nil) async throws {
        _ = try await run(arguments, in: repository, environment: try callEnvironment(path: path))
    }

    func runsConfiguredHooks() async throws -> Bool {
        let version = try await setUp(["version"]).split(separator: " ")[2].split(separator: ".").compactMap { Int($0) }
        return (version[0], version[1]) >= (2, 54)
    }

    /// A new modification date makes git read every file again.
    mutating func makeFilesLookChanged() throws {
        secondsAgo += 60
        let date = Date(timeIntervalSinceNow: -Double(secondsAgo))
        for file in Self.files + ["sub/l.txt"] {
            try FileManager.default.setAttributes(
                [.modificationDate: date], ofItemAtPath: repository.appendingPathComponent(file).path
            )
        }
    }

    func takeMarkers() throws -> Set<String> {
        let names = try FileManager.default.contentsOfDirectory(atPath: markers.path)
        for name in names {
            try FileManager.default.removeItem(at: markers.appendingPathComponent(name))
        }
        return Set(names)
    }

    private func program(
        _ name: String,
        at path: String? = nil,
        then body: String = "exec cat",
        leavesMarker: Bool = true
    ) throws -> String {
        let path = path ?? "programs/\(name)"
        let marker = leavesMarker ? ": > '\(markers.appendingPathComponent(name).path)'\n" : ""
        try write("#!/bin/sh\n\(marker)\(body)\n", to: path)
        let url = root.appendingPathComponent(path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func write(_ text: String, to path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func run(
        _ arguments: [String],
        in directory: URL,
        environment: [String: String],
        input: String? = nil
    ) async throws -> FeatureProcessResult {
        try await FeatureProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["git"] + arguments,
            workingDirectory: directory,
            environment: environment,
            stdinData: input.map { Data($0.utf8) },
            timeout: 60
        )
    }

    /// A git command of the setup, which must succeed; returns its output.
    @discardableResult
    private func setUp(_ arguments: [String], in directory: URL? = nil, input: String? = nil) async throws -> String {
        let result = try await run(arguments, in: directory ?? repository, environment: environment, input: input)
        try #require(result.exitCode == 0, "git \(arguments.joined(separator: " ")): \(result.stderr)")
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
