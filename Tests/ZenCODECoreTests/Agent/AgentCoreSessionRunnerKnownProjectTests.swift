//
//  AgentCoreSessionRunnerKnownProjectTests.swift
//  ZenCODE
//
//  The session runner records the working directory of a top-level session in
//  the known projects, best effort, and records nothing for a role that works
//  across projects or for a delegated sub-agent.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct AgentCoreSessionRunnerKnownProjectTests {
    typealias Environment = KnownProjectsTestEnvironment

    private static func configuration(
        workingDirectory: URL,
        role: AgentProfileRole?,
        sessionID: String = "session-known-projects-\(UUID().uuidString)"
    ) -> AgentCoreSessionConfiguration {
        AgentCoreSessionConfiguration(
            sessionID: sessionID,
            modelID: "test-model",
            agentRole: role,
            workingDirectory: workingDirectory,
            systemPrompt: nil,
            cacheKey: nil,
            history: [],
            allowedToolNames: []
        )
    }

    private static func makeRunner() -> AgentCoreSessionRunner {
        let backend = CapturingAgentRuntimeBackend()
        return AgentCoreSessionRunner(backendFactory: { _, _ in backend })
    }

    private static func knownPaths() -> [String] {
        KnownProjects.load().projects.map(\.path)
    }

    private static func projectsDirectoryExists(in environment: Environment) -> Bool {
        FileManager.default.fileExists(
            atPath: environment.support.appendingPathComponent("projects").path
        )
    }

    @Test
    func creatingASessionRegistersItsWorkingDirectory() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            let runner = Self.makeRunner()

            try await runner.createSession(
                configuration: Self.configuration(workingDirectory: folder, role: .developer)
            )

            #expect(Self.knownPaths() == [folder.standardizedFileURL.path])
            #expect(
                try Data(contentsOf: environment.projectFile(of: folder))
                    == Environment.projectJSON(paths: [folder.standardizedFileURL.path])
            )
        }
    }

    @Test
    func restoringASessionRegistersItsWorkingDirectory() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("restored")
            let runner = Self.makeRunner()

            try await runner.restoreSession(
                configuration: Self.configuration(workingDirectory: folder, role: nil)
            )

            #expect(Self.knownPaths() == [folder.standardizedFileURL.path])
        }
    }

    @Test
    func theRegisteredPathIsTheOneTheSessionReceivedWithItsSymbolicLinks() async throws {
        try await Environment.run { environment in
            let real = try environment.folder("real/app")
            let linkParent = try environment.folder("links")
            let link = linkParent.appendingPathComponent("app", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let runner = Self.makeRunner()

            try await runner.createSession(
                configuration: Self.configuration(workingDirectory: link, role: .developer)
            )

            #expect(Self.knownPaths() == [link.standardizedFileURL.path])
        }
    }

    @Test
    func recreatingASessionDoesNotRewriteTheFile() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            let runner = Self.makeRunner()
            let sessionID = "session-recreated-\(UUID().uuidString)"
            let configuration = Self.configuration(
                workingDirectory: folder,
                role: .developer,
                sessionID: sessionID
            )
            try await runner.createSession(configuration: configuration)
            // Replace the bytes with an equivalent file that `register` would
            // format differently: any rewrite would show.
            let url = environment.projectFile(of: folder)
            let compact = Data(#"{"paths":["\#(folder.standardizedFileURL.path)"],"version":1}"#.utf8)
            try compact.write(to: url)

            try await runner.createSession(configuration: configuration)
            try await runner.restoreSession(configuration: configuration)

            #expect(try Data(contentsOf: url) == compact)
        }
    }

    @Test
    func everyRoleButTheOrganizerRegistersItsWorkingDirectory() async throws {
        let roles: [AgentProfileRole?] = AgentProfileRole.allCases.map { Optional($0) } + [nil]
        for role in roles {
            try await Environment.run { environment in
                let folder = try environment.folder("project")
                let runner = Self.makeRunner()

                try await runner.createSession(
                    configuration: Self.configuration(workingDirectory: folder, role: role)
                )

                let registered = Self.knownPaths() == [folder.standardizedFileURL.path]
                #expect(registered == (role != .organizer), "\(String(describing: role))")
            }
        }
    }

    @Test
    func theOrganizerRegistersNothingAndStillGetsItsSession() async throws {
        try await Environment.run { environment in
            let launchFolder = try environment.folder("launch-folder")
            let runner = Self.makeRunner()
            let configuration = Self.configuration(workingDirectory: launchFolder, role: .organizer)

            try await runner.createSession(configuration: configuration)
            try await runner.restoreSession(configuration: configuration)

            #expect(!Self.projectsDirectoryExists(in: environment))
            #expect(Self.knownPaths().isEmpty)
            let snapshot = await runner.snapshotSession(id: configuration.sessionID)
            #expect(snapshot?.workingDirectoryPath == launchFolder.path)
        }
    }

    @Test
    func aSessionInATemporaryFolderRegistersNothing() async throws {
        // The system temporary roots stay in force: this folder is under the
        // real temporary directory.
        try await Environment.run(temporaryRoots: nil) { environment in
            let folder = try environment.folder("temporary")
            let runner = Self.makeRunner()
            let configuration = Self.configuration(workingDirectory: folder, role: .developer)

            try await runner.createSession(configuration: configuration)

            #expect(!Self.projectsDirectoryExists(in: environment))
            #expect(await runner.snapshotSession(id: configuration.sessionID) != nil)
        }
    }

    @Test
    func aSessionInTheSupportDirectoryOrAMissingFolderRegistersNothing() async throws {
        try await Environment.run { environment in
            let missing = environment.root.appendingPathComponent("work/missing", isDirectory: true)
            let runner = Self.makeRunner()

            for folder in [environment.support, missing] {
                try await runner.createSession(
                    configuration: Self.configuration(workingDirectory: folder, role: .developer)
                )
            }

            #expect(!Self.projectsDirectoryExists(in: environment))
        }
    }

    @Test
    func aWriteFailureDoesNotFailTheSession() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            // `projects` is a file: the registry cannot create the project's
            // directory in it.
            try Data("in the way".utf8).write(
                to: environment.support.appendingPathComponent("projects")
            )
            #expect(throws: (any Error).self) {
                try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            }
            let runner = Self.makeRunner()
            let configuration = Self.configuration(workingDirectory: folder, role: .developer)

            try await runner.createSession(configuration: configuration)
            try await runner.restoreSession(configuration: configuration)

            let snapshot = await runner.snapshotSession(id: configuration.sessionID)
            #expect(snapshot?.workingDirectoryPath == folder.path)
            #expect(await runner.currentSessionGeneration(for: configuration.sessionID) != nil)
            #expect(Self.knownPaths().isEmpty)
        }
    }

    @Test
    func aDamagedFileDoesNotFailTheSessionEither() async throws {
        try await Environment.run { environment in
            let folder = try environment.folder("alpha")
            try environment.write("not json", to: environment.projectFile(of: folder))
            let runner = Self.makeRunner()

            try await runner.createSession(
                configuration: Self.configuration(workingDirectory: folder, role: .developer)
            )

            #expect(Self.knownPaths() == [folder.standardizedFileURL.path])
        }
    }

    @Test
    func theSessionsOfDelegatedSubAgentsAreNotRegistered() async throws {
        try await Environment.run { environment in
            let workspace = try environment.folder("workspace")
            let child = try environment.folder("workspace/child")
            let runner = Self.makeRunner()
            try await runner.createSession(
                configuration: Self.configuration(workingDirectory: workspace, role: .developer)
            )
            #expect(Self.knownPaths() == [workspace.standardizedFileURL.path])

            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = makeDirectSubAgentRuntime(backend: backend)
            _ = try await runtime.createAgents(
                arguments: [
                    "name": .string("worker"),
                    "profile": .string("Developer"),
                    "prompt": .string("Look around"),
                    "workingDirectory": .string("child")
                ],
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )
            await runtime.waitForDirectSubAgentTestWorkLoops()

            // The child session exists in the folder the coordinator gave it,
            // and nothing but the coordinator's own folder is known.
            let sessions = await backend.createdSessions()
            #expect(sessions.count == 1)
            #expect(sessions.first.map { URL(fileURLWithPath: $0.cwd).standardizedFileURL.path }
                == child.standardizedFileURL.path)
            #expect(Self.knownPaths() == [workspace.standardizedFileURL.path])
            #expect(!FileManager.default.fileExists(
                atPath: environment.projectFile(of: child).path
            ))
            await runtime.shutdown()
        }
    }

    @Test
    func aSubAgentAloneLeavesNoRegistry() async throws {
        try await Environment.run { environment in
            let workspace = try environment.folder("workspace")
            try environment.folder("workspace/child")
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = makeDirectSubAgentRuntime(backend: backend)

            _ = try await runtime.createAgents(
                arguments: [
                    "name": .string("worker"),
                    "profile": .string("Developer"),
                    "prompt": .string("Look around"),
                    "workingDirectory": .string("child")
                ],
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )
            await runtime.waitForDirectSubAgentTestWorkLoops()

            #expect(!Self.projectsDirectoryExists(in: environment))
            #expect(Self.knownPaths().isEmpty)
            await runtime.shutdown()
        }
    }

    @Test
    func parallelRunnersRegisterTheirOwnFolders() async throws {
        try await Environment.run { environment in
            let folders = try (0..<8).map { try environment.folder("app-\($0)") }

            try await withThrowingTaskGroup(of: Void.self) { group in
                for folder in folders {
                    group.addTask {
                        let runner = Self.makeRunner()
                        try await runner.createSession(
                            configuration: Self.configuration(workingDirectory: folder, role: .developer)
                        )
                    }
                }
                try await group.waitForAll()
            }

            // Different names are different projects, hence different files:
            // no write can be lost.
            #expect(Self.knownPaths() == folders.map { $0.standardizedFileURL.path })
        }
    }
}
