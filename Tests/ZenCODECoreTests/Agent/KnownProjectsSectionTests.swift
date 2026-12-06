//
//  KnownProjectsSectionTests.swift
//  ZenCODE
//
//  The `Known projects:` section of the Organizer's context, built from a
//  value: its text for a list in order, an omitted tail, an empty list, and
//  projects that share a name.
//

import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct KnownProjectsSectionTests {
    private static let introduction = "Folders in which a ZenCODE session was opened, read when this agent was selected (a project that becomes known later appears after the agent is selected again). To work on one, pass its name or its absolute path as `workingDirectory` of `agent.create`."

    private static func section(
        _ projects: [KnownProject],
        omittedCount: Int = 0
    ) -> String {
        SystemPromptBuilder.knownProjectsSection(
            KnownProjects(projects: projects, omittedCount: omittedCount)
        )
    }

    @Test
    func listsTheProjectsInTheOrderGivenWithTheirNameAndPath() {
        let section = Self.section([
            KnownProject(name: "alpha", path: "/work/alpha"),
            KnownProject(name: "Beta", path: "/elsewhere/Beta"),
            KnownProject(name: "gamma", path: "/work/gamma"),
        ])

        #expect(section == """
        Known projects:
        \(Self.introduction)
        - alpha \u{2014} /work/alpha
        - Beta \u{2014} /elsewhere/Beta
        - gamma \u{2014} /work/gamma
        """)
    }

    @Test
    func countsTheProjectsThatAreNotListed() {
        let several = Self.section(
            [KnownProject(name: "alpha", path: "/work/alpha")],
            omittedCount: 3
        )
        #expect(several == """
        Known projects:
        \(Self.introduction)
        - alpha \u{2014} /work/alpha
        (3 more projects not listed.)
        """)

        let one = Self.section(
            [KnownProject(name: "alpha", path: "/work/alpha")],
            omittedCount: 1
        )
        #expect(one.hasSuffix("(1 more project not listed.)"))

        // Nothing listed but something omitted is not an empty registry.
        let onlyOmitted = Self.section([], omittedCount: 2)
        #expect(onlyOmitted == """
        Known projects:
        \(Self.introduction)
        (2 more projects not listed.)
        """)
    }

    @Test
    func anEmptyListSaysHowAFolderBecomesKnown() {
        #expect(Self.section([]) == """
        Known projects:
        \(Self.introduction)
        No project is known yet: a folder becomes known when a ZenCODE session is opened in it.
        """)
    }

    @Test
    func projectsThatShareANameAskForTheAbsolutePath() {
        let section = Self.section([
            KnownProject(name: "api", path: "/one/api"),
            KnownProject(name: "api", path: "/two/api"),
            KnownProject(name: "api", path: "/three/api"),
            KnownProject(name: "web", path: "/one/web"),
            KnownProject(name: "docs", path: "/one/docs"),
            KnownProject(name: "docs", path: "/two/docs"),
        ])

        #expect(section == """
        Known projects:
        \(Self.introduction)
        - api \u{2014} /one/api
        - api \u{2014} /two/api
        - api \u{2014} /three/api
        - web \u{2014} /one/web
        - docs \u{2014} /one/docs
        - docs \u{2014} /two/docs
        Several projects share a name (`api`, `docs`): a name alone does not tell them apart, so pass the absolute path of the one you mean.
        """)
    }

    @Test
    func theSentenceAboutSharedNamesIsAbsentWhenEveryNameIsUnique() {
        let section = Self.section([
            KnownProject(name: "api", path: "/one/api"),
            KnownProject(name: "Api", path: "/two/Api"),
        ])

        #expect(!section.contains("Several projects share a name"))
    }
}
