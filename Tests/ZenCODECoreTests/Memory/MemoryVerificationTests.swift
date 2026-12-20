//
//  MemoryVerificationTests.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 20/12/26.
//
//  `/memory verify [id]` (`MemoryVerification`): the sources of an entry in a
//  throwaway checkout, the links that are never followed out of it, the kind
//  given by explicit tags, the possible conflicts and the pairs to
//  consolidate. Every fixture is synthetic and every directory UUID-named.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryVerificationTests {
    /// The last change of every fixture entry; files are dated around it.
    private static let entryDate = Date(timeIntervalSince1970: 1_800_000_000)
    private static let before = entryDate.addingTimeInterval(-3_600)
    private static let after = entryDate.addingTimeInterval(3_600)

    // MARK: - Sources

    @Test
    func missingAndChangedSourcesAreReportedRelativeWithTheDateCompared() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.file("Sources/Changed.swift", modifiedAt: Self.after)
        try checkout.file("Sources/Kept.swift", modifiedAt: Self.before)
        try checkout.directory("Docs")
        let entry = Self.entry("""
        Summary: the cache rules of the store.
        State: see `Sources/Changed.swift`, Sources/Kept.swift:12 and Docs/.
        Gone: Sources/Gone.swift and \(checkout.root.path)/Sources/Absent.swift; again `\(checkout.root.path)/Sources/Changed.swift`.
        """)

        let verified = try #require(MemoryVerification.entry(
            id: entry.id,
            in: Self.graph([entry]),
            workspaceRoot: checkout.root
        ))

        let sources = verified.sources
        #expect(sources.status == .signals)
        #expect(sources.comparedWith == Self.entryDate)
        #expect(sources.missing == ["Sources/Gone.swift", "Sources/Absent.swift"])
        #expect(sources.changed.map(\.path) == ["Sources/Changed.swift"])
        let modifiedAt = try #require(sources.changed.first?.modifiedAt)
        #expect(abs(modifiedAt.timeIntervalSince(Self.after)) < 1)
        #expect(sources.unchanged == ["Sources/Kept.swift"])
        #expect(sources.otherItems == ["Docs"])
        #expect(sources.excluded.isEmpty)
        #expect(sources.uncheckedPathCount == 0)
        #expect(verified.lastModified == Self.entryDate)
    }

    @Test
    func noCitedPathAndUnchangedFilesGiveNoSignalOrNoCheckableSource() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.file("Sources/Kept.swift", modifiedAt: Self.before)
        let plain = Self.entry("Summary: recall keeps a budget of characters per turn.")
        let kept = Self.entry("Summary: the store rules live in `Sources/Kept.swift`.")
        let graph = Self.graph([plain, kept])

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root)

        #expect(MemoryVerification.entry(id: plain.id, in: graph, workspaceRoot: checkout.root)?
            .sources.status == .noCheckableSource)
        #expect(MemoryVerification.entry(id: kept.id, in: graph, workspaceRoot: checkout.root)?
            .sources.status == .noSignal)
        #expect(summary.entryCount == 2)
        #expect(summary.noCheckableSourceEntryCount == 1)
        #expect(summary.noSignalEntryCount == 1)
        #expect(summary.signalEntryCount == 0)
        #expect(summary.flaggedEntries.isEmpty)
    }

    @Test
    func noSymbolicLinkIsFollowedInsideOrOutOfTheWorkspace() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        // Outside the workspace, modified after the entry: never reported.
        let secret = try checkout.file("secret.md", in: checkout.outside, modifiedAt: Self.after)
        try checkout.file("dir/inner.md", in: checkout.outside, modifiedAt: Self.after)
        try checkout.file("Docs/real.md", modifiedAt: Self.after)
        try checkout.link("Docs/escape.md", to: secret.path)
        try checkout.link("Docs/up.md", to: "../../outside/secret.md")
        try checkout.link("Docs/gone.md", to: "/nonexistent-\(UUID().uuidString)/x.md")
        try checkout.link("Linked", to: checkout.outside.appendingPathComponent("dir").path)
        // A link that stays inside is not followed either.
        try checkout.link("Docs/alias.md", to: "real.md")
        let entry = Self.entry("""
        Summary: links in the docs.
        Docs/escape.md, Docs/up.md, Docs/gone.md, Linked/inner.md, Docs/alias.md and Docs/real.md.
        """)

        let sources = try #require(MemoryVerification.entry(
            id: entry.id,
            in: Self.graph([entry]),
            workspaceRoot: checkout.root
        )).sources

        #expect(sources.excluded == ["Docs/escape.md", "Docs/up.md", "Docs/gone.md", "Linked/inner.md", "Docs/alias.md"])
        #expect(sources.missing.isEmpty)
        #expect(sources.changed.map(\.path) == ["Docs/real.md"])
        #expect(sources.status == .signals)
    }

    @Test
    func aDirectoryThatCannotBeReadNeverMakesAPathMissing() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.file("Private/notes.md", modifiedAt: Self.after)
        let directory = checkout.root.appendingPathComponent("Private").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }
        let entry = Self.entry("Summary: private notes.\nSee Private/notes.md and Private/other.md.")

        let sources = try #require(MemoryVerification.entry(
            id: entry.id,
            in: Self.graph([entry]),
            workspaceRoot: checkout.root
        )).sources

        // A superuser (the Linux CI containers run as root) reads the directory
        // anyway, so it is looked up as any other; anyone else cannot read it,
        // and nothing under it is reported missing.
        if FileManager.default.isReadableFile(atPath: directory) {
            #expect(sources.changed.map(\.path) == ["Private/notes.md"])
            #expect(sources.missing == ["Private/other.md"])
            #expect(sources.excluded.isEmpty)
        } else {
            #expect(sources.missing.isEmpty)
            #expect(sources.excluded == ["Private/notes.md", "Private/other.md"])
        }
    }

    @Test
    func onlyExcludedPathsLeaveNoCheckableSource() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let secret = try checkout.file("secret.md", in: checkout.outside, modifiedAt: Self.after)
        try checkout.link("Docs/escape.md", to: secret.path)
        let entry = Self.entry("Summary: one link out.\nSee Docs/escape.md.")

        let sources = try #require(MemoryVerification.entry(
            id: entry.id,
            in: Self.graph([entry]),
            workspaceRoot: checkout.root
        )).sources

        #expect(sources.status == .noCheckableSource)
        #expect(sources.excluded == ["Docs/escape.md"])
    }

    @Test
    func traversalAndPathsOutsideTheWorkspaceAreNeverLookedUp() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.file("secret.md", in: checkout.outside, modifiedAt: Self.after)
        try checkout.directory("Sources")
        let entry = Self.entry("""
        Summary: paths that leave the checkout.
        ../outside/secret.md, Sources/../../outside/secret.md, \(checkout.outside.path)/secret.md and ~/secret.md.
        """)

        let sources = try #require(MemoryVerification.entry(
            id: entry.id,
            in: Self.graph([entry]),
            workspaceRoot: checkout.root
        )).sources

        #expect(sources.status == .noCheckableSource)
        #expect(sources.missing.isEmpty)
        #expect(sources.changed.isEmpty)
        #expect(sources.excluded.isEmpty)
    }

    @Test
    func aFileIsComparedByItsMetadataWithoutBeingRead() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let unreadable = try checkout.file("Sources/Locked.swift", modifiedAt: Self.after)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        let entry = Self.entry("Summary: locked source.\nSee Sources/Locked.swift.")

        let sources = try #require(MemoryVerification.entry(
            id: entry.id,
            in: Self.graph([entry]),
            workspaceRoot: checkout.root
        )).sources

        #expect(sources.changed.map(\.path) == ["Sources/Locked.swift"])
    }

    @Test
    func pathsBeyondTheLimitAreCountedAndNotLookedUp() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.directory("Sources")
        let entry = Self.entry("Summary: two missing sources.\nSources/First.swift and Sources/Second.swift.")

        let sources = try #require(MemoryVerification.entry(
            id: entry.id,
            in: Self.graph([entry]),
            workspaceRoot: checkout.root,
            limits: MemoryVerification.Limits(maximumPathsPerEntry: 1)
        )).sources

        #expect(sources.missing == ["Sources/First.swift"])
        #expect(sources.uncheckedPathCount == 1)
    }

    @Test
    func anExhaustedBudgetChecksNothingAndClaimsNothing() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.file("Sources/Changed.swift", modifiedAt: Self.after)
        let changed = Self.entry("Summary: changed source.\nSee Sources/Changed.swift.")
        let missing = Self.entry("Summary: missing source.\nSee Sources/Gone.swift.")
        let graph = Self.graph([changed, missing])
        let limits = MemoryVerification.Limits(fileSystemBudget: .zero)

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root, limits: limits)
        let detail = try #require(MemoryVerification.entry(
            id: changed.id,
            in: graph,
            workspaceRoot: checkout.root,
            limits: limits
        ))

        #expect(summary.entryCount == 2)
        #expect(summary.notCheckedEntryCount == 2)
        #expect(summary.signalEntryCount == 0)
        #expect(summary.missingSourceEntryCount == 0)
        #expect(summary.flaggedEntries.isEmpty)
        #expect(detail.sources.status == .notChecked)
        #expect(detail.sources.missing.isEmpty)
        #expect(detail.sources.changed.isEmpty)
        #expect(detail.sources.unchanged.isEmpty)
    }

    @Test
    func theSummaryListsFlaggedEntriesNewestFirstUpToItsLimit() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        try checkout.directory("Sources")
        let older = Self.entry("Summary: older.\nSources/A.swift", createdAt: Self.before)
        let newer = Self.entry("Summary: newer.\nSources/B.swift", createdAt: Self.after)
        let graph = Self.graph([older, newer])

        let summary = MemoryVerification.summary(
            of: graph,
            workspaceRoot: checkout.root,
            limits: MemoryVerification.Limits(maximumListedEntries: 1)
        )

        #expect(summary.signalEntryCount == 2)
        #expect(summary.missingSourceEntryCount == 2)
        #expect(summary.flaggedEntries.map(\.reference.id) == [Self.uuid(newer)])
    }

    // MARK: - Kind

    @Test(arguments: [
        (["decision"], MemoryVerification.Kind.decision),
        ([" Decisione "], .decision),
        (["observation"], .observation),
        (["OSSERVAZIONE", "cache"], .observation),
        (["decision", "observation"], .ordinary),
        (["decisions"], .ordinary),
        (["design-decision"], .ordinary),
        ([], .ordinary),
    ])
    func theKindComesFromExplicitTagsOnly(tags: [String], kind: MemoryVerification.Kind) {
        #expect(MemoryVerification.kind(ofTags: tags) == kind)
    }

    @Test
    func theSummaryCountsKindsWithoutGuessingFromTheContent() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let graph = Self.graph([
            Self.entry("Summary: use the shared registry.", tags: ["decision"]),
            Self.entry("Summary: recall took 40 ms on the fixture.", tags: ["osservazione"]),
            Self.entry("Decisione: usare il registro condiviso. We decided it."),
        ])

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root)

        #expect(summary.decisionCount == 1)
        #expect(summary.observationCount == 1)
        #expect(summary.entryCount == 3)
    }

    // MARK: - Possible conflicts

    @Test
    func oppositeValuesOfASignificantKeyOrPhraseArePossibleConflicts() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let newer = Self.entry("""
        Summary: the terminal slot.
        - `TerminalChat` opens a `.terminal` slot with `publishesState: false`.
        """, createdAt: Self.after)
        let older = Self.entry("""
        Summary: the slot of the terminal.
        - `TerminalChat`   opens a `.terminal` slot with `publishesState: TRUE`.
        """)
        let shortKeyNewer = Self.entry("Summary: dark theme default.\nui.dark=false", createdAt: Self.after)
        let shortKeyOlder = Self.entry("Summary: theme defaults.\nui.dark=true")
        let graph = Self.graph([newer, older, shortKeyNewer, shortKeyOlder])

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root)

        let slot = MemoryVerification.Pair(
            first: Self.reference(newer),
            second: Self.reference(older),
            reason: .oppositeValues(
                first: .init(number: 2, text: "`TerminalChat` opens a `.terminal` slot with `publishesState: false`."),
                second: .init(number: 2, text: "`TerminalChat` opens a `.terminal` slot with `publishesState: TRUE`.")
            )
        )
        let theme = MemoryVerification.Pair(
            first: Self.reference(shortKeyNewer),
            second: Self.reference(shortKeyOlder),
            reason: .oppositeValues(
                first: .init(number: 2, text: "ui.dark=false"),
                second: .init(number: 2, text: "ui.dark=true")
            )
        )
        #expect(summary.conflicts.count == 2)
        #expect(summary.conflicts.contains(slot))
        #expect(summary.conflicts.contains(theme))

        // The detail of the older entry names the newer one, itself first.
        let detail = try #require(MemoryVerification.entry(id: older.id, in: graph, workspaceRoot: checkout.root))
        #expect(detail.conflicts == [MemoryVerification.Pair(
            first: Self.reference(older),
            second: Self.reference(newer),
            reason: .oppositeValues(
                first: .init(number: 2, text: "`TerminalChat` opens a `.terminal` slot with `publishesState: TRUE`."),
                second: .init(number: 2, text: "`TerminalChat` opens a `.terminal` slot with `publishesState: false`.")
            )
        )])
    }

    @Test(arguments: [
        // A generic key with a short line.
        ("Enabled: true", "Enabled: false"),
        ("- Streaming: on", "- Streaming: off"),
        // Answers, not values.
        ("Is the recall cache warm after the first turn? yes", "Is the recall cache warm after the first turn? no"),
        // The same value.
        ("The flag `cache.enabled` stays true in tests.", "The flag `cache.enabled` stays true in tests."),
        // Different context.
        ("The flag `cache.enabled` is true in tests.", "The flag `cache.enabled` is false in production."),
        // Similar words are not opposite values.
        ("The recall cache is enabled for remote sessions.", "The recall cache is active for remote sessions."),
    ])
    func genericSameOrUnrelatedValuesAreNotConflicts(first: String, second: String) throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let graph = Self.graph([
            Self.entry("Summary: first note.\n\(first)"),
            Self.entry("Summary: second note.\n\(second)"),
        ])

        #expect(MemoryVerification.summary(of: graph, workspaceRoot: checkout.root).conflicts.isEmpty)
    }

    @Test
    func oppositeLinesOfOneEntryAreNotAConflict() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let graph = Self.graph([Self.entry("""
        Summary: the flag changed.
        - `cache.enabled` was true in the tests of the store.
        - `cache.enabled` was false in the tests of the store.
        """)])

        #expect(MemoryVerification.summary(of: graph, workspaceRoot: checkout.root).conflicts.isEmpty)
    }

    @Test
    func contradictsEdgesAreReportedBetweenVisibleActiveEntriesOnly() throws {
        let checkout = try Checkout()
        defer { checkout.remove() }
        let first = Self.entry("Summary: recall runs before each turn.", createdAt: Self.after)
        let second = Self.entry("Summary: recall runs after each turn.")
        var archived = Self.entry("Summary: recall never runs.")
        archived.active = false
        let graph = Self.graph(
            [first, second, archived],
            edges: [(second.id, first.id, .contradicts), (first.id, archived.id, .contradicts)]
        )

        let summary = MemoryVerification.summary(of: graph, workspaceRoot: checkout.root)
        let detail = try #require(MemoryVerification.entry(id: first.id, in: graph, workspaceRoot: checkout.root))

        #expect(summary.conflicts == [MemoryVerification.Pair(
            first: Self.reference(first),
            second: Self.reference(second),
            reason: .contradicts
        )])
        #expect(detail.conflicts == summary.conflicts)
        #expect(MemoryVerification.entry(id: archived.id, in: graph, workspaceRoot: checkout.root) == nil)
    }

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

    // MARK: - Fixtures

    private static func entry(
        _ content: String,
        tags: [String] = [],
        createdAt: Date = entryDate,
        author: String? = nil
    ) -> GraphEntry {
        GraphEntry(
            id: UUID().uuidString,
            category: .fact,
            content: content,
            tags: tags,
            createdAt: createdAt,
            author: author
        )
    }

    private static func graph(
        _ entries: [GraphEntry],
        edges: [(from: String, to: String, kind: EdgeKind)] = []
    ) -> MemoryGraph {
        var graph = MemoryGraph()
        for entry in entries {
            graph.addMemory(entry)
        }
        for edge in edges {
            graph.addEdge(from: edge.from, to: edge.to, kind: edge.kind)
        }
        return graph
    }

    private static func uuid(_ entry: GraphEntry) -> UUID {
        MemoryEntry(entry).id
    }

    private static func reference(_ entry: GraphEntry) -> MemoryVerification.Reference {
        let dto = MemoryEntry(entry)
        return MemoryVerification.Reference(id: dto.id, title: dto.title)
    }

    private static func fileNames(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private static func modificationDate(of url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }
}

/// A throwaway checkout, `workspace`, next to a directory outside it,
/// `outside`, both under one UUID-named temporary directory.
private struct Checkout {
    let base: URL
    let root: URL
    let outside: URL

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-verification-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("workspace", isDirectory: true)
        outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: base)
    }

    /// A synthetic file at `path` under `directory` (the checkout by default),
    /// modified at `date`.
    @discardableResult
    func file(_ path: String, in directory: URL? = nil, modifiedAt date: Date) throws -> URL {
        let url = (directory ?? root).appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("synthetic\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        return url
    }

    func directory(_ path: String) throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(path, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    /// A symbolic link at `path` in the checkout whose destination is the text
    /// `destination`.
    func link(_ path: String, to destination: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }
}
