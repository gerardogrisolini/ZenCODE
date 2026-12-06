//
//  ChatSessionControllerKnownProjectsTests.swift
//  ZenCODE
//
//  The known projects of an Organizer session are a snapshot of the registry:
//  read when the agent is selected, when a session is restored, and when a new
//  session starts, and stable across the compositions in between.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChatSessionControllerKnownProjectsTests {
    private static let organizer = AgentProfile(id: "organizer", name: "Organizer", role: .organizer)

    /// A folder named by a UUID under the temporary directory that a session
    /// was opened in, recorded in the support directory of the running test.
    private final class Projects: @unchecked Sendable {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-chat-projects-\(UUID().uuidString)", isDirectory: true)

        func open(_ name: String) throws {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Runs `operation` with the folders under the temporary directory
    /// eligible as known projects, as the folders of a real user are.
    private static func withKnownProjects<T>(
        _ operation: () async throws -> T
    ) async throws -> T {
        try await KnownProjectEligibility.withTemporaryRoots([], operation: operation)
    }

    private static func sessionContext(
        _ harness: ChatManagementHarness
    ) async throws -> String {
        let configuration = await harness.runtime.configuration(for: harness.controller.sessionID)
        return try #require(configuration?.dynamicContext)
    }

    @Test
    func theSnapshotIsStableBetweenCompositionsAndTakenAgainAtEachSelectionAndNewSession() async throws {
        let projects = Projects()
        defer { projects.remove() }
        try await Self.withKnownProjects {
            try await withChatHarness(
                catalog: .hosted(agents: [ChatTestFixtures.developer, Self.organizer])
            ) { harness in
                let controller = harness.controller
                try projects.open("alpha")
                try await harness.startSession()
                #expect(controller.knownProjectsCache == nil)

                _ = try await controller.selectAgent(Self.organizer)
                let selected = try await Self.sessionContext(harness)
                #expect(selected.contains("Known projects:"))
                #expect(selected.contains("- alpha \u{2014} "))
                #expect(!selected.contains("Projects in the launch folder:"))
                #expect(controller.knownProjectsCache != nil)

                // A project that becomes known later is not in the prompt of the
                // sends and of the `/tools` changes that recompose it.
                try projects.open("beta")
                for allowedToolNames in [Set(["local.read"]), Set(["local.read", "agent.create"])] {
                    let recomposed = controller.currentPromptSections(
                        allowedToolNames: allowedToolNames,
                        responseLanguageSection: nil
                    ).dynamicContext
                    #expect(recomposed.contains("- alpha \u{2014} "))
                    #expect(!recomposed.contains("- beta \u{2014} "))
                }

                // Selecting the agent again reads the projects again.
                _ = try await controller.selectAgent(Self.organizer)
                let reselected = try await Self.sessionContext(harness)
                #expect(reselected.contains("- alpha \u{2014} "))
                #expect(reselected.contains("- beta \u{2014} "))

                // So does a new session started in place.
                try projects.open("gamma")
                _ = try await controller.startNewSession(newSessionID: "new-\(UUID().uuidString)")
                let fresh = try await Self.sessionContext(harness)
                #expect(fresh.contains("- gamma \u{2014} "))
            }
        }
    }

    @Test
    func aRestoredSessionReadsTheProjectsAgain() async throws {
        let projects = Projects()
        defer { projects.remove() }
        try await Self.withKnownProjects {
            try await withChatHarness(
                catalog: .hosted(agents: [ChatTestFixtures.developer, Self.organizer])
            ) { harness in
                let controller = harness.controller
                try projects.open("alpha")
                try await harness.startSession()
                _ = try await controller.selectAgent(Self.organizer)
                _ = await controller.saveSession(named: "kept", contextWindow: nil)
                let saved = try #require(
                    TerminalSessionStore.savedSessions(for: harness.workspace).first
                )

                try projects.open("beta")
                _ = try await controller.loadSavedSession(saved)

                // The restored session sends the prompt it was saved with; the
                // next composition reads the registry, not the snapshot that
                // was taken before the restore.
                let recomposed = controller.currentPromptSections(
                    allowedToolNames: ["local.read", "agent.create"],
                    responseLanguageSection: nil
                ).dynamicContext
                #expect(recomposed.contains("- alpha \u{2014} "))
                #expect(recomposed.contains("- beta \u{2014} "))
            }
        }
    }

    @Test
    func anAgentThatDoesNotWorkAcrossProjectsNeverReadsThem() async throws {
        let projects = Projects()
        defer { projects.remove() }
        try await Self.withKnownProjects {
            try await withChatHarness(
                catalog: .hosted(agents: [ChatTestFixtures.developer, Self.organizer])
            ) { harness in
                let controller = harness.controller
                try projects.open("alpha")
                try await harness.startSession()

                _ = try await controller.selectAgent(ChatTestFixtures.developer)
                let context = try await Self.sessionContext(harness)

                #expect(!context.contains("Known projects:"))
                #expect(!context.contains("alpha"))
                #expect(controller.knownProjectsForSelectedAgent() == nil)
                #expect(controller.knownProjectsCache == nil)

                // Leaving the Organizer drops its snapshot's use at once.
                _ = try await controller.selectAgent(Self.organizer)
                #expect(controller.knownProjectsCache != nil)
                _ = try await controller.selectAgent(ChatTestFixtures.developer)
                #expect(controller.knownProjectsForSelectedAgent() == nil)
                let left = try await Self.sessionContext(harness)
                #expect(!left.contains("Known projects:"))
            }
        }
    }
}
