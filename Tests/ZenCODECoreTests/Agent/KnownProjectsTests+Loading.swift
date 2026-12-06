//
//  KnownProjectsTests+Loading.swift
//  ZenCODE
//
//  Reading the known projects: the union of `project.json` and `agents.json`,
//  what is left out, the order and the limit.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension KnownProjectsTests {
    private static func register(_ folder: URL) throws {
        try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
    }

    private static func project(_ folder: URL) -> KnownProject {
        KnownProject(
            name: ProjectStorageKey.projectName(for: folder),
            path: path(of: folder)
        )
    }

    // MARK: - Union

    @Test
    func anEmptyOrMissingSupportDirectoryKnowsNoProject() async throws {
        try await Environment.run { environment in
            #expect(KnownProjects.load() == KnownProjects(projects: [], omittedCount: 0))

            try FileManager.default.removeItem(at: environment.support)
            #expect(KnownProjects.load() == KnownProjects(projects: [], omittedCount: 0))
        }
    }

    @Test
    func projectFilesAndAgentSelectionsAreMergedWithoutDuplicates() async throws {
        try await Environment.run { environment in
            let sessionOnly = try environment.folder("session-only")
            let selectionOnly = try environment.folder("selection-only")
            let both = try environment.folder("both")
            let sameNameElsewhere = try environment.folder("elsewhere/both")
            try Self.register(sessionOnly)
            try Self.register(both)
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: selectionOnly)
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: both)
            try ProjectAgentSelectionStore.save(agentIDs: [String](), workspaceRootURL: sameNameElsewhere)

            let known = KnownProjects.load()

            #expect(known.omittedCount == 0)
            #expect(known.projects == [
                Self.project(both),
                Self.project(sameNameElsewhere),
                Self.project(selectionOnly),
                Self.project(sessionOnly)
            ].sorted { ($0.name, $0.path) < ($1.name, $1.path) })
        }
    }

    @Test
    func readingModifiesNothing() async throws {
        try await Environment.run { environment in
            let first = try environment.folder("first")
            let second = try environment.folder("second")
            try Self.register(first)
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: second)
            let before = try Self.snapshot(of: environment.support)

            _ = KnownProjects.load()
            _ = KnownProjects.matches(for: "first")

            #expect(try Self.snapshot(of: environment.support) == before)
        }
    }

    /// Every file under `directory` with its bytes.
    private static func snapshot(of directory: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let enumerator = try #require(FileManager.default.enumerator(atPath: directory.path))
        for case let relativePath as String in enumerator {
            let url = directory.appendingPathComponent(relativePath)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                files[relativePath] = try Data(contentsOf: url)
            }
        }
        return files
    }

    @Test
    func theAgentSelectionPathIsTakenAsWritten() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("selected")
            let url = environment.agentsFile(of: folder)
            try environment.write(
                #"{"agentIDs":["developer"],"version":1,"workspacePath":"\#(Self.path(of: folder))/"}"#,
                to: url
            )

            #expect(KnownProjects.load().projects == [Self.project(folder)])
        }
    }

    @Test
    func unusableFilesContributeNothing() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            let path = Self.path(of: folder)
            let projectURL = environment.projectFile(of: folder)
            let agentsURL = environment.agentsFile(of: folder)
            let unusableProjectFiles = [
                "garbage",
                #"{"paths":["\#(path)"],"version":2}"#,
                #"{"paths":["\#(path)"],"version":0}"#,
                #"{"paths":["\#(path)"]}"#,
                #"{"paths":"\#(path)","version":1}"#,
                #"{"paths":["relative/alpha","","alpha"],"version":1}"#
            ]
            for contents in unusableProjectFiles {
                try environment.write(contents, to: projectURL)
                #expect(KnownProjects.load().projects.isEmpty, "\(contents)")
            }
            try FileManager.default.removeItem(at: projectURL)

            let unusableSelections = [
                "garbage",
                #"{"agentIDs":["developer"],"version":2,"workspacePath":"\#(path)"}"#,
                #"{"agentIDs":["developer"],"workspacePath":"\#(path)"}"#,
                #"{"agentIDs":["developer"],"version":1}"#,
                #"{"agentIDs":["developer"],"version":1,"workspacePath":"alpha"}"#
            ]
            for contents in unusableSelections {
                try environment.write(contents, to: agentsURL)
                #expect(KnownProjects.load().projects.isEmpty, "\(contents)")
            }
        }
    }

    // MARK: - What is left out

    @Test
    func foldersThatNoLongerExistAreLeftOut() async throws {
        try await Environment.run { environment in
            let kept = try environment.folder("kept")
            let removedAfterSession = try environment.folder("removed-after-session")
            let removedAfterSelection = try environment.folder("removed-after-selection")
            let replacedByAFile = try environment.folder("replaced-by-a-file")
            try Self.register(kept)
            try Self.register(removedAfterSession)
            try Self.register(replacedByAFile)
            try ProjectAgentSelectionStore.save(
                agentIDs: ["developer"],
                workspaceRootURL: removedAfterSelection
            )
            #expect(KnownProjects.load().projects.count == 4)

            try FileManager.default.removeItem(at: removedAfterSession)
            try FileManager.default.removeItem(at: removedAfterSelection)
            try FileManager.default.removeItem(at: replacedByAFile)
            try Data("now a file".utf8).write(to: replacedByAFile)

            #expect(KnownProjects.load().projects == [Self.project(kept)])
        }
    }

    @Test
    func theSupportDirectoryAndItsContentsAreLeftOut() async throws {
        try await Environment.run { environment in
            let project = try environment.folder("project")
            let inside = environment.support.appendingPathComponent("memory/graph", isDirectory: true)
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            try Self.register(project)
            // Written by hand, or by a session of an older version.
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: inside)
            try ProjectAgentSelectionStore.save(
                agentIDs: ["developer"],
                workspaceRootURL: environment.support
            )
            try environment.write(
                #"{"paths":["\#(Self.path(of: inside))","\#(Self.path(of: environment.support))"],"version":1}"#,
                to: environment.projectFile(of: inside)
            )

            #expect(KnownProjects.load().projects == [Self.project(project)])
        }
    }

    @Test
    func temporaryFoldersAreLeftOut() async throws {
        try await Environment.run { environment in
            let temporary = try environment.folder("scratch")
            let inside = try environment.folder("scratch/app")
            let kept = try environment.folder("kept")
            try Self.register(temporary)
            try Self.register(inside)
            try Self.register(kept)
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: inside)
            #expect(KnownProjects.load().projects.count == 3)

            // The registry reads under the temporary roots in force when it is
            // read, not when the folders were registered.
            KnownProjectEligibility.withTemporaryRoots([temporary.path]) {
                #expect(KnownProjects.load().projects == [Self.project(kept)])
            }
        }
    }

    @Test
    func theSystemTemporaryDirectoriesAreLeftOutWhenRead() async throws {
        // `nil` keeps the system temporary roots, and the folders of the test
        // live under the real temporary directory: files written by hand, or
        // by a session that ran where the folder was allowed, name nothing.
        try await Environment.run(temporaryRoots: nil) { environment in
            let folder = try environment.folder("alpha")
            try environment.write(
                #"{"paths":["\#(Self.path(of: folder))"],"version":1}"#,
                to: environment.projectFile(of: folder)
            )
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: folder)

            #expect(KnownProjects.load().projects.isEmpty)

            // The same files, read where the temporary roots are somewhere else.
            KnownProjectEligibility.withTemporaryRoots([]) {
                #expect(KnownProjects.load().projects == [Self.project(folder)])
            }
        }
    }

    // MARK: - Name

    @Test
    func theNameIsTheProjectNameOfTheFolder() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("Zürich App")
            try Self.register(folder)

            let project = try #require(KnownProjects.load().projects.first)

            #expect(project.name == ProjectStorageKey.projectName(forPath: Self.path(of: folder)))
            #expect(project.name == "Zürich App".precomposedStringWithCanonicalMapping)
            #expect(project.path == Self.path(of: folder))
        }
    }

    // MARK: - Order

    @Test
    func projectsAreSortedByNameWithoutCaseThenNameThenPath() async throws {
        try await Environment.run { environment in
            let folders = try [
                "z/beta", "a/beta", "Beta", "alpha", "Alpha", "ALPHA", "gamma", "_first", "2nd"
            ].map { try environment.folder($0) }
            for folder in folders {
                try Self.register(folder)
            }

            let known = KnownProjects.load().projects

            let expected = folders.map(Self.project).sorted { lhs, rhs in
                let lhsKey = lhs.name.lowercased()
                let rhsKey = rhs.name.lowercased()
                if lhsKey != rhsKey { return lhsKey < rhsKey }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.path < rhs.path
            }
            #expect(known == expected)
            // Spelled out, so the expectation above is not just the code again.
            #expect(known.map(\.name) == [
                "2nd", "_first", "ALPHA", "Alpha", "alpha", "Beta", "beta", "beta", "gamma"
            ])
            let betas = known.filter { $0.name == "beta" }.map(\.path)
            #expect(betas == betas.sorted())
        }
    }

    @Test
    func theOrderDoesNotDependOnHowTheFilesWereWritten() async throws {
        try await Environment.run { environment in
            let folders = try ["delta", "alpha", "charlie", "bravo"].map { try environment.folder($0) }
            for folder in folders {
                try Self.register(folder)
            }
            let first = KnownProjects.load()
            for folder in folders.reversed() {
                try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: folder)
            }

            #expect(KnownProjects.load() == first)
            #expect(first.projects.map(\.name) == ["alpha", "bravo", "charlie", "delta"])
        }
    }

    // MARK: - Limit

    @Test
    func theLimitCapsTheListAndCountsTheOmitted() async throws {
        try await Environment.run { environment in
            let folders = try (1...5).map { try environment.folder("project-\($0)") }
            for folder in folders {
                try Self.register(folder)
            }
            let all = KnownProjects.load().projects
            #expect(all.count == 5)

            let two = KnownProjects.load(limit: 2)
            #expect(two.projects == Array(all.prefix(2)))
            #expect(two.omittedCount == 3)

            let exact = KnownProjects.load(limit: 5)
            #expect(exact.projects == all)
            #expect(exact.omittedCount == 0)

            let beyond = KnownProjects.load(limit: 50)
            #expect(beyond.projects == all)
            #expect(beyond.omittedCount == 0)

            for limit in [0, -4] {
                let none = KnownProjects.load(limit: limit)
                #expect(none.projects.isEmpty)
                #expect(none.omittedCount == 5)
            }
        }
    }

    @Test
    func theDefaultLimitIsOneHundred() async throws {
        #expect(KnownProjects.defaultLimit == 100)
        try await Environment.run { environment in
            let folders = try (0..<102).map { try environment.folder(String(format: "p%03d", $0)) }
            for folder in folders {
                try Self.register(folder)
            }

            let known = KnownProjects.load()

            #expect(known.projects.count == 100)
            #expect(known.omittedCount == 2)
            #expect(known.projects.first?.name == "p000")
            #expect(known.projects.last?.name == "p099")
        }
    }
}
