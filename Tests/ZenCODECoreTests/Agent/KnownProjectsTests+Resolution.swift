//
//  KnownProjectsTests+Resolution.swift
//  ZenCODE
//
//  Resolving a reference, a name or a path, to a known project.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension KnownProjectsTests {
    /// A known project at `path`, named as the registry names it. The folder
    /// does not have to exist: these tests only resolve references.
    private static func known(_ path: String) -> KnownProject {
        KnownProject(name: ProjectStorageKey.projectName(forPath: path), path: path)
    }

    private static func register(_ folder: URL) throws {
        try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
    }

    // MARK: - By name

    @Test
    func aNameMatchesTheExactNameBeforeTheSameNameInAnotherCase() {
        let lower = Self.known("/work/a/app")
        let capitalized = Self.known("/work/b/App")
        let other = Self.known("/work/other")
        let projects = [lower, capitalized, other]

        #expect(KnownProjects.matches(for: "app", in: projects) == [lower])
        #expect(KnownProjects.matches(for: "App", in: projects) == [capitalized])
        #expect(KnownProjects.matches(for: "APP", in: projects) == [lower, capitalized])
        #expect(KnownProjects.matches(for: "other", in: projects) == [other])
        #expect(KnownProjects.matches(for: "OTHER", in: projects) == [other])
        #expect(KnownProjects.matches(for: "ap", in: projects).isEmpty)
        #expect(KnownProjects.matches(for: "apps", in: projects).isEmpty)
    }

    @Test
    func theReferenceIsTrimmed() {
        let app = Self.known("/work/app")

        #expect(KnownProjects.matches(for: "  app\n", in: [app]) == [app])
        #expect(KnownProjects.matches(for: "\t/work/app \n", in: [app]) == [app])
    }

    @Test
    func aNameMatchesWhicheverWayItIsComposed() {
        let project = Self.known("/work/Zürich")
        let decomposed = "Zu\u{308}rich"

        #expect(KnownProjects.matches(for: decomposed, in: [project]) == [project])
        #expect(KnownProjects.matches(for: "zürich", in: [project]) == [project])
    }

    @Test
    func aBlankReferenceMatchesNothing() {
        let projects = [Self.known("/work/app")]

        for reference in ["", "   ", "\n\t"] {
            #expect(KnownProjects.matches(for: reference, in: projects).isEmpty, "\(reference)")
        }
    }

    @Test
    func aRelativePathNeverMatches() {
        let app = Self.known("/work/org/app")
        let nested = KnownProject(name: "org/app", path: "/work/odd")

        for reference in [
            "org/app", "./app", "../app", "app/", "work/org/app", "org/app/", "a/b", "./"
        ] {
            #expect(KnownProjects.matches(for: reference, in: [app, nested]).isEmpty, "\(reference)")
        }
    }

    // MARK: - By path

    @Test
    func anAbsolutePathMatchesTheStandardizedPath() {
        let app = Self.known("/work/a/app")
        let other = Self.known("/work/b/app")

        for reference in [
            "/work/a/app", "/work/a/app/", "/work/a/./app", "/work/a/x/../app"
        ] {
            #expect(KnownProjects.matches(for: reference, in: [app, other]) == [app], "\(reference)")
        }
        #expect(KnownProjects.matches(for: "/work/a", in: [app, other]).isEmpty)
        #expect(KnownProjects.matches(for: "/work/a/app/sub", in: [app, other]).isEmpty)
        #expect(KnownProjects.matches(for: "/", in: [app, other]).isEmpty)
        // A path is compared as a path: the case of its name matters.
        #expect(KnownProjects.matches(for: "/work/a/APP", in: [app, other]).isEmpty)
    }

    @Test
    func aLeadingTildeIsExpanded() {
        let home = NSString(string: "~").expandingTildeInPath
        let app = Self.known("\(home)/zencode-known-projects-probe/app")
        let tilded = Self.known("/work/~notes")
        let projects = [app, tilded]

        #expect(KnownProjects.matches(for: "~/zencode-known-projects-probe/app", in: projects) == [app])
        #expect(KnownProjects.matches(for: " ~/zencode-known-projects-probe/app/ ", in: projects) == [app])
        #expect(KnownProjects.matches(for: "~", in: projects).isEmpty)
        // A `~` that does not start a path is part of a name.
        #expect(KnownProjects.matches(for: "~notes", in: projects) == [tilded])
    }

    // MARK: - From the registry

    @Test
    func resolveReturnsTheProjectNamedByNameOrPath() async throws {
        try await Environment.run { environment in
            let app = try environment.folder("a/app")
            let tool = try environment.folder("tool")
            try Self.register(app)
            try Self.register(tool)

            #expect(try KnownProjects.resolve("tool") == KnownProject(name: "tool", path: Self.path(of: tool)))
            #expect(try KnownProjects.resolve("TOOL").path == Self.path(of: tool))
            #expect(try KnownProjects.resolve(Self.path(of: app)).name == "app")
            #expect(try KnownProjects.resolve(Self.path(of: app) + "/").path == Self.path(of: app))
            #expect(try KnownProjects.resolve("app").path == Self.path(of: app))
        }
    }

    @Test
    func resolveAlsoKnowsTheProjectsOfAnAgentSelection() async throws {
        try await Environment.run { environment in
            let selected = try environment.folder("selected")
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: selected)

            #expect(try KnownProjects.resolve("selected").path == Self.path(of: selected))
        }
    }

    @Test
    func symbolicLinkSpellingsOfAPathMatch() async throws {
        try await Environment.run { environment in
            let real = try environment.folder("real/app")
            let linkParent = try environment.folder("links")
            let link = linkParent.appendingPathComponent("app", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

            // Known through the folder, named through the link.
            try Self.register(real)
            #expect(try KnownProjects.resolve(Self.path(of: link)).path == Self.path(of: real))

            // And the other way round.
            try FileManager.default.removeItem(at: environment.support)
            try Self.register(link)
            #expect(try KnownProjects.resolve(Self.path(of: real)).path == Self.path(of: link))
        }
    }

    @Test
    func anExactPathWinsOverAnotherSpellingOfTheSameFolder() async throws {
        try await Environment.run { environment in
            let real = try environment.folder("real/app")
            let link = try environment.folder("links").appendingPathComponent("app", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            try Self.register(real)
            try Self.register(link)
            #expect(KnownProjects.load().projects.count == 2)

            #expect(try KnownProjects.resolve(Self.path(of: real)).path == Self.path(of: real))
            #expect(try KnownProjects.resolve(Self.path(of: link)).path == Self.path(of: link))
        }
    }

    @Test
    func resolutionConsidersTheProjectsBeyondTheListLimit() async throws {
        try await Environment.run { environment in
            let folders = try (1...3).map { try environment.folder("project-\($0)") }
            for folder in folders {
                try Self.register(folder)
            }
            let listed = KnownProjects.load(limit: 1)
            #expect(listed.projects.map(\.name) == ["project-1"])
            #expect(listed.omittedCount == 2)

            #expect(try KnownProjects.resolve("project-3").path == Self.path(of: folders[2]))
        }
    }

    // MARK: - Homonyms

    @Test
    func foldersWithTheSameNameAreAllMatchedByName() async throws {
        try await Environment.run { environment in
            let second = try environment.folder("b/app")
            let first = try environment.folder("a/app")
            let other = try environment.folder("other")
            try Self.register(second)
            try Self.register(first)
            try Self.register(other)

            let matches = KnownProjects.matches(for: "app")

            #expect(matches.map(\.path) == [Self.path(of: first), Self.path(of: second)])
            #expect(KnownProjects.matches(for: "APP") == matches)
            // The path of one of them names only it.
            #expect(KnownProjects.matches(for: Self.path(of: second)).map(\.path) == [Self.path(of: second)])
            #expect(try KnownProjects.resolve(Self.path(of: first)).path == Self.path(of: first))
        }
    }

    @Test
    func ambiguousNameListsEveryPathAndAsksForTheAbsoluteOne() async throws {
        try await Environment.run { environment in
            let second = try environment.folder("b/app")
            let first = try environment.folder("a/app")
            try Self.register(second)
            try Self.register(first)
            let paths = [Self.path(of: first), Self.path(of: second)]

            let error = try #require(throws: KnownProjectResolutionError.self) {
                try KnownProjects.resolve(" app ")
            }

            #expect(error == .ambiguous(reference: "app", paths: paths))
            let message = try #require(error.errorDescription)
            #expect(message == "'app' matches more than one known project: "
                + paths.joined(separator: ", ")
                + ". Use the absolute path of the one you mean.")
            #expect(error.localizedDescription == message)
            #expect(throws: KnownProjectResolutionError.ambiguous(reference: "APP", paths: paths)) {
                try KnownProjects.resolve("APP")
            }
        }
    }

    // MARK: - Unknown

    @Test
    func anUnknownReferenceIsNotAKnownProject() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("app")
            try Self.register(folder)

            let error = try #require(throws: KnownProjectResolutionError.self) {
                try KnownProjects.resolve("  missing\n")
            }

            #expect(error == .notKnown(reference: "missing"))
            let message = try #require(error.errorDescription)
            #expect(message == "'missing' is not a known project. Use the name or the absolute path "
                + "of a folder in which a ZenCODE session was opened.")
            #expect(error.localizedDescription == message)
            for reference in ["", "org/app", "./app", "/nowhere/app", Self.path(of: folder) + "/sub"] {
                #expect(
                    throws: KnownProjectResolutionError.notKnown(reference: reference)
                ) {
                    try KnownProjects.resolve(reference)
                }
            }
        }
    }

    @Test
    func aProjectWhoseFolderIsGoneIsNoLongerKnown() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("app")
            try Self.register(folder)
            #expect(try KnownProjects.resolve("app").path == Self.path(of: folder))

            try FileManager.default.removeItem(at: folder)

            #expect(throws: KnownProjectResolutionError.notKnown(reference: "app")) {
                try KnownProjects.resolve("app")
            }
            #expect(KnownProjects.matches(for: Self.path(of: folder)).isEmpty)
        }
    }
}
