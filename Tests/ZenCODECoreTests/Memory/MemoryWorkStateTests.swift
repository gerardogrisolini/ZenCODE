//
//  MemoryWorkStateTests.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The pure side of the Git-state note: the explicit markers, the date of the
//  last change of an entry, the cited paths that exist, and the commit chosen
//  from a log.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryWorkStateTests {
    // MARK: - Markers

    @Test(arguments: [
        "State: the change is non committato.",
        "Non committati i file di Sources.",
        "NON COMMITTATA",
        "le modifiche non committate",
        "Summary (NON committato): cache.",
        "**non committato**",
        "State: non ancora committato.",
        "Non ancora committati",
        "State: il lavoro non è committato.",
        "Il lavoro NON È ancora committato.",
        "Le modifiche non sono committate.",
        "non  \n committato",
        "State: not committed.",
        "Not yet committed",
        "the work is NOT   YET COMMITTED",
        "State: uncommitted changes in Sources.",
        "UNCOMMITTED",
        // `è` as `e` + combining grave accent.
        "non e\u{0300} committato",
    ])
    func explicitMarkersAreRecognized(_ text: String) {
        #expect(MemoryWorkState.describesUncommittedWork(text), "\(text)")
    }

    @Test(arguments: [
        "",
        "State: committato e pubblicato.",
        "All changes are committed.",
        "Committed as abc1234.",
        "State: the working tree has pending changes.",
        "Lavoro in corso, WIP.",
        "Modifiche in sospeso nella working tree.",
        "non ancora completato",
        "non ancora pushato",
        // Only the listed forms count: nothing between or beyond them.
        "non è stato committato",
        "non sono ancora committati",
        "has not been committed",
        "was never committed",
        "non committ",
        "uncommittedness",
        "anon committato",
        "reuncommitted",
        "non-committato",
    ])
    func nothingBeyondTheListedMarkersIsRecognized(_ text: String) {
        #expect(!MemoryWorkState.describesUncommittedWork(text), "\(text)")
    }

    // MARK: - Date of the last change

    private static func rome(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        let timeZone = try #require(TimeZone(identifier: "Europe/Rome"))
        return try #require(DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: timeZone,
            year: year, month: month, day: day, hour: hour, minute: minute
        ).date)
    }

    private static let bulletID = "6D2B0C7E-3F4A-4C55-9E1B-0A5D8C2F7B31"

    /// The shape `BulletMemoryContextFormatter` gives an entry: the id on the
    /// first line, the other lines indented.
    private static func bullet(_ lines: String...) -> String {
        let first = "- [id: \(bulletID)] \(lines.first ?? "")"
        return ([first] + lines.dropFirst().map { "  \($0)" }).joined(separator: "\n")
    }

    @Test
    func updatedLineIsTheLastChangeWhenThereIsOne() throws {
        let text = Self.bullet(
            "Timestamp: 2026-10-28 11:40 Europe/Rome",
            "Updated: 2026-11-02 09:15 Europe/Rome",
            "Summary: cache."
        )
        #expect(MemoryWorkState.lastModified(inBullet: text) == (try Self.rome(2026, 11, 2, 9, 15)))
    }

    @Test
    func timestampLineIsTheLastChangeOtherwise() throws {
        // On the first line, after the id of the bullet.
        let onFirstLine = Self.bullet("Timestamp: 2026-10-28 11:40 Europe/Rome", "Summary: cache.")
        #expect(MemoryWorkState.lastModified(inBullet: onFirstLine) == (try Self.rome(2026, 10, 28, 11, 40)))

        // On a later line, in the zone the entry names.
        let onLaterLine = Self.bullet("Summary: cache.", "Timestamp: 2026-10-28 11:40 America/New_York")
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let expected = try #require(DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: newYork,
            year: 2026, month: 10, day: 28, hour: 11, minute: 40
        ).date)
        #expect(MemoryWorkState.lastModified(inBullet: onLaterLine) == expected)
    }

    @Test
    func noReadableDateMeansNoDate() {
        let cases = [
            Self.bullet("Summary: cache.", "State: non committato."),
            // A date without a time, or free text, is not the journal's format.
            Self.bullet("Timestamp: 2026-10-28", "Summary: cache."),
            Self.bullet("Timestamp: yesterday", "Summary: cache."),
            Self.bullet("Timestamp:", "Summary: cache."),
            // An `Updated:` that cannot be read is not replaced by the older
            // `Timestamp:`: an earlier date would make the check looser.
            Self.bullet("Timestamp: 2026-10-28 11:40 Europe/Rome", "Updated: soon", "Summary: cache."),
        ]
        for text in cases {
            #expect(MemoryWorkState.lastModified(inBullet: text) == nil, "\(text)")
        }
    }

    @Test
    func entryDateIsTheLaterOfCreationAndUpdate() {
        let earlier = Date(timeIntervalSince1970: 1_790_000_000)
        let later = Date(timeIntervalSince1970: 1_791_000_000)
        #expect(MemoryWorkState.lastModified(of: MemoryEntry(content: "a", createdAt: earlier, updatedAt: later)) == later)
        #expect(MemoryWorkState.lastModified(of: MemoryEntry(content: "a", createdAt: later, updatedAt: earlier)) == later)
        #expect(MemoryWorkState.lastModified(of: MemoryEntry(content: "a", createdAt: earlier)) == earlier)
    }

    // MARK: - The commit chosen from a log

    private static let log = """
    c3c3c3c\t1793500000\t2026-11-02T09:00:00+01:00
    b2b2b2b\t1793300000\t2026-10-30T23:30:00-05:00
    a1a1a1a\t1793100000\t2026-10-28T09:00:00+01:00
    """

    @Test
    func theOldestCommitAfterTheLastChangeIsChosen() {
        let commit = MemoryWorkState.firstCommit(
            after: Date(timeIntervalSince1970: 1_793_200_000),
            inLog: Self.log
        )
        // The date is the committer's own: 23:30 at -05:00 is still the 30th.
        #expect(commit == MemoryWorkState.FollowingCommit(shortHash: "b2b2b2b", date: "2026-10-30"))
    }

    @Test
    func theComparisonIsStrict() {
        let atSecond = MemoryWorkState.firstCommit(
            after: Date(timeIntervalSince1970: 1_793_300_000),
            inLog: Self.log
        )
        #expect(atSecond?.shortHash == "c3c3c3c")
        let justBefore = MemoryWorkState.firstCommit(
            after: Date(timeIntervalSince1970: 1_793_299_999.5),
            inLog: Self.log
        )
        #expect(justBefore?.shortHash == "b2b2b2b")
        #expect(MemoryWorkState.firstCommit(after: Date(timeIntervalSince1970: 1_793_500_000), inLog: Self.log) == nil)
        #expect(MemoryWorkState.firstCommit(after: Date(timeIntervalSince1970: 1_800_000_000), inLog: Self.log) == nil)
    }

    @Test
    func linesThatAreNotCommitsAreIgnored() {
        let noisy = """
        gpg: Signature made Tue Nov  3 09:00:00 2026
        not-a-hash\t1793500000\t2026-11-02T09:00:00+01:00
        d4d4d4d\tsoon\t2026-11-02T09:00:00+01:00
        e5e5e5e\t1793500000\tnot a date
        f6f6f6f\t1793500000
        \t1793500000\t2026-11-02T09:00:00+01:00

        a1a1a1a\t1793100000\t2026-10-28T09:00:00+01:00
        """
        #expect(MemoryWorkState.firstCommit(after: Date(timeIntervalSince1970: 1_793_000_000), inLog: noisy)?.shortHash == "a1a1a1a")
        #expect(MemoryWorkState.firstCommit(after: Date(timeIntervalSince1970: 1_793_200_000), inLog: noisy) == nil)
        #expect(MemoryWorkState.firstCommit(after: Date(timeIntervalSince1970: 0), inLog: "") == nil)
    }

    @Test
    func ofTwoCommitsAtTheSameSecondTheOneListedLastIsChosen() {
        let log = """
        bbbbbbb\t1793300000\t2026-10-30T10:00:00+01:00
        aaaaaaa\t1793300000\t2026-10-30T10:00:00+01:00
        """
        #expect(MemoryWorkState.firstCommit(after: Date(timeIntervalSince1970: 1_793_000_000), inLog: log)?.shortHash == "aaaaaaa")
    }

    // MARK: - The note

    @Test
    func noteIsOneNeutralLineWithTheHashAndTheDate() {
        let note = MemoryWorkState.note(
            for: MemoryWorkState.FollowingCommit(shortHash: "bc854785f", date: "2026-10-28")
        )
        #expect(note == "Described as uncommitted, but its cited paths have no pending changes and were committed after this entry (first: `bc854785f`, 2026-10-28): its State and Next may be outdated; verify before relying on them.")
        #expect(!note.contains("\n"))
    }

    // MARK: - Cited paths that exist

    private static func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-work-state-paths-\(UUID().uuidString)", isDirectory: true)
        for directory in ["Sources/Sub", "Docs", ".github"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(directory),
                withIntermediateDirectories: true
            )
        }
        for file in [
            "Sources/A.swift", "Sources/Sub/B.swift", "Docs/architecture.md", "CHANGELOG.md",
            "Package.swift", "Package.resolved", ".github/ci.yml",
        ] {
            try Data().write(to: root.appendingPathComponent(file))
        }
        return root
    }

    @Test
    func existingPathsAreRelativeDeduplicatedAndInOrder() throws {
        let root = try Self.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = """
        See Sources/A.swift:12, `Sources/Sub/B.swift#L3-L9` and ./Docs/architecture.md; \
        \(root.path)/Sources/A.swift again, Sources/Sub/ and .github/ci.yml.
        """
        #expect(MemoryCitedPaths.existing(in: text, workspaceRoot: root) == [
            "Sources/A.swift", "Sources/Sub/B.swift", "Docs/architecture.md", "Sources/Sub", ".github/ci.yml",
        ])
    }

    @Test
    func existingPathsFollowTheConservativeReadingOfTheMissingOnes() throws {
        let root = try Self.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = """
        Sources/Gone.swift https://example.com/Sources/A.swift ~/Sources/A.swift ../Sources/A.swift \
        Sources/*.swift Sources/…/A.swift Sources/... Docs/builder.md@v6.1.1 feat/x IT/EN tests/29 \
        Package.swift/Package.resolved \(root.path) /tmp/elsewhere/Sources/A.swift -Sources/A.swift Sources/A.swift
        """
        // Only the one plain path that exists; the root itself is not a path
        // of the entry.
        #expect(MemoryCitedPaths.existing(in: text, workspaceRoot: root) == ["Sources/A.swift"])
        #expect(MemoryCitedPaths.existing(in: "no path here", workspaceRoot: root).isEmpty)
        #expect(MemoryCitedPaths.existing(in: "Sources/A.swift", workspaceRoot: root.appendingPathComponent("absent")).isEmpty)
    }

    @Test
    func missingPathsKeepTheirReading() throws {
        let root = try Self.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = """
        Sources/A.swift:12 Sources/Gone.swift#L12-L20 `Sources/Sub/Nope.swift`. Docs/architecture aggiornati, \
        Docs/CHANGELOG, Docs/missing.md; \(root.path)/Sources/Z.swift ./Sources/Q.swift Sources/Gone.swift \
        feat/x https://example.com/Sources/M.swift Package.swift/Package.resolved
        """
        #expect(MemoryCitedPaths.missing(in: text, workspaceRoot: root) == [
            "Sources/Gone.swift", "Sources/Sub/Nope.swift", "Docs/missing.md",
            "\(root.path)/Sources/Z.swift", "Sources/Q.swift",
        ])
        #expect(MemoryCitedPaths.note(forMissing: ["Sources/Gone.swift"]) == "Not found in the current checkout (verify before relying on this entry): `Sources/Gone.swift`.")
    }
}
