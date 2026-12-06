//
//  MemoryProjectReadTests.swift
//  ZenCODECoreTests
//
//  What an agent that works across projects reads with `project`: the memory
//  of a known project, with the entries of every author, through
//  `memory.read`, `memory.search`, and `memory.get`; how the project is
//  named, what the result says about it, and that a read without `project`
//  is what it always was.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryProjectReadTests {
    typealias Tools = MemoryProjectReadTools

    private static let headlinePrefix = "Memory of project "
    private static let headlineSuffix = "): read-only, entries of all authors."

    // MARK: - Every author

    @Test
    func theOrganizerReadsTheEntriesOfEveryAuthorOfAProjectAndTheOnesWithoutAuthor() async throws {
        try await MemoryProjectFixture.run { project in
            let developer = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let reviewer = try await project.write("Summary: the review checklist covers invoices.", author: "Reviewer")
            let tester = try await project.write("Summary: the smoke suite exercises refunds.", author: "tester")
            let legacy = try await project.write("Summary: the legacy importer is frozen.", author: nil)

            let output = try await Tools.run(
                "memory.read",
                ["project": .string(project.name), "limit": .number(20)],
                context: Tools.organizer()
            )

            let entries = Tools.entries(of: output)
            #expect(Set(entries.map(\.id)) == Set([developer, reviewer, tester, legacy].map(\.id.uuidString)))
            let legacyEntry = try #require(entries.first { $0.id == legacy.id.uuidString })
            #expect(legacyEntry.author == nil)
            #expect(Set(entries.compactMap(\.author)) == ["Developer", "Reviewer", "tester"])
            for content in ["billing pipeline", "review checklist", "smoke suite", "legacy importer"] {
                #expect(output.text.contains(content), "\(content)")
            }
            #expect(output.text.contains("Author: Reviewer"))
            // The entry without an author names none.
            let legacyBlock = try #require(
                output.text.components(separatedBy: "\n\n").first { $0.contains("legacy importer") }
            )
            #expect(!legacyBlock.contains("Author:"))
        }
    }

    @Test
    func searchFindsTheEntriesOfAnyAuthorOfTheProject() async throws {
        try await MemoryProjectFixture.run { project in
            let developer = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let reviewer = try await project.write("Summary: the invoices checklist needs two approvals.", author: "Reviewer")
            let legacy = try await project.write("Summary: the legacy importer reads invoices nightly.", author: nil)
            try await project.write("Summary: the onboarding guide lists the laptops.", author: "Planner")

            let canary = try await Tools.run(
                "memory.search",
                ["project": .string(project.name), "query": .string("canary")],
                context: Tools.organizer()
            )
            #expect(Tools.entries(of: canary).map(\.id) == [developer.id.uuidString])

            let invoices = try await Tools.run(
                "memory.search",
                ["project": .string(project.name), "query": .string("invoices")],
                context: Tools.organizer()
            )
            #expect(Set(Tools.entries(of: invoices).map(\.id)) == [reviewer.id.uuidString, legacy.id.uuidString])
            #expect(invoices.text.contains("Query: invoices"))
        }
    }

    @Test
    func getReturnsAnEntryOfAnyAuthorByIDAndRefusesAnUnknownOne() async throws {
        try await MemoryProjectFixture.run { project in
            let reviewer = try await project.write("Summary: the review checklist covers invoices.", author: "Reviewer")
            let legacy = try await project.write("Summary: the legacy importer is frozen.", author: nil)

            for entry in [reviewer, legacy] {
                let output = try await Tools.run(
                    "memory.get",
                    ["project": .string(project.name), "id": .string(entry.id.uuidString)],
                    context: Tools.organizer()
                )
                #expect(output.text.contains(entry.content))
                #expect(output.text.contains("ID: \(entry.id.uuidString)"))
                guard case let .object(fields)? = Tools.field("entry", of: output) else {
                    Issue.record("no entry in the raw result")
                    return
                }
                #expect(fields["id"]?.stringValue == entry.id.uuidString)
            }
            #expect(
                await Tools.failure(
                    "memory.get",
                    ["project": .string(project.name), "id": .string(UUID().uuidString)],
                    context: Tools.organizer()
                )?.hasPrefix("No memory entry was found for ") == true
            )
        }
    }

    @Test
    func archivedEntriesOfOtherAuthorsAreReadOnlyOnRequest() async throws {
        try await MemoryProjectFixture.run { project in
            let kept = try await project.write("Summary: the billing pipeline is current.", author: "Developer")
            let archived = try await project.write("Summary: the billing pipeline was manual.", author: "Reviewer", archived: true)

            let active = try await Tools.run(
                "memory.read",
                ["project": .string(project.name)],
                context: Tools.organizer()
            )
            #expect(Tools.entries(of: active).map(\.id) == [kept.id.uuidString])

            let all = try await Tools.run(
                "memory.read",
                ["project": .string(project.name), "includeArchived": .bool(true)],
                context: Tools.organizer()
            )
            #expect(Set(Tools.entries(of: all).map(\.id)) == [kept.id.uuidString, archived.id.uuidString])
            #expect(all.text.contains("Archived: true"))
        }
    }

    @Test
    func theTagFilterAndTheIndexDetailApplyToTheMemoryOfTheProject() async throws {
        try await MemoryProjectFixture.run { project in
            let tagged = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer", tags: ["release"])
            try await project.write("Summary: the review checklist covers invoices.", author: "Reviewer", tags: ["review"])

            let output = try await Tools.run(
                "memory.read",
                ["project": .string(project.name), "tags": .array([.string("release")]), "detail": .string("index")],
                context: Tools.organizer()
            )

            #expect(Tools.entries(of: output).map(\.id) == [tagged.id.uuidString])
            #expect(output.text.contains("Project memory index:"))
        }
    }

    // MARK: - What the result says

    @Test
    func theFirstLineNamesTheProjectAndSaysTheReadIsReadOnlyAndOfAllAuthors() async throws {
        try await MemoryProjectFixture.run { project in
            let entry = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let headline = "\(Self.headlinePrefix)\(project.name) (\(project.path)\(Self.headlineSuffix)"

            let read = try await Tools.run("memory.read", ["project": .string(project.name)], context: Tools.organizer())
            let search = try await Tools.run(
                "memory.search",
                ["project": .string(project.name), "query": .string("canary")],
                context: Tools.organizer()
            )
            let get = try await Tools.run(
                "memory.get",
                ["project": .string(project.name), "id": .string(entry.id.uuidString)],
                context: Tools.organizer()
            )

            for (label, output) in [("read", read), ("search", search), ("get", get)] {
                #expect(output.text.components(separatedBy: "\n").first == headline, "\(label)")
                guard case let .object(fields)? = Tools.field("project", of: output) else {
                    Issue.record("\(label): the raw result names no project")
                    continue
                }
                #expect(fields["name"]?.stringValue == project.name, "\(label)")
                #expect(fields["path"]?.stringValue == project.path, "\(label)")
                #expect(fields["readOnly"] == .bool(true), "\(label)")
            }
        }
    }

    @Test
    func theNextPageHintAsksForTheSameProjectAgain() async throws {
        try await MemoryProjectFixture.run { project in
            for index in 0..<3 {
                try await project.write("Summary: milestone number \(index) of the billing pipeline.", author: "Developer")
            }

            let output = try await Tools.run(
                "memory.read",
                ["project": .string(project.name), "limit": .number(2)],
                context: Tools.organizer()
            )

            #expect(Tools.field("hasMore", of: output) == .bool(true))
            #expect(output.text.contains(
                "More entries follow: call memory.read again with offset 2 and the same project \"\(project.name)\"."
            ))

            // Without `project` the hint is the historical one.
            let own = try await Tools.run("memory.read", ["limit": .number(1)], context: Tools.organizer())
            #expect(!own.text.contains("same project"))
        }
    }

    @Test
    func aReadWithoutProjectIsTheOneItAlwaysWasAndHasNoProjectInItsResult() async throws {
        try await MemoryProjectFixture.run { project in
            try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let mine = try await MemoryService().writeEntry(
                content: "Summary: the dentist appointment is on Monday.",
                target: .global,
                author: "Organizer"
            )

            let read = try await Tools.run("memory.read", [:], context: Tools.organizer())
            let search = try await Tools.run("memory.search", ["query": .string("dentist")], context: Tools.organizer())

            #expect(Tools.entries(of: read).map(\.id) == [mine.id.uuidString])
            #expect(Tools.entries(of: search).map(\.id) == [mine.id.uuidString])
            for output in [read, search] {
                #expect(Tools.field("project", of: output) == nil)
                #expect(!output.text.hasPrefix(Self.headlinePrefix))
                #expect(!output.text.contains("canary"))
            }
            // A `null` is how a client leaves an optional out.
            let withNull = try await Tools.run("memory.read", ["project": .null], context: Tools.organizer())
            #expect(Tools.entries(of: withNull).map(\.id) == [mine.id.uuidString])
            #expect(Tools.field("project", of: withNull) == nil)
        }
    }

    @Test
    func theMemoryOfTheProjectIsNotTheOneOfTheOrganizer() async throws {
        try await MemoryProjectFixture.run { project in
            let inProject = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let mine = try await MemoryService().writeEntry(
                content: "Summary: the dentist appointment is on Monday.",
                target: .global,
                author: "Organizer"
            )

            let read = try await Tools.run("memory.read", ["project": .string(project.name)], context: Tools.organizer())
            #expect(Tools.entries(of: read).map(\.id) == [inProject.id.uuidString])
            // An id of the journal is not an id of the project.
            #expect(
                await Tools.failure(
                    "memory.get",
                    ["project": .string(project.name), "id": .string(mine.id.uuidString)],
                    context: Tools.organizer()
                )?.hasPrefix("No memory entry was found for ") == true
            )
        }
    }

    // MARK: - How the project is named

    @Test
    func aProjectIsNamedByItsNameItsAbsolutePathOrItsNameInAnotherCase() async throws {
        try await MemoryProjectFixture.run { project in
            let entry = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")

            for reference in [project.name, project.path, "  \(project.name)  ", project.name.lowercased()] {
                let output = try await Tools.run(
                    "memory.read",
                    ["project": .string(reference)],
                    context: Tools.organizer()
                )
                #expect(Tools.entries(of: output).map(\.id) == [entry.id.uuidString], "\(reference)")
            }
        }
    }

    @Test
    func foldersThatShareANameShareOneGraphAndAreNotAnError() async throws {
        try await MemoryProjectFixture.run { project in
            let entry = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            // Another folder with the same name, registered as well.
            let twin = try project.environment.folder("elsewhere/\(project.name)")
            try KnownProjectRegistry.register(workingDirectory: twin, role: .developer)
            #expect(KnownProjects.matches(for: project.name).count == 2)

            for reference in [project.name, twin.standardizedFileURL.path, project.path] {
                let output = try await Tools.run(
                    "memory.read",
                    ["project": .string(reference)],
                    context: Tools.organizer()
                )
                #expect(Tools.entries(of: output).map(\.id) == [entry.id.uuidString], "\(reference)")
            }
        }
    }

    @Test
    func aProjectWithoutAGraphReadsAsEmpty() async throws {
        try await MemoryProjectFixture.run { project in
            let read = try await Tools.run("memory.read", ["project": .string(project.name)], context: Tools.organizer())
            let search = try await Tools.run(
                "memory.search",
                ["project": .string(project.name), "query": .string("canary")],
                context: Tools.organizer()
            )

            #expect(Tools.entries(of: read).isEmpty)
            #expect(Tools.entries(of: search).isEmpty)
            #expect(read.text.contains("No memory entries matched."))
            #expect(read.text.hasPrefix(Self.headlinePrefix))
            #expect(Tools.field("count", of: read) == .number(0))
            #expect(
                await Tools.failure(
                    "memory.get",
                    ["project": .string(project.name), "id": .string(UUID().uuidString)],
                    context: Tools.organizer()
                )?.hasPrefix("No memory entry was found for ") == true
            )
        }
    }
}
