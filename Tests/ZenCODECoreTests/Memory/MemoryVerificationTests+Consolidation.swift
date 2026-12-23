//
//  MemoryVerificationTests+Consolidation.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 20/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension MemoryVerificationTests {
    // MARK: - Consolidation

    @Test
    func sameSignificantTitlesAndSupersedesEdgesAreProposed() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let newest = Self.entry("Summary: Release flow of the app.", createdAt: Self.after)
        let middle = Self.entry("Summary: release flow, of the APP")
        let oldest = Self.entry("Summary: Release flow of the app!", createdAt: Self.before)
        let shortNewer = Self.entry("Summary: Cache.", createdAt: Self.after)
        let shortOlder = Self.entry("Summary: cache")
        let superseding = Self.entry("Summary: the registry keeps one store per graph URL.", createdAt: Self.after)
        let superseded = Self.entry("Summary: every tool opens its own memory engine.")
        let graph = Self.graph(
            [newest, middle, oldest, shortNewer, shortOlder, superseding, superseded],
            edges: [(superseding.id, superseded.id, .supersedes)]
        )

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root)

        #expect(summary.consolidation.count == 3)
        #expect(summary.consolidation.contains(.init(
            first: Self.reference(superseding),
            second: Self.reference(superseded),
            reason: .supersedes(superseding: Self.uuid(superseding))
        )))
        #expect(summary.consolidation.contains(.init(first: Self.reference(newest), second: Self.reference(middle), reason: .sameTitle)))
        #expect(summary.consolidation.contains(.init(first: Self.reference(newest), second: Self.reference(oldest), reason: .sameTitle)))

        // The superseded entry's detail names the edge with its direction.
        let detail = try #require(MemoryVerification.entry(id: superseded.id, in: graph, workspaceRoot: checkout.root))
        #expect(detail.consolidation == [.init(
            first: Self.reference(superseded),
            second: Self.reference(superseding),
            reason: .supersedes(superseding: Self.uuid(superseding))
        )])
    }

    @Test
    func aPairInPossibleConflictIsNotProposedForConsolidation() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let newer = Self.entry("Summary: Streaming of tool calls.\nStreaming of tool calls is enabled for remote providers.", createdAt: Self.after)
        let older = Self.entry("Summary: streaming of tool calls\nStreaming of tool calls is disabled for remote providers.")
        let graph = Self.graph([newer, older])

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root)
        let detail = try #require(MemoryVerification.entry(id: newer.id, in: graph, workspaceRoot: checkout.root))

        #expect(summary.conflicts.count == 1)
        #expect(summary.consolidation.isEmpty)
        #expect(detail.conflicts.count == 1)
        #expect(detail.consolidation.isEmpty)
    }

    @Test
    func entriesWithOppositeValuesAreNotProposedEvenWhenTheirPairIsNotListed() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let line = "- `cache.enabled` stays %@ in the store tests."
        let first = Self.entry("Summary: alpha note one.\n" + line.replacingOccurrences(of: "%@", with: "true"), createdAt: Self.after)
        let second = Self.entry("Summary: shared flag notes here.\n" + line.replacingOccurrences(of: "%@", with: "true"),
                                createdAt: Self.entryDate.addingTimeInterval(2))
        let third = Self.entry("Summary: gamma note three.\n" + line.replacingOccurrences(of: "%@", with: "false"),
                               createdAt: Self.entryDate.addingTimeInterval(1))
        let fourth = Self.entry("Summary: shared flag notes here.\n" + line.replacingOccurrences(of: "%@", with: "false"))

        let summary = MemoryVerification.summary(
            of: Self.graph([first, second, third, fourth]),
            workspaceRoot: checkout.root
        )

        // Each holder is listed with one partner of the other value...
        #expect(Set(summary.conflicts.map { [$0.first.id, $0.second.id] }) == [
            [Self.uuid(first), Self.uuid(third)],
            [Self.uuid(second), Self.uuid(third)],
            [Self.uuid(first), Self.uuid(fourth)],
        ])
        // ...and the same title does not propose the pair left unlisted.
        #expect(summary.consolidation.isEmpty)
    }

    @Test
    func theDetailAddsTheLexicalRuleOfMemoryWrite() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let subject = Self.entry("""
        Summary: recall budget per turn.
        The recall budget keeps twelve thousand characters for every turn of the agent loop.
        """, createdAt: Self.after)
        let overlapping = Self.entry("""
        Summary: measured budget.
        Twelve thousand characters remain the recall budget for every turn of the agent loop, measured again.
        """)
        let unrelated = Self.entry("Summary: Telegram routing.\nOne bot token is owned by a single process at a time.")
        let graph = Self.graph([subject, overlapping, unrelated])

        let detail = try #require(MemoryVerification.entry(id: subject.id, in: graph, workspaceRoot: checkout.root))

        #expect(detail.consolidation.count == 1)
        let pair = try #require(detail.consolidation.first)
        #expect(pair.first == Self.reference(subject))
        #expect(pair.second == Self.reference(overlapping))
        guard case .lexicalOverlap(let share) = pair.reason else {
            Issue.record("Expected the lexical rule, got \(pair.reason)")
            return
        }
        #expect(share >= Double(MemoryGraphStore.similarityThreshold))
        // The summary keeps to explicit evidence: no BM25 over the graph.
        #expect(MemoryVerification.summary(of: graph, workspaceRoot: checkout.root).consolidation.isEmpty)
    }

    @Test
    func pairsNeverReachAnEntryOutsideTheScope() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let own = Self.entry("Summary: Release flow of the app.\nThe flag `cache.enabled` is true in tests.", author: "Developer")
        let foreign = Self.entry("Summary: Release flow of the app.\nThe flag `cache.enabled` is false in tests.", author: "Builder")
        let target = MemoryGraphTarget.workspace(checkout.root)
        let graph = Self.graph(
            [own, foreign],
            edges: [(own.id, foreign.id, .contradicts), (foreign.id, own.id, .supersedes)]
        ).restricted(to: MemoryAuthorScope(profileName: "Developer", graphTarget: target))

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root)
        let detail = try #require(MemoryVerification.entry(id: own.id, in: graph, workspaceRoot: checkout.root))

        #expect(summary.entryCount == 1)
        #expect(summary.conflicts.isEmpty)
        #expect(summary.consolidation.isEmpty)
        #expect(detail.conflicts.isEmpty)
        #expect(detail.consolidation.isEmpty)
        #expect(MemoryVerification.entry(id: foreign.id, in: graph, workspaceRoot: checkout.root) == nil)
    }

    @Test
    func listsOfPairsAreBoundedAndTheRestCounted() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let entries = (0..<4).map { index in
            Self.entry("Summary: Release flow of the app.", createdAt: Self.entryDate.addingTimeInterval(Double(index)))
        }

        let summary = MemoryVerification.summary(
            of: Self.graph(entries),
            workspaceRoot: checkout.root,
            limits: MemoryVerification.Limits(maximumPairs: 2)
        )

        #expect(summary.consolidation.count == 2)
        #expect(summary.omittedConsolidationCount == 1)
    }

    // MARK: - Service

    @Test
    func theGlobalGraphIsNeitherVerifiedNorOpened() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let summary = try await service.verifyEntries(target: .global, author: "Assistant")
            let detail = try await service.verifyEntry(id: UUID().uuidString, target: .global, author: "Assistant")

            #expect(summary == .globalGraphNotVerified)
            #expect(detail == .globalGraphNotVerified)
            #expect(!FileManager.default.fileExists(atPath: MemoryGraphLocation.graphURL(for: .global).path))
            await #expect(throws: MemoryServiceError.self) {
                try await service.verifyEntries(target: nil)
            }
        }
    }

    @Test
    func idsOutsideTheVisibleActiveEntriesAreAllNotFound() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            let own = try await service.writeEntry(
                content: "Summary: Release flow of the app.\nThe flag `cache.enabled` is true in tests.",
                target: target
            )
            let archived = try await service.writeEntry(content: "Summary: an archived note.", target: target)
            try await service.setArchived(true, id: archived.id.uuidString, target: target)
            let foreign = try await service.writeEntry(
                content: "Summary: Release flow of the app.\nThe flag `cache.enabled` is false in tests.",
                target: target,
                author: "Builder"
            )

            for id in [UUID(), archived.id, foreign.id] {
                #expect(try await service.verifyEntry(id: id.uuidString, target: target) == .notFound)
            }
            guard case .entry(let detail) = try await service.verifyEntry(id: own.id.uuidString, target: target) else {
                Issue.record("The own entry should be verified")
                return
            }
            #expect(detail.conflicts.isEmpty)
            #expect(detail.consolidation.isEmpty)
            guard case .summary(let summary) = try await service.verifyEntries(target: target) else {
                Issue.record("A workspace graph should be summarized")
                return
            }
            #expect(summary.entryCount == 1)
            #expect(summary.conflicts.isEmpty)
            #expect(summary.consolidation.isEmpty)
            // The other profile sees its own entry.
            guard case .entry(let foreignDetail) = try await service.verifyEntry(
                id: foreign.id.uuidString,
                target: target,
                author: "Builder"
            ) else {
                Issue.record("Builder should see its own entry")
                return
            }
            #expect(foreignDetail.reference.id == foreign.id)
            await #expect(throws: MemoryServiceError.self) {
                try await service.verifyEntry(id: "not-an-id", target: target)
            }
        }
    }

    @Test
    func verificationWritesNothing() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            let graphURL = workspace.graphURL()

            // A cold workspace: nothing to verify and no graph created.
            guard case .summary(let empty) = try await service.verifyEntries(target: target) else {
                Issue.record("A workspace graph should be summarized")
                return
            }
            #expect(empty.entryCount == 0)
            #expect(!FileManager.default.fileExists(atPath: graphURL.deletingLastPathComponent().path))

            let entry = try await service.writeEntry(
                content: "Summary: the store rules.\nSee Sources/Missing.swift.",
                target: target
            )
            let directory = graphURL.deletingLastPathComponent()
            let filesBefore = try Self.fileNames(in: directory)
            let bytesBefore = try Data(contentsOf: graphURL)
            let dateBefore = try Self.modificationDate(of: graphURL)
            let accessBefore = try await service.entry(id: entry.id.uuidString, target: target)?.accessCount

            _ = try await service.verifyEntries(target: target)
            _ = try await service.verifyEntry(id: entry.id.uuidString, target: target)

            #expect(try Self.fileNames(in: directory) == filesBefore)
            #expect(try Data(contentsOf: graphURL) == bytesBefore)
            #expect(try Self.modificationDate(of: graphURL) == dateBefore)
            #expect(try await service.entry(id: entry.id.uuidString, target: target)?.accessCount == accessBefore)
            #expect(try Self.fileNames(in: workspace.workspaceURL).isEmpty)
        }
    }
}
