//
//  LaunchFolderProjectsDeprecationTests.swift
//  ZenCODE
//
//  The launch-folder API released with v3.0.0 stays source compatible while it
//  is deprecated: it compiles, forwards to the known-projects signatures, and
//  ignores the values it is given.
//
//  Swift Testing refuses a deprecated suite or test, so the calls to the
//  deprecated API live in the members of a deprecated extension of a protocol,
//  and the tests reach them through the protocol: the tests themselves use no
//  deprecated symbol and the build stays free of deprecation warnings.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The old launch-folder signatures, as a caller of v3.0.0 wrote them, with
/// every value they take reduced to plain data.
protocol LaunchFolderAPICallers: Sendable {
    /// The names `LaunchFolderProjects.scan` reads in `folder`.
    func scannedFolderNames(in folder: URL) -> [String]
    /// `SystemPromptBuilder.launchFolderProjectsSection` given a stale listing.
    func sectionForStaleListing() -> String
    /// `AgentStandaloneSystemPrompt.promptSections` with the old parameters,
    /// and whether it listed the launch folder.
    func standalonePromptSections(
        cwd: String,
        role: AgentProfileRole?,
        passing: LaunchFolderArguments
    ) -> (sections: SystemPromptSections, listedTheFolder: Bool)
    func standardPromptSections(cwd: String, agent: AgentProfile) -> SystemPromptSections
    func appProvidedPromptSections(cwd: String, agent: AgentProfile) -> SystemPromptSections
}

/// Which of the two deprecated parameters of `promptSections` a call passes.
enum LaunchFolderArguments: Sendable {
    case listing
    case lister
    case both
}

struct LaunchFolderAPICallersWitness: LaunchFolderAPICallers {}

@available(*, deprecated, message: "Exercises the deprecated launch-folder API.")
extension LaunchFolderAPICallers {
    private static var staleListing: LaunchFolderProjects {
        LaunchFolderProjects(
            workingDirectoryPath: "/stale/launch",
            folderNames: ["stale-folder"],
            omittedCount: 4
        )
    }

    func scannedFolderNames(in folder: URL) -> [String] {
        LaunchFolderProjects.scan(workingDirectory: folder).folderNames
    }

    func sectionForStaleListing() -> String {
        SystemPromptBuilder.launchFolderProjectsSection(Self.staleListing)
    }

    func standalonePromptSections(
        cwd: String,
        role: AgentProfileRole?,
        passing: LaunchFolderArguments
    ) -> (sections: SystemPromptSections, listedTheFolder: Bool) {
        let listed = Mutex(false)
        let lister: (String) throws -> [String] = { _ in
            listed.withLock { $0 = true }
            return ["stale-folder"]
        }
        let sections: SystemPromptSections
        switch passing {
        case .listing:
            sections = AgentStandaloneSystemPrompt.promptSections(
                cwd: cwd,
                selectedAgentRole: role,
                launchFolderProjects: Self.staleListing
            )
        case .lister:
            sections = AgentStandaloneSystemPrompt.promptSections(
                cwd: cwd,
                selectedAgentRole: role,
                listLaunchFolder: lister
            )
        case .both:
            sections = AgentStandaloneSystemPrompt.promptSections(
                cwd: cwd,
                selectedAgentRole: role,
                launchFolderProjects: Self.staleListing,
                listLaunchFolder: lister
            )
        }
        return (sections, listed.withLock { $0 })
    }

    func standardPromptSections(cwd: String, agent: AgentProfile) -> SystemPromptSections {
        AgentSessionComposition.standardPromptSections(
            cwd: cwd,
            allowedToolNames: nil,
            selectedAgent: agent,
            launchFolderProjects: Self.staleListing
        )
    }

    func appProvidedPromptSections(cwd: String, agent: AgentProfile) -> SystemPromptSections {
        AgentSessionComposition.appProvidedPromptSections(
            "Provided instructions.",
            cwd: cwd,
            allowedToolNames: nil,
            selectedAgent: agent,
            launchFolderProjects: Self.staleListing
        )
    }
}

@Suite
struct LaunchFolderProjectsDeprecationTests {
    typealias Environment = KnownProjectsTestEnvironment

    private static let organizer = AgentProfile(id: "organizer", name: "Organizer", role: .organizer)

    /// The deprecated API, as a caller of it sees it.
    private static let callers: any LaunchFolderAPICallers = LaunchFolderAPICallersWitness()

    private static func registeringAProject(
        _ body: (_ launch: URL) throws -> Void
    ) async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save([ProjectAgentSelectionTestSupport.developer, organizer])
            let launch = try environment.folder("launch")
            let alpha = try environment.folder("projects/alpha")
            try KnownProjectRegistry.register(workingDirectory: alpha, role: .developer)
            try body(launch)
        }
    }

    @Test
    func theTypeStillScansAFolder() async throws {
        try await Environment.run { environment in
            let launch = try environment.folder("launch")
            try environment.folder("launch/Zulu")
            try environment.folder("launch/alpha")

            #expect(Self.callers.scannedFolderNames(in: launch) == ["alpha", "Zulu"])
        }
    }

    @Test
    func theSectionBuilderForwardsToTheKnownProjectsSection() async throws {
        try await Self.registeringAProject { _ in
            let section = Self.callers.sectionForStaleListing()

            #expect(section == SystemPromptBuilder.knownProjectsSection(KnownProjects.load()))
            #expect(section.hasPrefix("Known projects:"))
            #expect(!section.contains("stale-folder"))
            #expect(!section.contains("Projects in the launch folder:"))
        }
    }

    @Test
    func thePromptSectionsOfTheOldSignatureIgnoreTheLaunchFolderValues() async throws {
        try await Self.registeringAProject { launch in
            let new = AgentStandaloneSystemPrompt.promptSections(
                cwd: launch.path,
                selectedAgentRole: .organizer
            )

            for passing in [LaunchFolderArguments.listing, .lister, .both] {
                let old = Self.callers.standalonePromptSections(
                    cwd: launch.path,
                    role: .organizer,
                    passing: passing
                )

                #expect(old.sections == new, "\(passing)")
                #expect(old.sections.dynamicContext.contains("- alpha \u{2014} "), "\(passing)")
                #expect(!old.sections.dynamicContext.contains("stale-folder"), "\(passing)")
                #expect(!old.listedTheFolder, "\(passing)")
            }
        }
    }

    @Test
    func theCompositionHelpersOfTheOldSignaturesForward() async throws {
        try await Self.registeringAProject { launch in
            let organizer = Self.organizer

            let standard = Self.callers.standardPromptSections(cwd: launch.path, agent: organizer)
            #expect(standard == AgentSessionComposition.standardPromptSections(
                cwd: launch.path,
                allowedToolNames: nil,
                selectedAgent: organizer
            ))

            let provided = Self.callers.appProvidedPromptSections(cwd: launch.path, agent: organizer)
            #expect(provided == AgentSessionComposition.appProvidedPromptSections(
                "Provided instructions.",
                cwd: launch.path,
                allowedToolNames: nil,
                selectedAgent: organizer
            ))
            for sections in [standard, provided] {
                #expect(sections.dynamicContext.contains("- alpha \u{2014} "))
                #expect(!sections.combinedPrompt.contains("stale-folder"))
            }
        }
    }
}
