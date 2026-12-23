//
//  MemoryWorkStateGitTests.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The Git-state note of memory entries against real throwaway repositories:
//  in the recalled block and in the full `memory.read`, `memory.search` and
//  `memory.get`.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryWorkStateGitTests {
    // MARK: - Recalled block

    private static let bulletID = "6D2B0C7E-3F4A-4C55-9E1B-0A5D8C2F7B31"
    /// 11:40 in Rome is 10:40 UTC: the entry was last changed at that moment.
    private static let entryStamp = "Timestamp: 2026-10-28 11:40 Europe/Rome"

    private static func bullet(_ lines: String..., id: String = bulletID) -> String {
        let first = "- [id: \(id)] \(lines.first ?? "")"
        return ([first] + lines.dropFirst().map { "  \($0)" }).joined(separator: "\n")
    }

    private static func block(_ bullets: String...) -> String {
        (["Relevant memory:"] + bullets).joined(separator: "\n")
    }

    /// The bullet of an entry that cites `Sources/Cache.swift` and says its
    /// work is not committed.
    private static func uncommittedBullet(
        stamp: String = entryStamp,
        id: String = bulletID
    ) -> String {
        bullet(
            stamp,
            "Summary: cache invalidation.",
            "State: Sources/Cache.swift changed, non committato.",
            "Next: commit it.",
            id: id
        )
    }

    private static func repositoryWithCache(
        firstCommitAt first: String = "2026-10-20T10:00:00+0100"
    ) async throws -> (MemoryWorkStateGitFixture, firstCommit: String) {
        let repository = try MemoryWorkStateGitFixture.temporary()
        try await repository.initialize()
        try repository.write("Sources/Cache.swift", "// first\n")
        let hash = try await repository.commitAll("Add the cache", at: first)
        return (repository, hash)
    }

    private static func note(hash: String, date: String) -> String {
        "  " + MemoryWorkState.note(for: .init(shortHash: hash, date: date))
    }

    @Test
    func theOldestCommitAfterTheEntryIsCitedWhenPathsAreClean() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        let first = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")
        try repository.write("Sources/Cache.swift", "// third\n")
        _ = try await repository.commitAll("Tune the cache", at: "2026-11-02T09:00:00+0100")

        let raw = Self.block(Self.uncommittedBullet())
        let annotated = await MemoryTurnCoordinator.annotatingWorkState(
            raw,
            graphTarget: .workspace(repository.directory)
        )

        #expect(annotated == raw + "\n" + Self.note(hash: first, date: "2026-10-29"))
        #expect(annotated.contains("(first: `\(first)`, 2026-10-29)"))
    }

    @Test
    func theNoteFollowsTheLastNonBlankLineOfTheBullet() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        let first = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")

        // A content ending in a newline leaves a blank continuation line, which
        // stays last; the next bullet and the heading are untouched.
        let other = Self.bullet("Summary: unrelated.", id: "0F5C1E9A-2B7D-4E83-8A46-D1C3B9E70F24")
        let raw = Self.block(Self.uncommittedBullet() + "\n  ", other)
        let annotated = await MemoryTurnCoordinator.annotatingWorkState(
            raw,
            graphTarget: .workspace(repository.directory)
        )

        let expected = Self.block(
            Self.uncommittedBullet() + "\n" + Self.note(hash: first, date: "2026-10-29") + "\n  ",
            other
        )
        #expect(annotated == expected)
    }

    @Test
    func updatedLineDecidesWhichCommitsAreAfterTheEntry() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        _ = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")
        try repository.write("Sources/Cache.swift", "// third\n")
        let second = try await repository.commitAll("Tune the cache", at: "2026-11-02T09:00:00+0100")

        // Written on the 28th, updated on the 30th: the commit of the 29th was
        // already there, so the first after the entry is the one of the 2nd.
        let bullet = Self.bullet(
            Self.entryStamp,
            "Updated: 2026-10-30 08:00 Europe/Rome",
            "State: Sources/Cache.swift changed, not yet committed."
        )
        let annotated = await MemoryTurnCoordinator.annotatingWorkState(
            Self.block(bullet),
            graphTarget: .workspace(repository.directory)
        )

        #expect(annotated == Self.block(bullet) + "\n" + Self.note(hash: second, date: "2026-11-02"))
    }

    @Test
    func aCommitAtTheVeryMomentOfTheEntryIsNotAfterIt() async throws {
        // 11:40 in Rome on 28 October 2026 is +01:00.
        let (repository, _) = try await Self.repositoryWithCache(firstCommitAt: "2026-10-28T11:40:00+0100")
        defer { repository.remove() }
        let raw = Self.block(Self.uncommittedBullet())
        let target = MemoryGraphTarget.workspace(repository.directory)

        #expect(await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: target) == raw)

        try repository.write("Sources/Cache.swift", "// second\n")
        let next = try await repository.commitAll("One second later", at: "2026-10-28T11:40:01+0100")
        #expect(
            await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: target)
                == raw + "\n" + Self.note(hash: next, date: "2026-10-28")
        )
    }

    @Test
    func noNoteWhenEveryCommitPredatesTheEntry() async throws {
        let (repository, _) = try await Self.repositoryWithCache(firstCommitAt: "2026-10-27T10:00:00+0100")
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        _ = try await repository.commitAll("Still before", at: "2026-10-28T09:00:00+0100")

        let raw = Self.block(Self.uncommittedBullet())
        #expect(
            await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: .workspace(repository.directory)) == raw
        )
    }

    @Test
    func noNoteWhileACitedPathHasPendingChanges() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        _ = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")
        let raw = Self.block(Self.uncommittedBullet())
        let target = MemoryGraphTarget.workspace(repository.directory)

        // The work may really be uncommitted: an edit of a tracked path ...
        try repository.write("Sources/Cache.swift", "// edited after the commit\n")
        #expect(await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: target) == raw)

        // ... and a new file, not yet added, the entry cites.
        try await repository.git(["checkout", "--", "Sources/Cache.swift"])
        try repository.write("Sources/Fresh.swift", "// new\n")
        let freshBullet = Self.bullet(
            Self.entryStamp,
            "State: Sources/Fresh.swift and Sources/Cache.swift not committed."
        )
        #expect(
            await MemoryTurnCoordinator.annotatingWorkState(Self.block(freshBullet), graphTarget: target)
                == Self.block(freshBullet)
        )
    }

    @Test
    func aPendingChangeOnAnotherPathDoesNotHideTheNote() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Other.txt", "other\n")
        try await repository.commitAll("Add another file", at: "2026-10-20T11:00:00+0100")
        try repository.write("Sources/Cache.swift", "// second\n")
        let first = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")
        try repository.write("Other.txt", "edited\n")

        let raw = Self.block(Self.uncommittedBullet())
        #expect(
            await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: .workspace(repository.directory))
                == raw + "\n" + Self.note(hash: first, date: "2026-10-29")
        )
    }

    @Test
    func noNoteOutsideAGitWorkTree() async throws {
        let directory = try MemoryWorkStateGitFixture.temporary()
        defer { directory.remove() }
        try directory.write("Sources/Cache.swift", "// first\n")

        let raw = Self.block(Self.uncommittedBullet())
        #expect(
            await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: .workspace(directory.directory)) == raw
        )
    }

    @Test
    func noNoteWhenTheRootCannotBeUsed() async {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-work-state-\(UUID().uuidString)", isDirectory: true)
        let raw = Self.block(Self.uncommittedBullet())
        #expect(await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: .workspace(missing)) == raw)
    }

    @Test
    func theGlobalGraphIsNeverAnnotated() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        _ = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")

        // Even a citation by absolute path of a checkout that has the commit.
        let raw = Self.block(
            Self.bullet(
                Self.entryStamp,
                "State: \(repository.directory.path)/Sources/Cache.swift not committed and Sources/Gone.swift."
            )
        )
        #expect(await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: .global) == raw)
        #expect(await MemoryTurnCoordinator.annotatingRecalledEntries(raw, graphTarget: .global) == raw)
    }

    @Test
    func theMissingPathsNoteComesBeforeTheGitStateNote() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        let first = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")

        let bullet = Self.bullet(
            Self.entryStamp,
            "State: Sources/Cache.swift changed, uncommitted; Sources/Removed.swift is gone.",
            "Next: commit."
        )
        let annotated = await MemoryTurnCoordinator.annotatingRecalledEntries(
            Self.block(bullet),
            graphTarget: .workspace(repository.directory)
        )

        let missingNote = "  " + (MemoryCitedPaths.note(forMissing: ["Sources/Removed.swift"]) ?? "")
        #expect(annotated == Self.block(bullet) + "\n" + missingNote + "\n" + Self.note(hash: first, date: "2026-10-29"))
        let lines = annotated.components(separatedBy: "\n")
        let missingIndex = try #require(lines.firstIndex { $0.contains("Not found in the current checkout") })
        let stateIndex = try #require(lines.firstIndex { $0.contains("Described as uncommitted") })
        #expect(stateIndex == missingIndex + 1)
        #expect(stateIndex == lines.count - 1)
    }

    @Test
    func onlyTheBulletsThatQualifyAreAnnotated() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        let first = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")

        let noMarker = Self.bullet(
            Self.entryStamp, "State: Sources/Cache.swift changed, working tree dirty, WIP.",
            id: "11111111-1111-4111-8111-111111111111"
        )
        let noDate = Self.bullet(
            "Summary: no date.", "State: Sources/Cache.swift non committato.",
            id: "22222222-2222-4222-8222-222222222222"
        )
        let noPath = Self.bullet(
            Self.entryStamp, "State: the cache change is not committed.",
            id: "33333333-3333-4333-8333-333333333333"
        )
        let missingOnly = Self.bullet(
            Self.entryStamp, "State: Sources/Gone.swift uncommitted.",
            id: "44444444-4444-4444-8444-444444444444"
        )
        let qualifying = Self.uncommittedBullet(id: "55555555-5555-4555-8555-555555555555")
        let raw = Self.block(noMarker, noDate, noPath, missingOnly, qualifying)

        let annotated = await MemoryTurnCoordinator.annotatingWorkState(
            raw,
            graphTarget: .workspace(repository.directory)
        )

        #expect(annotated == raw + "\n" + Self.note(hash: first, date: "2026-10-29"))
        #expect(annotated.components(separatedBy: "Described as uncommitted").count == 2)
    }

    @Test
    func theBudgetBoundsTheChecks() async throws {
        let (repository, _) = try await Self.repositoryWithCache()
        defer { repository.remove() }
        try repository.write("Sources/Cache.swift", "// second\n")
        let first = try await repository.commitAll("Invalidate the cache", at: "2026-10-29T10:00:00+0100")
        let raw = Self.block(
            Self.uncommittedBullet(id: "11111111-1111-4111-8111-111111111111"),
            Self.uncommittedBullet(id: "22222222-2222-4222-8222-222222222222")
        )
        let target = MemoryGraphTarget.workspace(repository.directory)

        // No time left: no Git command starts and the block is returned as it
        // was.
        #expect(await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: target, budget: .zero) == raw)

        let annotated = await MemoryTurnCoordinator.annotatingWorkState(raw, graphTarget: target)
        #expect(annotated.components(separatedBy: Self.note(hash: first, date: "2026-10-29")).count == 3)
        #expect(MemoryWorkState.recallBudget <= .seconds(2))
    }

    @Test
    func atMostTwentyPathsAreHandedToGit() async throws {
        let repository = try MemoryWorkStateGitFixture.temporary()
        defer { repository.remove() }
        try await repository.initialize()
        let names = (1...21).map { String(format: "Sources/F%02d.swift", $0) }
        for name in names.prefix(20) {
            try repository.write(name, "// \(name)\n")
        }
        try await repository.commitAll("Add twenty files", at: "2026-10-20T10:00:00+0100")
        // Only the twenty-first path has a commit after the entry.
        try repository.write(names[20], "// last\n")
        let last = try await repository.commitAll("Add the last file", at: "2026-10-29T10:00:00+0100")
        let target = MemoryGraphTarget.workspace(repository.directory)

        let citingAll = Self.bullet(Self.entryStamp, "State: \(names.joined(separator: " ")) non committati.")
        #expect(
            await MemoryTurnCoordinator.annotatingWorkState(Self.block(citingAll), graphTarget: target)
                == Self.block(citingAll)
        )

        let citingTheLastOnly = Self.bullet(Self.entryStamp, "State: \(names[20]) non committato.")
        #expect(
            await MemoryTurnCoordinator.annotatingWorkState(Self.block(citingTheLastOnly), graphTarget: target)
                == Self.block(citingTheLastOnly) + "\n" + Self.note(hash: last, date: "2026-10-29")
        )
    }
}
