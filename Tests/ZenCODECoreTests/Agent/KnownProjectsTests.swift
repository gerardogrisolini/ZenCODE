//
//  KnownProjectsTests.swift
//  ZenCODE
//
//  Registry of known projects: the `project.json` a session leaves in the
//  support directory, which folders may be recorded, and the role that opts
//  out. Reading and resolution live in the `+Loading` and `+Resolution`
//  extensions, the registration from the session runner in
//  `AgentCoreSessionRunnerKnownProjectTests`.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A throwaway support directory and folder tree. Nothing here reads or writes
/// the real `~/.zencode`: the support directory is scoped to the running task.
struct KnownProjectsTestEnvironment {
    /// Parent of the support directory and of every folder of the test.
    let root: URL
    let support: URL

    /// Runs `body` with a fresh support directory scoped to it.
    ///
    /// The folders of the test live under the real temporary directory, which
    /// the registry excludes, so `temporaryRoots` replaces the excluded
    /// temporary directories for the duration of `body`: none by default,
    /// `nil` keeps the system ones.
    static func run<T>(
        temporaryRoots: [String]? = [],
        _ body: (KnownProjectsTestEnvironment) async throws -> T
    ) async throws -> T {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-known-projects-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = KnownProjectsTestEnvironment(root: root, support: support)
        return try await AppStorageDirectory.withSupportDirectoryURL(support) {
            guard let temporaryRoots else {
                return try await body(environment)
            }
            return try await KnownProjectEligibility.withTemporaryRoots(temporaryRoots) {
                try await body(environment)
            }
        }
    }

    /// Creates `work/<relativePath>` and returns it.
    @discardableResult
    func folder(_ relativePath: String) throws -> URL {
        let url = root
            .appendingPathComponent("work", isDirectory: true)
            .appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `<support>/projects/<project key>/<filename>` of the project `folder`
    /// belongs to.
    func file(_ filename: String, of folder: URL) -> URL {
        support
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(ProjectStorageKey.key(for: folder), isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
            .standardizedFileURL
    }

    func projectFile(of folder: URL) -> URL {
        file("project.json", of: folder)
    }

    func agentsFile(of folder: URL) -> URL {
        file("agents.json", of: folder)
    }

    /// Writes `contents` as `url`, creating its directory.
    func write(_ contents: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
    }

    /// What `register` writes for `paths`, byte by byte. The default JSON
    /// encoder escapes every `/`.
    static func projectJSON(paths: [String]) -> Data {
        let lines = paths
            .map { "    \"\($0.replacingOccurrences(of: "/", with: "\\/"))\"" }
            .joined(separator: ",\n")
        let text = """
        {
          "paths" : [
        \(lines)
          ],
          "version" : 1
        }
        """
        return Data(text.utf8)
    }
}

@Suite
struct KnownProjectsTests {
    typealias Environment = KnownProjectsTestEnvironment

    /// The path the registry records for `folder`.
    static func path(of folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    // MARK: - Role

    @Test
    func onlyTheOrganizerWorksAcrossProjects() {
        for role in AgentProfileRole.allCases {
            #expect(role.worksAcrossProjects == (role == .organizer), "\(role)")
        }
    }

    // MARK: - Format

    @Test
    func registeringWritesTheDocumentedFile() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")

            let didWrite = try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)

            #expect(didWrite)
            let url = environment.projectFile(of: folder)
            #expect(
                url.deletingLastPathComponent().lastPathComponent
                    == ProjectStorageKey.key(forProjectName: "alpha")
            )
            #expect(url == KnownProjectRegistry.manifestURL(workingDirectory: folder))
            #expect(try Data(contentsOf: url) == Environment.projectJSON(paths: [Self.path(of: folder)]))
        }
    }

    @Test
    func theFileIsNextToAnAgentSelectionAndLeavesItIdentical() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            try ProjectAgentSelectionStore.save(
                agentIDs: ["developer", "reviewer"],
                workspaceRootURL: folder
            )
            let agentsURL = environment.agentsFile(of: folder)
            #expect(agentsURL == ProjectAgentSelectionStore.manifestURL(workspaceRootURL: folder))
            let agentsBytes = try Data(contentsOf: agentsURL)
            let selection = ProjectAgentSelectionStore.load(workspaceRootURL: folder)

            try KnownProjectRegistry.register(workingDirectory: folder, role: nil)

            let projectURL = environment.projectFile(of: folder)
            #expect(projectURL.deletingLastPathComponent() == agentsURL.deletingLastPathComponent())
            #expect(try Data(contentsOf: agentsURL) == agentsBytes)
            #expect(ProjectAgentSelectionStore.load(workspaceRootURL: folder) == selection)

            // And saving the selection again leaves the project file alone.
            let projectBytes = try Data(contentsOf: projectURL)
            try ProjectAgentSelectionStore.save(
                agentIDs: ["developer", "reviewer"],
                workspaceRootURL: folder
            )
            #expect(try Data(contentsOf: projectURL) == projectBytes)
            #expect(try Data(contentsOf: agentsURL) == agentsBytes)
        }
    }

    @Test
    func theRecordedPathKeepsSymbolicLinksAndDropsTheTrailingSlash() async throws {
        try await Environment.run { environment in
            let real = try environment.folder("real/app")
            let link = environment.root
                .appendingPathComponent("work/links", isDirectory: true)
            try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
            let linkedApp = link.appendingPathComponent("app", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedApp, withDestinationURL: real)
            let spelledWithSlash = URL(fileURLWithPath: linkedApp.path + "/", isDirectory: true)

            try KnownProjectRegistry.register(workingDirectory: spelledWithSlash, role: .developer)

            let data = try Data(contentsOf: environment.projectFile(of: linkedApp))
            #expect(data == Environment.projectJSON(paths: [linkedApp.standardizedFileURL.path]))
            // Neither resolved nor with a trailing slash.
            #expect(Self.path(of: linkedApp).hasSuffix("/links/app"))
        }
    }

    @Test
    func sameNameFoldersShareOneFileWithSortedUniquePaths() async throws {
        try await Environment.run { environment in
            let second = try environment.folder("b/app")
            let first = try environment.folder("a/app")

            try KnownProjectRegistry.register(workingDirectory: second, role: .developer)
            try KnownProjectRegistry.register(workingDirectory: first, role: .developer)
            try KnownProjectRegistry.register(workingDirectory: second, role: .developer)

            #expect(environment.projectFile(of: first) == environment.projectFile(of: second))
            #expect(
                try Data(contentsOf: environment.projectFile(of: first))
                    == Environment.projectJSON(paths: [Self.path(of: first), Self.path(of: second)])
            )
        }
    }

    // MARK: - Writing only when the path is missing

    @Test
    func aListedPathIsNotRewritten() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            let other = try environment.folder("elsewhere/alpha")
            let url = environment.projectFile(of: folder)
            // Not what `register` would write: unsorted, with a duplicate and
            // an unstandardized spelling. Any rewrite would reformat it.
            let contents = #"{"version":1,"paths":["\#(Self.path(of: other))","\#(Self.path(of: folder))/","\#(Self.path(of: other))"]}"#
            try environment.write(contents, to: url)

            let didWrite = try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)

            #expect(!didWrite)
            #expect(try Data(contentsOf: url) == Data(contents.utf8))
        }
    }

    @Test
    func aMissingPathIsAddedToTheListedOnes() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("a/alpha")
            let other = try environment.folder("z/alpha")
            try environment.write(
                #"{"version":1,"paths":["\#(Self.path(of: other))","\#(Self.path(of: other))"]}"#,
                to: environment.projectFile(of: folder)
            )

            let didWrite = try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)

            #expect(didWrite)
            #expect(
                try Data(contentsOf: environment.projectFile(of: folder))
                    == Environment.projectJSON(paths: [Self.path(of: folder), Self.path(of: other)])
            )
        }
    }

    @Test
    func aNewerVersionIsNeitherReadNorOverwritten() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            let url = environment.projectFile(of: folder)
            // One whose layout this version could still decode, one it could not.
            let newer = [
                #"{"paths":["\#(Self.path(of: folder))"],"version":2}"#,
                #"{"paths":[{"path":"/somewhere"}],"version":2,"extra":true}"#
            ]
            for contents in newer {
                try environment.write(contents, to: url)

                let didWrite = try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)

                #expect(!didWrite, "\(contents)")
                #expect(try Data(contentsOf: url) == Data(contents.utf8), "\(contents)")
                #expect(KnownProjectRegistry.recordedPaths(in: Data(contents.utf8)) == nil)
                // The folder is not known through a file that is ignored.
                #expect(KnownProjects.load().projects.isEmpty, "\(contents)")
            }
        }
    }

    @Test
    func anUndecodableFileIsReplaced() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            let url = environment.projectFile(of: folder)
            let damaged = [
                "",
                "not json at all",
                "[]",
                #"{"version":1}"#,
                #"{"paths":"/x","version":1}"#,
                #"{"paths":["/x"]}"#,
                #"{"paths":["/x"],"version":0}"#,
                #"{"paths":["/x"],"version":-3}"#,
                #"{"paths":["/x"],"version":"1"}"#
            ]
            for contents in damaged {
                try environment.write(contents, to: url)

                let didWrite = try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)

                #expect(didWrite, "\(contents)")
                #expect(
                    try Data(contentsOf: url) == Environment.projectJSON(paths: [Self.path(of: folder)]),
                    "\(contents)"
                )
            }
        }
    }

    @Test
    func readableFilesKeepOnlyTheirAbsolutePathsWhenRewritten() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("a/alpha")
            let other = try environment.folder("b/alpha")
            try environment.write(
                #"{"paths":["relative/alpha","\#(Self.path(of: other))/./"],"version":1}"#,
                to: environment.projectFile(of: folder)
            )

            try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)

            #expect(
                try Data(contentsOf: environment.projectFile(of: folder))
                    == Environment.projectJSON(paths: [Self.path(of: folder), Self.path(of: other)])
            )
        }
    }

    // MARK: - What is never recorded

    @Test
    func theOrganizerRecordsNothing() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("launch-folder")

            let didWrite = try KnownProjectRegistry.register(workingDirectory: folder, role: .organizer)

            #expect(!didWrite)
            #expect(!FileManager.default.fileExists(
                atPath: environment.support.appendingPathComponent("projects").path
            ))
        }
    }

    @Test
    func everyOtherRoleAndNoRoleRecordTheFolder() async throws {
        let roles: [AgentProfileRole?] = AgentProfileRole.allCases.map { Optional($0) } + [nil]
        for role in roles where role != .organizer {
            try await Environment.run { environment in
                let folder = try environment.folder("alpha")

                let didWrite = try KnownProjectRegistry.register(workingDirectory: folder, role: role)

                #expect(didWrite, "\(String(describing: role))")
            }
        }
    }

    @Test
    func aMissingFolderOrAFileIsNotRecorded() async throws {
        try await Environment.run { environment in
            let missing = environment.root.appendingPathComponent("work/missing", isDirectory: true)
            let file = try environment.folder("files").appendingPathComponent("notes.txt")
            try Data("notes".utf8).write(to: file)

            #expect(try !KnownProjectRegistry.register(workingDirectory: missing, role: .developer))
            #expect(try !KnownProjectRegistry.register(workingDirectory: file, role: .developer))
            #expect(!FileManager.default.fileExists(
                atPath: environment.support.appendingPathComponent("projects").path
            ))
        }
    }

    @Test
    func theSupportDirectoryAndWhatIsInsideItAreNotRecorded() async throws {
        try await Environment.run { environment in
            let inside = environment.support.appendingPathComponent("projects/sub", isDirectory: true)
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            let sibling = try environment.folder("support-sibling")
            let lookalike = environment.root
                .appendingPathComponent("support-two", isDirectory: true)
            try FileManager.default.createDirectory(at: lookalike, withIntermediateDirectories: true)

            #expect(try !KnownProjectRegistry.register(workingDirectory: environment.support, role: .developer))
            #expect(try !KnownProjectRegistry.register(workingDirectory: inside, role: .developer))
            // A neighbour whose name merely starts like the support directory,
            // and the folder that contains it, are projects like any other.
            #expect(try KnownProjectRegistry.register(workingDirectory: lookalike, role: .developer))
            #expect(try KnownProjectRegistry.register(workingDirectory: sibling, role: .developer))
            #expect(try KnownProjectRegistry.register(workingDirectory: environment.root, role: .developer))
        }
    }

    @Test
    func aSymbolicLinkIntoTheSupportDirectoryIsNotRecorded() async throws {
        try await Environment.run { environment in
            let target = environment.support.appendingPathComponent("inside", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let link = try environment.folder("links").appendingPathComponent("to-support")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            #expect(try !KnownProjectRegistry.register(workingDirectory: link, role: .developer))
        }
    }

    @Test
    func theSystemTemporaryDirectoriesAreNotRecorded() async throws {
        // `nil` keeps the system temporary roots: the folders of this test
        // live under the real temporary directory.
        try await Environment.run(temporaryRoots: nil) { environment in
            let folder = try environment.folder("alpha")
            let temporary = FileManager.default.temporaryDirectory

            #expect(try !KnownProjectRegistry.register(workingDirectory: folder, role: .developer))
            #expect(try !KnownProjectRegistry.register(workingDirectory: temporary, role: .developer))
            #expect(!FileManager.default.fileExists(
                atPath: environment.support.appendingPathComponent("projects").path
            ))
        }
    }

    @Test
    func aFolderUnderTmpIsNotRecordedWhicheverWayItIsSpelled() async throws {
        try await Environment.run(temporaryRoots: nil) { environment in
            let name = "zencode-known-projects-\(UUID().uuidString)"
            let folder = URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            // `/private/tmp` on macOS, where `/tmp` is a symbolic link.
            let resolved = folder.resolvingSymlinksInPath()
            let spellings = [
                folder,
                resolved,
                URL(fileURLWithPath: "/private/tmp/\(name)", isDirectory: true),
                URL(fileURLWithPath: "/var/tmp", isDirectory: true)
            ].filter { FileManager.default.fileExists(atPath: $0.path) }

            #expect(!spellings.isEmpty)
            for spelling in spellings {
                #expect(
                    try !KnownProjectRegistry.register(workingDirectory: spelling, role: .developer),
                    "\(spelling.path)"
                )
            }
            #expect(!FileManager.default.fileExists(
                atPath: environment.support.appendingPathComponent("projects").path
            ))
        }
    }

    @Test
    func injectedTemporaryRootsExcludeTheirFoldersEvenThroughSymbolicLinks() async throws {
        try await Environment.run { environment in
            let temporary = try environment.folder("scratch")
            let inside = try environment.folder("scratch/deep/app")
            let outside = try environment.folder("outside/app")
            let linkedRoot = environment.root.appendingPathComponent("work/scratch-link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: temporary)
            let linkIntoRoot = try environment.folder("outside").appendingPathComponent("into-scratch")
            try FileManager.default.createSymbolicLink(at: linkIntoRoot, withDestinationURL: inside)

            // A root given by a path that is itself a symbolic link names the
            // same folder as its target.
            try KnownProjectEligibility.withTemporaryRoots([linkedRoot.path]) { () throws -> Void in
                #expect(try !KnownProjectRegistry.register(workingDirectory: temporary, role: .developer))
                #expect(try !KnownProjectRegistry.register(workingDirectory: inside, role: .developer))
                #expect(try !KnownProjectRegistry.register(workingDirectory: linkIntoRoot, role: .developer))
                #expect(try KnownProjectRegistry.register(workingDirectory: outside, role: .developer))
            }
            try KnownProjectEligibility.withTemporaryRoots([temporary.path]) { () throws -> Void in
                #expect(try !KnownProjectRegistry.register(workingDirectory: inside, role: .developer))
                #expect(try !KnownProjectRegistry.register(workingDirectory: linkIntoRoot, role: .developer))
            }
        }
    }

    // MARK: - Write failures

    @Test
    func aWriteFailureIsThrown() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            // `projects` is a file, so its per-project directory cannot exist.
            try Data("in the way".utf8).write(
                to: environment.support.appendingPathComponent("projects")
            )

            #expect(throws: (any Error).self) {
                try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            }
        }
    }
}
