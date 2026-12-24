//
//  LocalFileBoundaryTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  Where the local file tools can go: the manifests with credentials and
//  approvals are out of reach, a change outside the workspace asks, and what it
//  asks names the operation and the files.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite
struct LocalFileBoundaryTests {
    private static let secret = "sk-secret-value"

    // MARK: - Protected manifests

    /// Whatever the tool, the path, and who approves: nothing is asked, nothing is
    /// read, nothing changes.
    @Test(arguments: [true, nil])
    func noLocalToolReachesAManifest(answer: Bool?) async throws {
        try await Self.run { place in
            let link = place.workspace.appendingPathComponent("manifest-link")
            let hardLink = place.workspace.appendingPathComponent("hard-link")
            let directoryLink = place.workspace.appendingPathComponent("support-link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.settings)
            try FileManager.default.linkItem(at: place.settings, to: hardLink)
            try FileManager.default.createSymbolicLink(at: directoryLink, withDestinationURL: place.support)
            var paths = [
                place.settings.path, hardLink.path, "support-link/settings.json",
                "../workspace/support-link/../support-link/settings.json"
            ]
            let upperCase = place.support.path.uppercased() + "/SETTINGS.JSON"
            if FileManager.default.fileExists(atPath: upperCase) {
                paths.append(upperCase)
            }

            // A deletion or a move of the link touches the link alone.
            for (path, isLink) in paths.map({ ($0, false) }) + [("manifest-link", true)] {
                var calls: [(String, [String: Any])] = [
                    ("local.read", ["path": path]),
                    ("local.read", ["path": " ", "file_path": path]),
                    ("local.multiRead", ["paths": [path]]),
                    ("local.multiRead", ["file_paths": [path]]),
                    ("local.inspect", ["file_path": path]),
                    ("text.head", ["file_path": path]),
                    ("text.tail", ["path": path]),
                    ("text.sort", ["path": path]),
                    ("text.wc", ["filePath": path]),
                    ("search.grep", ["pattern": "secret", "path": path]),
                    ("search.locate", ["pattern": "secret", "path": path]),
                    ("local.write", ["file_path": path, "content": "{}"]),
                    ("local.append", ["path": path, "content": "{}"]),
                    ("local.replace", ["path": path, "old": "secret", "new": ""]),
                    ("local.edit", ["path": path, "old": "secret", "new": ""]),
                    ("local.multiEdit", ["path": path, "edits": [["old": "secret", "new": ""]]]),
                    ("local.applyPatch", ["diff": "--- a/x\n+++ \(path)\n@@ -1 +1 @@\n-x\n+y\n"]),
                    ("local.applyPatch", ["patch": "*** Begin Patch\n*** Update File: \(path)\n@@\n-x\n+y\n*** End Patch"])
                ]
                if !isLink {
                    calls += [
                        ("local.delete", ["path": path]),
                        ("local.move", ["sourcePath": path, "destinationPath": "copy"]),
                        ("local.move", ["sourcePath": "file.txt", "destinationPath": path, "overwriteExisting": true]),
                        ("local.applyPatch", ["patch": "--- \(path)\n+++ /dev/null\n"])
                    ]
                }
                for (name, arguments) in calls {
                    let outcome = await place.fixture.call(name, arguments, answering: answer, in: place.workspace)
                    let label: Comment = "\(name) \(arguments)"
                    #expect(outcome.requests.isEmpty, label)
                    #expect(outcome.result.output.contains("zen --setup"), label)
                    #expect(!outcome.result.output.contains(Self.secret), label)
                    if name != "local.multiRead" {
                        #expect(outcome.result.status == .permissionDenied, label)
                    }
                }
            }
            #expect(try String(contentsOf: place.settings, encoding: .utf8).contains(Self.secret))
        }
    }

    @Test
    func aManifestCannotBeCreatedNorItsFolderRemovedOrReplaced() async throws {
        try await Self.run { place in
            let support = place.support.path
            try FileManager.default.createSymbolicLink(
                atPath: place.workspace.path + "/dangling", withDestinationPath: support + "/permissions.json"
            )
            // The copy of an invalid manifest and the temporary file of a write
            // hold the same keys.
            for name in ["settings.json.invalid", ".settings.json.0A.tmp", ".manifests.transaction.json",
                         "..manifests.transaction.json.0A.tmp"] {
                try Data(Self.secret.utf8).write(to: place.support.appendingPathComponent(name))
                let outcome = await place.fixture.call("local.read", ["path": "\(support)/\(name)"], answering: true)
                #expect(outcome.result.status == .permissionDenied, "\(name)")
            }
            try FileManager.default.createDirectory(
                atPath: place.workspace.path + "/forged", withIntermediateDirectories: true
            )
            let calls: [(String, [String: Any])] = [
                ("local.write", ["path": "\(support)/permissions.json", "content": "{}"]),
                ("local.write", ["path": "\(support)/Permiſſions.json", "content": "{}"]),
                ("local.write", ["path": "dangling", "content": "{}"]),
                ("local.append", ["path": "dangling", "content": "{}"]),
                ("local.mkdir", ["path": "\(support)/permissions.json/x"]),
                ("local.move", ["sourcePath": "file.txt", "destinationPath": "\(support)/permissions.json"]),
                ("local.delete", ["path": support, "recursive": true]),
                ("local.delete", ["path": place.fixture.root.path, "recursive": true]),
                ("local.applyPatch", ["patch": "--- \(support)\n+++ /dev/null\n"]),
                ("local.move", ["sourcePath": support, "destinationPath": "stolen"]),
                ("local.move", ["sourcePath": "forged", "destinationPath": support, "overwriteExisting": true])
            ]
            for (name, arguments) in calls {
                let outcome = await place.fixture.call(name, arguments, answering: true, in: place.workspace)
                #expect(outcome.result.status == .permissionDenied, "\(name) \(arguments)")
                #expect(outcome.requests.isEmpty, "\(name) \(arguments)")
            }
            #expect(FileManager.default.fileExists(atPath: place.settings.path))
            #expect(!FileManager.default.fileExists(atPath: support + "/permissions.json"))
        }
    }

    /// A file of a project with the same name is a file like any other, and a link
    /// can be moved, but still leads nowhere.
    @Test
    func onlyTheManifestsOfTheSupportDirectoryAreProtected() async throws {
        try await Self.run { place in
            try Data("project".utf8).write(to: place.workspace.appendingPathComponent("settings.json"))
            let read = await place.fixture.call("local.read", ["path": "settings.json"], answering: false, in: place.workspace)
            #expect(read.result.output == "1\tproject")
            let write = await place.fixture.call(
                "local.write", ["path": "settings.json", "content": "new"], answering: false, in: place.workspace
            )
            #expect(write.result.status == .completed)
            let agents = await place.fixture.call(
                "local.read", ["path": place.support.path + "/agents.json"], answering: false, in: place.workspace
            )
            #expect(agents.result.output == "1\tagents \(Self.secret)")

            try FileManager.default.createSymbolicLink(
                at: place.workspace.appendingPathComponent("link"), withDestinationURL: place.settings
            )
            let move = await place.fixture.call(
                "local.move", ["sourcePath": "link", "destinationPath": "moved"], answering: false, in: place.workspace
            )
            #expect(move.result.status == .completed)
            let moved = await place.fixture.call("local.read", ["path": "moved"], answering: true, in: place.workspace)
            #expect(moved.result.status == .permissionDenied)
            let delete = await place.fixture.call("local.delete", ["path": "moved"], answering: false, in: place.workspace)
            #expect(delete.result.status == .completed)
            #expect(FileManager.default.fileExists(atPath: place.settings.path))
        }
    }

    /// The search goes on without the manifests, and its result does not tell
    /// whether they matched.
    @Test
    func aRecursiveSearchSkipsTheManifests() async throws {
        try await Self.run { place in
            try FileManager.default.linkItem(at: place.settings, to: place.workspace.appendingPathComponent("a-hard-link"))
            func search(_ name: String, _ arguments: [String: Any]) async -> String {
                await place.fixture.call(
                    name, arguments.merging(["path": place.fixture.root.path]) { first, _ in first }, answering: false
                ).result.output
            }
            // Only the manifest, with its hard link, has this line.
            for (name, extra) in [("search.grep", [:]), ("search.grep", ["context": 2]), ("search.grep", ["filesOnly": true]),
                                  ("search.locate", [:])] as [(String, [String: Any])] {
                let output = await search(name, extra.merging(["pattern": "only-in-the-manifest"]) { $1 })
                #expect(output == "No matches found.", "\(name) \(extra)")
            }
            // The manifest matches too, many times: it takes no place of the others.
            for name in ["search.grep", "search.locate"] {
                // The cut of search.grep counts its two header lines.
                let output = await search(name, ["pattern": Self.secret, "maxResults": 4])
                #expect(output.contains("file.txt:2:\(Self.secret)"), "\(name): \(output)")
                #expect(output.contains("agents.json:1:agents \(Self.secret)"), "\(name): \(output)")
                #expect(!output.contains("settings.json") && !output.contains("a-hard-link"), "\(name): \(output)")
            }
            let context = await search("search.grep", ["pattern": Self.secret, "context": 1])
            #expect(context.contains("file.txt-1-first\n"))
            #expect(context.contains("file.txt:2:\(Self.secret)\n"))
            // One separator, between the groups of the two files that are shown.
            #expect(context.components(separatedBy: "\n").count { $0 == "--" } == 1)
            let files = await search("search.glob", [:])
            #expect(files.contains("support/agents.json") && files.contains("workspace/file.txt"))
            #expect(!files.contains("settings.json") && !files.contains("a-hard-link"))
        }
    }

    // MARK: - Changes outside the workspace

    /// One request, with the operation and the absolute paths, never the content.
    @Test
    func aChangeOutsideTheWorkspaceAsksOnceWithItsPaths() async throws {
        try await Self.run { place in
            let outside = place.resolved("outside")
            let inside = place.resolved("workspace")
            let patch = """
            *** Begin Patch
            *** Update File: file.txt
            @@
            -first
            +CONTENT
            *** Add File: \(outside)/a b
            +CONTENT
            *** Delete File: \(outside)/keep
            *** End Patch
            """
            // The old name of a rename is not touched by the tool.
            let rename = """
            diff --git a/old b/new
            rename from ../outside/keep
            rename to ../outside/new
            --- a/../outside/keep
            +++ b/../outside/new
            @@ -0,0 +1 @@
            +CONTENT
            """
            let calls: [(String, [String: Any], String)] = [
                ("local.write", ["path": "../outside/keep", "content": "CONTENT"], "write \(outside)/keep"),
                ("local.write", ["path": "", "file_path": "\(outside)/a b", "content": "CONTENT"], "write '\(outside)/a b'"),
                ("local.append", ["file_path": "\(outside)/keep", "content": "CONTENT"], "append \(outside)/keep"),
                ("local.replace", ["path": "\(outside)/keep", "old": "CONTENT", "new": "CONTENT"], "edit \(outside)/keep"),
                ("local.edit", ["path": "\(outside)/keep", "old": "CONTENT", "new": "CONTENT"], "edit \(outside)/keep"),
                ("local.multiEdit", ["path": "\(outside)/keep", "edits": [["old": "CONTENT", "new": ""]]], "edit \(outside)/keep"),
                ("local.mkdir", ["path": "../outside/new"], "mkdir \(outside)/new"),
                ("local.delete", ["path": "../outside/keep"], "delete \(outside)/keep"),
                ("local.delete", ["path": outside, "recursive": true], "delete -r \(outside)"),
                ("local.move", ["sourcePath": "../outside/keep", "destinationPath": "stolen"],
                 "move \(outside)/keep \(inside)/stolen"),
                ("local.move", ["sourcePath": "file.txt", "destinationPath": "\(outside)/keep", "overwriteExisting": true],
                 "move -f \(inside)/file.txt \(outside)/keep"),
                ("local.applyPatch", ["patch": patch], "apply patch: '\(outside)/a b' --delete \(outside)/keep"),
                ("local.applyPatch", ["patch": "", "diff": rename], "apply patch: \(outside)/new")
            ]
            for (name, arguments, command) in calls {
                let outcome = await place.fixture.call(name, arguments, answering: false, in: place.workspace)
                #expect(outcome.requests.map(\.command) == [command], "\(name)")
                #expect(outcome.requests.allSatisfy { !$0.title.contains("CONTENT") && $0.toolName == name }, "\(name)")
                #expect(outcome.result.status == .permissionDenied, "\(name)")
            }
            let names = try (place.names("outside"), place.names("workspace"))
            #expect(names == (["keep"], ["file.txt"]))

            let approved = await place.fixture.call(
                "local.write", ["path": "\(outside)/keep", "content": "new"], answering: true, in: place.workspace
            )
            #expect(approved.result.status == .completed)
            let read = await place.fixture.call("local.read", ["path": "\(outside)/keep"], answering: false, in: place.workspace)
            #expect(read.requests.isEmpty && read.result.output == "1\tnew")
        }
    }

    /// Writing goes through a link, the last one and one before a part that does
    /// not exist; removing the link does not.
    @Test
    func aChangeThroughASymlinkIsAChangeOfWhatItLeadsTo() async throws {
        try await Self.run { place in
            let outside = place.resolved("outside")
            for (name, target) in ["folder": outside, "file": "\(outside)/keep", "missing": "../outside/missing",
                                   "inner": place.resolved("workspace") + "/file.txt"] {
                try FileManager.default.createSymbolicLink(
                    atPath: place.workspace.path + "/" + name, withDestinationPath: target
                )
            }
            func commands(_ name: String, _ path: String) async -> [String] {
                await place.fixture.call(
                    name, ["path": path, "content": "x", "createDirectories": true], answering: false, in: place.workspace
                ).requests.map(\.command)
            }
            #expect(await commands("local.write", "file") == ["write \(outside)/keep"])
            #expect(await commands("local.append", "missing") == ["append \(outside)/missing"])
            #expect(await commands("local.write", "folder/a/b/c") == ["write \(outside)/a/b/c"])
            #expect(await commands("local.write", "folder/\u{301}a/b") == ["write '\(outside)/\u{301}a/b'"])
            #expect(await commands("local.mkdir", "folder/a/b") == ["mkdir \(outside)/a/b"])
            #expect(await commands("local.append", "inner") == [])
            #expect(await commands("local.write", "new/a") == [])
            #expect(await commands("local.delete", "missing") == [])
            #expect(await commands("local.delete", "file") == [])
            let names = try place.names("outside")
            #expect(names == ["keep"])
        }
    }

    /// A workspace opened through a symlink is one workspace, whichever of its two
    /// paths a call uses; a sibling that differs in letter case is another one
    /// where the file system says so.
    @Test
    func theWorkspaceIsTheSameThroughASymlink() async throws {
        try await Self.run { place in
            let link = place.fixture.root.appendingPathComponent("link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: place.workspace)
            func asks(_ path: String, in workspace: URL) async -> Bool {
                await !place.fixture.call(
                    "local.write", ["path": path, "content": "x"], answering: false, in: workspace
                ).requests.isEmpty
            }
            #expect(await !asks(place.workspace.path + "/a", in: link))
            #expect(await !asks(link.path + "/b", in: place.workspace))
            #expect(await !asks("c", in: link))
            #expect(await asks(link.path + "/../outside/keep", in: link))
            let other = place.fixture.root.path + "/WORKSPACE"
            let ignoresCase = FileManager.default.fileExists(atPath: other)
            #expect(await asks(other + "/d", in: place.workspace) == !ignoresCase)
        }
    }

    /// A patch changes the file a link leads to, the one the request names, and
    /// leaves the link.
    @Test
    func aPatchGoesThroughALink() async throws {
        try await Self.run { place in
            let link = place.workspace.path + "/link"
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "../outside/keep")
            let patch = "*** Begin Patch\n*** Update File: link\n@@\n-keep\n+new\n*** End Patch"
            let outcome = await place.fixture.call(
                "local.applyPatch", ["patch": patch], answering: true, in: place.workspace
            )
            #expect(outcome.requests.map(\.command) == ["apply patch: \(place.resolved("outside"))/keep"])
            #expect(outcome.result.status == .completed)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == "../outside/keep")
            let changed = try String(contentsOfFile: place.resolved("outside") + "/keep", encoding: .utf8)
            #expect(changed.hasPrefix("new"))
        }
    }

    /// A path that is not what it looks like is refused or spelled out.
    @Test
    func invisibleCharactersInAPathAreRefusedOrShown() async throws {
        try await Self.run { place in
            for name in ["local.write", "local.read"] {
                let outcome = await place.fixture.call(
                    name, ["path": place.support.path + "/permissions.json\u{0}x", "content": "x"],
                    answering: true, in: place.workspace
                )
                #expect(outcome.requests.isEmpty && outcome.result.output.contains("NUL"), "\(name)")
            }
            let request = await place.fixture.call(
                "local.write", ["path": "../outside/a\u{1}b", "content": "x"], answering: false, in: place.workspace
            ).requests.first
            #expect(request?.command == "write $'\(place.resolved("outside"))/a\\u0001b'")
            #expect(request?.title.contains("\\u0001") == true)
        }
    }

    // MARK: - The support directory

    @Test
    func theSupportDirectoryIsNotPartOfAWorkspaceThatContainsIt() async throws {
        try await Self.run { place in
            let support = place.resolved("support")
            let home = place.fixture.root
            let inHome = await place.fixture.call("local.write", ["path": "notes.txt", "content": "x"], answering: false, in: home)
            #expect(inHome.requests.isEmpty)
            for path in ["support/notes.txt", "SUPPORT/notes.txt", "support/agents.json", "support/features/new/feature.json"] {
                let outcome = await place.fixture.call(
                    "local.write", ["path": path, "content": "x"], answering: false, in: home,
                    allowedToolNames: ["local.write"]
                )
                #expect(outcome.requests.map(\.command) == ["write \(place.resolved(path))"])
            }
            // A worktree inside it is a workspace like any other.
            let worktree = place.support.appendingPathComponent("worktrees/one", isDirectory: true)
            try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
            let inWorktree = await place.fixture.call("local.write", ["path": "a", "content": "x"], answering: false, in: worktree)
            #expect(inWorktree.requests.isEmpty && inWorktree.result.status == .completed)
            let sibling = await place.fixture.call("local.write", ["path": "../two", "content": "x"], answering: false, in: worktree)
            #expect(sibling.requests.map(\.command) == ["write \(support)/worktrees/two"])
        }
    }

    @Test
    func theGrantOfAScaffoldOpensTheFeaturesDirectoryOnly() async throws {
        try await Self.run { place in
            let features = place.support.appendingPathComponent("features", isDirectory: true)
            try FileManager.default.createDirectory(
                at: features.appendingPathComponent("one"), withIntermediateDirectories: true
            )
            func asks(_ path: String, _ allowedToolNames: Set<String>?) async -> Bool {
                await !place.fixture.call(
                    "local.write", ["path": path, "content": "x"], answering: false,
                    in: place.workspace, allowedToolNames: allowedToolNames
                ).requests.isEmpty
            }
            let source = features.path + "/one/main.swift"
            #expect(await asks(source, ["local.write"]))
            #expect(await asks(source, nil))
            #expect(await !asks(source, ["local.write", "feature.scaffold"]))
            #expect(FileManager.default.fileExists(atPath: source))
            #expect(await asks(place.support.path + "/notes.txt", ["local.write", "feature.scaffold"]))
        }
    }

    // MARK: - An editor's file system

    @Test
    func theEditorOfAClientFollowsTheSameRules() async throws {
        try await Self.run { place in
            let touched = Mutex<[String]>([])
            let client = ClientTextFileSystem(
                read: { url in
                    touched.withLock { $0.append(url.path) }
                    return Self.secret
                },
                write: { url, _ in touched.withLock { $0.append(url.path) } },
                edit: { url, _ in
                    touched.withLock { $0.append(url.path) }
                    return ("", "")
                }
            )
            await ClientTextFileSystem.$current.withValue(client) {
                for (name, extra) in [("local.read", [:]), ("local.write", ["content": "x"]),
                                      ("local.edit", ["old": "a", "new": "b"])] {
                    let manifest = await place.fixture.call(
                        name, extra.merging(["path": place.settings.path]) { $1 }, answering: true, in: place.workspace
                    )
                    #expect(manifest.result.status == .permissionDenied && manifest.requests.isEmpty)
                }
                let outside = await place.fixture.call(
                    "local.write", ["path": "../outside/keep", "content": "x"], answering: false, in: place.workspace
                )
                #expect(outside.requests.count == 1)
                #expect(touched.withLock { $0 }.isEmpty)
                let inside = await place.fixture.call(
                    "local.write", ["path": "file.txt", "content": "x"], answering: false, in: place.workspace
                )
                #expect(inside.requests.isEmpty && inside.result.status == .completed)
                #expect(touched.withLock { $0.count } == 1)
            }
        }
    }

    // MARK: - Fixture

    private struct Place {
        let fixture: ConsentGateFixture
        let workspace: URL
        let support: URL
        var settings: URL { support.appendingPathComponent("settings.json") }

        /// The path of a folder of the fixture as a request shows it.
        func resolved(_ name: String) -> String {
            fixture.root.resolvingSymlinksInPath().path + "/" + name
        }

        func names(_ folder: String) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: fixture.root.path + "/" + folder).sorted()
        }
    }

    /// `workspace`, `outside`, and the `support` directory of the call, side by side.
    private static func run(_ body: (Place) async throws -> Void) async throws {
        try await ConsentGateFixture.run { fixture in
            let place = Place(
                fixture: fixture,
                workspace: fixture.root.appendingPathComponent("workspace", isDirectory: true),
                support: fixture.root.appendingPathComponent("support", isDirectory: true)
            )
            for name in ["workspace", "outside", "support"] {
                try FileManager.default.createDirectory(
                    at: fixture.root.appendingPathComponent(name), withIntermediateDirectories: true
                )
            }
            try Data("first\n\(secret)\n".utf8).write(to: place.workspace.appendingPathComponent("file.txt"))
            try Data("keep".utf8).write(to: fixture.root.appendingPathComponent("outside/keep"))
            try Data("agents \(secret)".utf8).write(to: place.support.appendingPathComponent("agents.json"))
            try Data(("only-in-the-manifest\n" + String(repeating: "\(secret)\n", count: 50)).utf8).write(to: place.settings)
            try await body(place)
        }
    }
}
