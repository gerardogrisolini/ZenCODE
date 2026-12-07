//
//  OrganizerKnownProjectsPromptTests.swift
//  ZenCODE
//
//  The context of a session whose role works across projects: the known
//  projects in place of the launch folder, the roles of every configured
//  profile, the snapshot that does not follow the registry, and the roles that
//  never read it.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A file manager that records every directory listing, to tell whether a
/// composition read the registry of known projects.
private final class ListingRecorderFileManager: FileManager, @unchecked Sendable {
    private let paths = Mutex<[String]>([])

    var listedPaths: [String] {
        paths.withLock { $0 }
    }

    /// Whether the folder that holds the registry (`<support>/projects`) was
    /// listed.
    var listedTheRegistry: Bool {
        listedPaths.contains { $0.hasSuffix("/projects") }
    }

    override func contentsOfDirectory(atPath path: String) throws -> [String] {
        paths.withLock { $0.append(path) }
        return try super.contentsOfDirectory(atPath: path)
    }
}

@Suite
struct OrganizerKnownProjectsPromptTests {
    typealias Environment = KnownProjectsTestEnvironment

    private static let organizer = AgentProfile(id: "organizer", name: "Organizer", role: .organizer)
    private static let builder = AgentProfile(id: "builder", name: "Builder", role: .builder)
    private static let planner = AgentProfile(id: "planner", name: "Planner", role: .planner)

    private static let allProfiles = [
        ProjectAgentSelectionTestSupport.developer,
        ProjectAgentSelectionTestSupport.reviewer,
        ProjectAgentSelectionTestSupport.reporter,
        builder,
        planner,
        organizer
    ]

    /// Records `names` as projects, each in its own folder under `projects`.
    @discardableResult
    private static func register(
        _ names: [String],
        in environment: Environment,
        under parent: String = "projects"
    ) throws -> [URL] {
        try names.map { name in
            let folder = try environment.folder("\(parent)/\(name)")
            try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            return folder
        }
    }

    private static func context(
        cwd: URL,
        role: AgentProfileRole?,
        knownProjects: KnownProjects? = nil,
        allowedToolNames: Set<String>? = nil,
        fileManager: FileManager = .default
    ) -> String {
        AgentStandaloneSystemPrompt.promptSections(
            cwd: cwd.path,
            allowedToolNames: allowedToolNames,
            fileManager: fileManager,
            selectedAgentRole: role,
            knownProjects: knownProjects
        ).dynamicContext
    }

    private static let knownProjectsHeading = "Known projects:"

    // MARK: - The section

    @Test
    func theOrganizerContextListsTheKnownProjectsInPlaceOfTheLaunchFolder() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            // Siblings of the launch folder that no session was opened in.
            try environment.folder("launch/not-a-known-project")
            let projects = try Self.register(["zeta", "Alpha", "beta"], in: environment)

            let context = Self.context(cwd: launch, role: .organizer)

            let expected = SystemPromptBuilder.knownProjectsSection(KnownProjects.load())
            #expect(context.contains(expected))
            #expect(expected.contains("- Alpha \u{2014} \(projects[1].standardizedFileURL.path)"))
            // Case-insensitive order of the names.
            let positions = ["Alpha", "beta", "zeta"].compactMap { name in
                expected.range(of: "- \(name) \u{2014} ")?.lowerBound
            }
            #expect(positions.count == 3)
            #expect(positions == positions.sorted())
            // The role guidance comes first, the projects follow it.
            let delegation = try #require(context.range(of: "Delegation by role:"))
            let known = try #require(context.range(of: Self.knownProjectsHeading))
            #expect(delegation.lowerBound < known.lowerBound)
            // Nothing of the launch folder is listed any more.
            #expect(!context.contains("Projects in the launch folder:"))
            #expect(!context.contains("not-a-known-project"))
        }
    }

    @Test
    func anOrganizerWithoutKnownProjectsIsToldHowAFolderBecomesKnown() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")

            let context = Self.context(cwd: launch, role: .organizer)

            #expect(context.contains(
                "No project is known yet: a folder becomes known when a ZenCODE session is opened in it."
            ))
        }
    }

    @Test
    func projectsThatShareANameAreListedByPathAndAskForTheAbsolutePath() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            let first = try Self.register(["shared"], in: environment, under: "one")[0]
            let second = try Self.register(["shared"], in: environment, under: "two")[0]

            let context = Self.context(cwd: launch, role: .organizer)

            #expect(context.contains("- shared \u{2014} \(first.standardizedFileURL.path)"))
            #expect(context.contains("- shared \u{2014} \(second.standardizedFileURL.path)"))
            #expect(context.contains("Several projects share a name (`shared`)"))
        }
    }

    @Test
    func theSectionIsPartOfEveryCompositionOfAnOrganizerSession() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            try Self.register(["alpha"], in: environment)
            let organizer = Self.organizer

            let standard = AgentSessionComposition.standardPromptSections(
                cwd: launch.path,
                allowedToolNames: nil,
                selectedAgent: organizer
            )
            let provided = AgentSessionComposition.appProvidedPromptSections(
                "Provided instructions.",
                cwd: launch.path,
                allowedToolNames: nil,
                selectedAgent: organizer
            )
            // The ACP bridge and the app compose through the factory.
            let factoryStandard = AgentCoreAppSessionFactory.resolvedPromptSections(
                providedSystemPrompt: nil,
                cwd: launch.path,
                selectedAgent: organizer,
                allowedToolNames: nil
            )
            let factoryProvided = AgentCoreAppSessionFactory.resolvedPromptSections(
                providedSystemPrompt: "Provided instructions.",
                cwd: launch.path,
                selectedAgent: organizer,
                allowedToolNames: nil
            )

            for sections in [standard, provided, factoryStandard, factoryProvided] {
                #expect(sections.dynamicContext.contains(Self.knownProjectsHeading))
                #expect(sections.dynamicContext.contains("- alpha \u{2014} "))
                #expect(!sections.combinedPrompt.contains("Projects in the launch folder:"))
            }
        }
    }

    @Test
    func theKnownProjectsAreIndependentOfTheModelLockAndOfTheToolGrant() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            try Self.register(["alpha"], in: environment)

            let locked = AgentStandaloneSystemPrompt.promptSections(
                cwd: launch.path,
                locksModelToSession: true,
                selectedAgentRole: .organizer
            ).dynamicContext
            let withoutDelegation = Self.context(
                cwd: launch,
                role: .organizer,
                allowedToolNames: ["local.read"]
            )

            for context in [locked, withoutDelegation] {
                #expect(context.contains("- alpha \u{2014} "))
                #expect(!context.contains("Delegation by role:"))
            }
        }
    }

    // MARK: - Delegation by role

    @Test
    func theRolesAreThoseOfEveryConfiguredProfileNotOnlyThoseOfTheLaunchFolder() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            // The launch folder sees the organizer alone.
            try ProjectAgentSelectionStore.save(
                agentIDs: [Self.organizer.id],
                workspaceRootURL: launch
            )

            let context = Self.context(cwd: launch, role: .organizer)

            for role in ["developer", "reviewer", "reporter", "builder", "planner", "organizer"] {
                #expect(context.contains("- \(role): "), "\(role)")
            }
            // Only configured profiles count: there is no tester profile.
            #expect(!context.contains("- tester: "))
            #expect(!context.contains("- generic: "))
            #expect(!context.contains("Delegatable agent profiles and model bindings:"))
            #expect(!context.contains("No agent profile is associated with this project"))
        }
    }

    @Test
    func theWorkingDirectoryClauseNamesAKnownProjectAndExemptsTheBuilder() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")

            let context = Self.context(cwd: launch, role: .organizer)

            #expect(context.contains(
                "`workingDirectory` (the name or absolute path of a known project, see Known projects; "
                    + "required except with `profileRole: \"builder\"`), and a precise `prompt`."
            ))
            #expect(!context.contains("(the project folder, an existing directory inside your working directory)"))
        }
    }

    @Test
    func theMissingToolParagraphFollowsTheBuilderVisibleToTheLaunchFolder() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            let paragraph = "Developing a missing tool:"

            // Without a saved selection the launch folder sees the system
            // profiles, the builder among them.
            #expect(Self.context(cwd: launch, role: .organizer).contains(paragraph))

            // The builder is configured, so its role is listed, but the launch
            // folder does not see it.
            try ProjectAgentSelectionStore.save(
                agentIDs: [Self.organizer.id],
                workspaceRootURL: launch
            )
            let hidden = Self.context(cwd: launch, role: .organizer)
            #expect(hidden.contains("- builder: "))
            #expect(!hidden.contains(paragraph))
        }
    }

    // MARK: - Snapshot

    @Test
    func aSnapshotDoesNotFollowTheRegistryAndAnAbsentOneReadsItNow() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            try Self.register(["first"], in: environment)
            let snapshot = KnownProjects.load()
            try Self.register(["second"], in: environment)

            let fromSnapshot = Self.context(cwd: launch, role: .organizer, knownProjects: snapshot)
            let again = Self.context(cwd: launch, role: .organizer, knownProjects: snapshot)
            let readNow = Self.context(cwd: launch, role: .organizer)

            #expect(fromSnapshot == again)
            #expect(fromSnapshot.contains("- first \u{2014} "))
            #expect(!fromSnapshot.contains("- second \u{2014} "))
            #expect(readNow.contains("- first \u{2014} "))
            #expect(readNow.contains("- second \u{2014} "))
        }
    }

    // MARK: - Other roles

    @Test
    func aRoleThatDoesNotWorkAcrossProjectsNeverReadsTheRegistry() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.allProfiles)
            let launch = try environment.folder("launch")
            try Self.register(["alpha"], in: environment)
            let roles: [AgentProfileRole?] = [nil] + AgentProfileRole.allCases

            for role in roles {
                let recorder = ListingRecorderFileManager()
                // A snapshot handed to such a role is not used either.
                let snapshot = KnownProjects(
                    projects: [KnownProject(name: "intruder", path: "/intruder")],
                    omittedCount: 0
                )

                let context = Self.context(
                    cwd: launch,
                    role: role,
                    knownProjects: snapshot,
                    fileManager: recorder
                )

                let label = role?.rawValue ?? "no role"
                if role?.worksAcrossProjects == true {
                    #expect(context.contains("- intruder \u{2014} /intruder"), "\(label)")
                    #expect(!recorder.listedTheRegistry, "\(label): a snapshot is not read again")
                } else {
                    #expect(!context.contains(Self.knownProjectsHeading), "\(label)")
                    #expect(!context.contains("intruder"), "\(label)")
                    #expect(!context.contains("- alpha \u{2014} "), "\(label)")
                    #expect(!recorder.listedTheRegistry, "\(label)")
                }
            }

            // Without a snapshot the organizer reads the registry, the others
            // still do not.
            let organizerReads = ListingRecorderFileManager()
            _ = Self.context(cwd: launch, role: .organizer, fileManager: organizerReads)
            #expect(organizerReads.listedTheRegistry)
            let developerReads = ListingRecorderFileManager()
            _ = Self.context(cwd: launch, role: .developer, fileManager: developerReads)
            #expect(!developerReads.listedTheRegistry)
        }
    }
}
