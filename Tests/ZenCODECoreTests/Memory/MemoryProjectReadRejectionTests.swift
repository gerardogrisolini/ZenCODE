//
//  MemoryProjectReadRejectionTests.swift
//  ZenCODECoreTests
//
//  What `project` refuses, and says: a session whose role does not work across
//  projects, a project that is not known, a value that is not a name or a
//  path, and every tool that changes memory, for every role. A refusal reads
//  and writes nothing.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryProjectReadRejectionTests {
    typealias Tools = MemoryProjectReadTools

    private static let readTools = ["memory.read", "memory.search", "memory.get"]
    private static let writeTools = ["memory.write", "memory.update", "memory.archive", "memory.restore"]

    /// The arguments of `tool` that make it valid without `project`.
    private static func arguments(of tool: String, id: String = UUID().uuidString) -> [String: JSONValue] {
        switch tool {
        case "memory.search": ["query": .string("pipeline")]
        case "memory.get", "memory.archive", "memory.restore": ["id": .string(id)]
        case "memory.update": ["id": .string(id), "content": .string("Summary: updated.")]
        case "memory.write": ["content": .string("Summary: written.")]
        default: [:]
        }
    }

    /// The context of a session of `role` that works in `folder`.
    private static func context(role: AgentProfileRole?, folder: URL) -> MemoryToolContext {
        role == .organizer
            ? Tools.organizer()
            : Tools.session(role: role, author: role?.title, folder: folder)
    }

    private static let allRoles: [AgentProfileRole?] = [nil] + AgentProfileRole.allCases

    // MARK: - A role that does not work across projects

    @Test
    func everyRoleButTheOrganizerIsRefusedAndToldProjectIsForTheOrganizer() async throws {
        try await MemoryProjectFixture.run { project in
            try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let before = try TreeSnapshot(project.environment.support)

            for role in Self.allRoles where role?.worksAcrossProjects != true {
                for tool in Self.readTools {
                    var arguments = Self.arguments(of: tool)
                    arguments["project"] = .string(project.name)
                    let message = await Tools.failure(
                        tool,
                        arguments,
                        context: Self.context(role: role, folder: project.folder)
                    )
                    #expect(
                        message == "\(tool) project: the project argument is only available to the Organizer. "
                            + "Omit it to use the memory of your own project.",
                        "\(role?.rawValue ?? "no role") \(tool)"
                    )
                }
            }
            #expect(try TreeSnapshot(project.environment.support) == before)
        }
    }

    @Test
    func aSessionWithoutAnyProfileInformationIsRefusedToo() async throws {
        try await MemoryProjectFixture.run { project in
            // The public initializer knows no role.
            let context = MemoryToolContext(graphTarget: .workspace(project.folder), author: "Developer")

            let message = await Tools.failure("memory.read", ["project": .string(project.name)], context: context)

            #expect(message?.contains("only available to the Organizer") == true)
        }
    }

    @Test
    func theSameSessionReadsItsOwnMemoryWithoutProjectOrWithANullOne() async throws {
        try await MemoryProjectFixture.run { project in
            let own = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let context = Self.context(role: .developer, folder: project.folder)

            let plain = try await Tools.run("memory.read", [:], context: context)
            let withNull = try await Tools.run("memory.read", ["project": .null], context: context)

            for output in [plain, withNull] {
                #expect(Tools.entries(of: output).map(\.id) == [own.id.uuidString])
                #expect(Tools.field("project", of: output) == nil)
            }
        }
    }

    // MARK: - The Organizer with a project it cannot use

    @Test
    func aProjectThatIsNotKnownIsRefusedWithTheWayToNameOne() async throws {
        try await MemoryProjectFixture.run { project in
            let unknownFolder = try project.environment.folder("projects/\(UUID().uuidString)")
            let references = ["no-such-project", unknownFolder.standardizedFileURL.path, "/no/such/folder", "../relative"]
            let before = try TreeSnapshot(project.environment.support)

            for reference in references {
                for tool in Self.readTools {
                    var arguments = Self.arguments(of: tool)
                    arguments["project"] = .string(reference)
                    let message = await Tools.failure(tool, arguments, context: Tools.organizer())
                    #expect(
                        message == "\(tool) project: '\(reference)' is not a known project. "
                            + "Use the name or the absolute path of a folder in which a ZenCODE session was opened.",
                        "\(tool) \(reference)"
                    )
                }
            }
            #expect(try TreeSnapshot(project.environment.support) == before)
        }
    }

    @Test
    func theReferenceInTheMessageIsTheTrimmedOne() async throws {
        try await MemoryProjectFixture.run { _ in
            let message = await Tools.failure(
                "memory.read",
                ["project": .string("  ghost  ")],
                context: Tools.organizer()
            )

            #expect(message?.hasPrefix("memory.read project: 'ghost' is not a known project.") == true)
        }
    }

    @Test
    func aValueThatIsNotAStringIsRefusedAsSuch() async throws {
        try await MemoryProjectFixture.run { _ in
            let values: [JSONValue] = [
                .number(3),
                .bool(true),
                .array([.string("one"), .string("two")]),
                .object(["name": .string("one")]),
            ]

            for value in values {
                for tool in Self.readTools {
                    var arguments = Self.arguments(of: tool)
                    arguments["project"] = value
                    let message = await Tools.failure(tool, arguments, context: Tools.organizer())
                    #expect(
                        message == "\(tool) project must be a string: the name or the absolute path "
                            + "of a known project.",
                        "\(tool) \(value)"
                    )
                }
            }
        }
    }

    @Test
    func anEmptyProjectIsRefusedAsEmpty() async throws {
        try await MemoryProjectFixture.run { _ in
            for reference in ["", "   ", "\n"] {
                for tool in Self.readTools {
                    var arguments = Self.arguments(of: tool)
                    arguments["project"] = .string(reference)
                    let message = await Tools.failure(tool, arguments, context: Tools.organizer())
                    #expect(
                        message == "\(tool) project is empty: pass the name or the absolute path "
                            + "of a known project (see Known projects), or omit it.",
                        "\(tool) \(reference.debugDescription)"
                    )
                }
            }
        }
    }

    // MARK: - The tools that change memory

    @Test
    func everyToolThatChangesMemoryRefusesProjectForEveryRoleAndChangesNothing() async throws {
        try await MemoryProjectFixture.run { project in
            let inProject = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let mine = try await MemoryService().writeEntry(
                content: "Summary: the dentist appointment is on Monday.",
                target: .global,
                author: "Organizer"
            )
            let before = try TreeSnapshot(project.environment.support)

            for role in Self.allRoles {
                for tool in Self.writeTools {
                    // The ids of both graphs: the call must not reach either.
                    for id in [inProject.id.uuidString, mine.id.uuidString] {
                        // A name, a path, and values that are no project at all.
                        let references: [JSONValue] = [
                            .string(project.name), .string(project.path), .string("no-such-project"), .number(3),
                        ]
                        for reference in references {
                            var arguments = Self.arguments(of: tool, id: id)
                            arguments["project"] = reference
                            let message = await Tools.failure(
                                tool,
                                arguments,
                                context: Self.context(role: role, folder: project.folder)
                            )
                            #expect(
                                message == "\(tool) does not accept project: the memory of another project "
                                    + "is read-only. Omit project to change your own memory.",
                                "\(role?.rawValue ?? "no role") \(tool)"
                            )
                        }
                    }
                }
            }

            #expect(try TreeSnapshot(project.environment.support) == before)
        }
    }

    @Test
    func theRefusalIsOfProjectAloneTheSameCallWithoutItOrWithANullOneRuns() async throws {
        try await MemoryProjectFixture.run { project in
            let context = Tools.organizer()

            let plain = try await Tools.run("memory.write", ["content": .string("Summary: the dentist is on Monday.")], context: context)
            let withNull = try await Tools.run(
                "memory.write",
                ["content": .string("Summary: the gym is on Tuesday."), "project": .null],
                context: context
            )

            #expect(Tools.field("written", of: plain) == .bool(true))
            #expect(Tools.field("written", of: withNull) == .bool(true))
            // Both landed in the journal of the Organizer, not in the project.
            #expect(!FileManager.default.fileExists(atPath: project.graphURL.path))
            let journal = try await Tools.run("memory.read", [:], context: context)
            #expect(Tools.entries(of: journal).count == 2)
        }
    }

    @Test
    func theWritesAndTheRecallOfTheOrganizerStayOnTheJournalWhileItReadsAProject() async throws {
        try await MemoryProjectFixture.run { project in
            let inProject = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let context = Tools.organizer()
            let projectGraphBefore = try Data(contentsOf: project.graphURL)

            // Read the project, then write: the entry is the Organizer's own.
            _ = try await Tools.run("memory.read", ["project": .string(project.name)], context: context)
            let written = try await Tools.run(
                "memory.write",
                ["content": .string("Summary: the user prefers morning meetings.")],
                context: context
            )

            #expect(try Data(contentsOf: project.graphURL) == projectGraphBefore)
            guard case let .object(entry)? = Tools.field("entry", of: written) else {
                Issue.record("no entry in the raw result")
                return
            }
            #expect(entry["author"]?.stringValue == "Organizer")
            let globalRead = try await Tools.run("memory.read", [:], context: context)
            #expect(Tools.entries(of: globalRead).map(\.id) == [entry["id"]?.stringValue ?? ""])
            #expect(!Tools.entries(of: globalRead).map(\.id).contains(inProject.id.uuidString))
        }
    }
}
