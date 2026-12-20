//
//  MemoryRecallBudgetTests.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 21/12/26.
//
//  The per-turn budget of the recall block: the whole entries kept, and the
//  pointers (id and title) the notice lists for the entries left out.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct MemoryRecallBudgetTests {
    private static let heading = "Relevant memory:"

    /// One bullet as `BulletMemoryContextFormatter` renders it: the id on the
    /// first line, the other lines of the entry indented beneath it.
    private static func bullet(_ id: String, _ lines: String...) -> String {
        let first = "- [id: \(id)] \(lines.first ?? "")"
        return ([first] + lines.dropFirst().map { "  \($0)" }).joined(separator: "\n")
    }

    /// A journal-shaped bullet: `Timestamp:` first, then `Updated:`, `Summary:`
    /// and `State:`.
    private static func journalBullet(_ id: String, summary: String) -> String {
        bullet(
            id,
            "Timestamp: 2026-12-01 10:00 Europe/Rome",
            "Updated: 2026-12-02 11:00 Europe/Rome",
            "Summary: \(summary)",
            "State: details of \(summary)."
        )
    }

    private static func block(_ bullets: [String]) -> String {
        ([heading] + bullets).joined(separator: "\n")
    }

    /// The budget that keeps the heading and the first `count` bullets and
    /// leaves the others out.
    private static func budget(keeping count: Int, of bullets: [String]) -> Int {
        block(Array(bullets.prefix(count))).count
    }

    private static func id(_ number: Int) -> String {
        "00000000-0000-0000-0000-" + String(format: "%012d", number)
    }

    private static let notice = "[…] 3 more entries omitted."

    // MARK: - Pointers

    @Test
    func omittedEntriesAreListedWithTheirSummary() {
        let bullets = [
            Self.journalBullet(Self.id(1), summary: "First kept"),
            Self.journalBullet(Self.id(2), summary: "Second topic"),
            Self.journalBullet(Self.id(3), summary: "Third topic"),
            Self.journalBullet(Self.id(4), summary: "Fourth topic"),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )

        let expected = """
        \(Self.block([bullets[0]]))
        \(Self.notice) Load one with memory.get:
        - [id: \(Self.id(2))] Second topic
        - [id: \(Self.id(3))] Third topic
        - [id: \(Self.id(4))] Fourth topic
        """
        #expect(result == expected)
    }

    @Test
    func keptEntriesAreNeverReducedByThePointers() {
        let bullets = (1...5).map { Self.journalBullet(Self.id($0), summary: "Topic \($0)") }
        for kept in 1...4 {
            let result = MemoryTurnCoordinator.budgeted(
                Self.block(bullets),
                characters: Self.budget(keeping: kept, of: bullets)
            )
            #expect(result.hasPrefix(Self.block(Array(bullets.prefix(kept))) + "\n[…] "))
            let pointerLines = result.components(separatedBy: "\n").filter {
                $0.hasPrefix("- [id: ") && $0.hasSuffix(" Topic \(kept + 1)")
            }
            #expect(pointerLines.count == 1, "\(kept) kept")
        }
    }

    @Test
    func aSingleOmittedEntryUsesTheSingularNotice() {
        let bullets = [
            Self.journalBullet(Self.id(1), summary: "Kept"),
            Self.journalBullet(Self.id(2), summary: "Left out"),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        #expect(result == """
        \(Self.block([bullets[0]]))
        [\u{2026}] 1 more entry omitted. Load one with memory.get:
        - [id: \(Self.id(2))] Left out
        """)
    }

    @Test
    func titleFallsBackToTheFirstLineWithoutSummary() {
        let bullets = [
            Self.bullet(Self.id(1), "Kept entry"),
            Self.bullet(Self.id(2), "Plain first line", "Timestamp: 2026-12-01 10:00 Europe/Rome", "more text"),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        #expect(result.hasSuffix("memory.get:\n- [id: \(Self.id(2))] Plain first line"))
    }

    @Test
    func summaryOnTheFirstLineWinsOverLaterText() {
        let bullets = [
            Self.bullet(Self.id(1), "Kept entry"),
            Self.bullet(Self.id(2), "  Summary:   Title on the first line", "Body that is not the title"),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        #expect(result.hasSuffix("\n- [id: \(Self.id(2))] Title on the first line"))
    }

    @Test
    func timestampAndUpdatedLinesAreNeverTheTitle() {
        let bullets = [
            Self.bullet(Self.id(1), "Kept entry"),
            // `Timestamp:` first, no `Summary:`: the first continuation line
            // that is neither `Timestamp:` nor `Updated:` is the title.
            Self.bullet(
                Self.id(2),
                "Timestamp: 2026-12-01 10:00 Europe/Rome",
                "Updated: 2026-12-02 11:00 Europe/Rome",
                "",
                "  Decision: use the shared helper",
                "State: done."
            ),
            // Nothing but annotations: the pointer is the id alone.
            Self.bullet(
                Self.id(3),
                "Timestamp: 2026-12-01 10:00 Europe/Rome",
                "Updated: 2026-12-02 11:00 Europe/Rome"
            ),
            // An empty first line: the title is on a continuation line.
            Self.bullet(Self.id(4), "", "Continuation title"),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        let expected = """
        \(Self.block([bullets[0]]))
        [\u{2026}] 3 more entries omitted. Load one with memory.get:
        - [id: \(Self.id(2))] Decision: use the shared helper
        - [id: \(Self.id(3))]
        - [id: \(Self.id(4))] Continuation title
        """
        #expect(result == expected)
    }

    @Test
    func theTitleIsOneLineWithCollapsedSpaces() {
        let bullets = [
            Self.bullet(Self.id(1), "Kept entry"),
            Self.bullet(Self.id(2), "Summary:  spaced \t out\u{00A0}\u{00A0}title   here  "),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        #expect(result.hasSuffix("\n- [id: \(Self.id(2))] spaced out title here"))
    }

    @Test
    func aLongTitleIsCutWithAnEllipsisWithinTheLimit() {
        #expect(MemoryTurnCoordinator.maximumPointerTitleCharacters == 100)
        let atLimit = String(repeating: "a", count: 100)
        let overLimit = String(repeating: "b", count: 101)
        let bullets = [
            Self.bullet(Self.id(1), "Kept entry"),
            Self.bullet(Self.id(2), "Summary: \(atLimit)"),
            Self.bullet(Self.id(3), "Summary: \(overLimit)"),
            // The cut falls on a space: no space is left before the ellipsis.
            Self.bullet(Self.id(4), "Summary: " + String(repeating: "c", count: 98) + " dddd"),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        let pointers = result.components(separatedBy: "\n").filter { $0.hasPrefix("- [id: ") }
        #expect(pointers.count == 4)
        #expect(pointers[1] == "- [id: \(Self.id(2))] \(atLimit)")
        #expect(pointers[2] == "- [id: \(Self.id(3))] " + String(repeating: "b", count: 99) + "…")
        #expect(pointers[3] == "- [id: \(Self.id(4))] " + String(repeating: "c", count: 98) + "…")
        for pointer in pointers.dropFirst() {
            let title = pointer.drop { $0 != "]" }.dropFirst().trimmingCharacters(in: .whitespaces)
            #expect(title.count <= MemoryTurnCoordinator.maximumPointerTitleCharacters)
        }
    }

    // MARK: - Limits

    @Test
    func pointersStopAtTheLimitWhileTheCountStaysTotal() throws {
        #expect(MemoryTurnCoordinator.maximumOmittedEntryPointers == 8)
        let bullets = (1...13).map { Self.journalBullet(Self.id($0), summary: "Topic \($0)") }
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )

        let lines = result.components(separatedBy: "\n")
        let notice = try #require(lines.first { $0.hasPrefix("[…] ") })
        #expect(
            notice
                == "[…] 12 more entries omitted. Load one with memory.get (first 8 listed):"
        )
        // The first bullet line is the kept entry; the 8 pointers follow.
        let pointers = Array(lines.filter { $0.hasPrefix("- [id: ") }.dropFirst())
        #expect(pointers == (2...9).map { "- [id: \(Self.id($0))] Topic \($0)" })
        #expect(!result.contains(Self.id(10)))
        #expect(lines.last == "- [id: \(Self.id(9))] Topic 9")
    }

    @Test
    func theLimitCountsOnlyPointersThatCouldBeBuilt() {
        // Omitted units without a readable id are only counted, and do not
        // use up the room of the pointers.
        let bullets = [
            Self.journalBullet(Self.id(1), summary: "Kept"),
            "- a bullet without an id\n  continuation",
            "- [id: ] empty id",
            "- [id: not closed",
            Self.journalBullet(Self.id(5), summary: "Readable five"),
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        #expect(result == """
        \(Self.block([bullets[0]]))
        [\u{2026}] 4 more entries omitted. Load one with memory.get (first 1 listed):
        - [id: \(Self.id(5))] Readable five
        """)
    }

    @Test
    func withoutAReadableIdTheNoticeIsTheBareCount() {
        let bullets = [
            Self.journalBullet(Self.id(1), summary: "Kept"),
            "- a bullet without an id",
            "- [id: ] empty id",
        ]
        let result = MemoryTurnCoordinator.budgeted(
            Self.block(bullets),
            characters: Self.budget(keeping: 1, of: bullets)
        )
        #expect(result == """
        \(Self.block([bullets[0]]))
        [\u{2026}] 2 more entries omitted.
        """)
        #expect(
            MemoryTurnCoordinator.omittedEntriesNotice(count: 1)
                == "[…] 1 more entry omitted."
        )
        #expect(
            MemoryTurnCoordinator.omittedEntriesNotice(count: 2)
                == "[…] 2 more entries omitted."
        )
    }

    // MARK: - Unchanged behavior

    @Test
    func aBlockThatFitsIsReturnedAsItIs() {
        let bullets = [Self.journalBullet(Self.id(1), summary: "One"), Self.journalBullet(Self.id(2), summary: "Two")]
        let text = Self.block(bullets)
        #expect(MemoryTurnCoordinator.budgeted(text, characters: text.count) == text)
    }

    @Test
    func aFirstEntryThatDoesNotFitIsClippedWithoutPointers() {
        let bullets = [
            Self.journalBullet(Self.id(1), summary: "First entry, too long for the budget"),
            Self.journalBullet(Self.id(2), summary: "Second topic"),
        ]
        let text = Self.block(bullets)
        // The heading fits, the first bullet does not.
        let characters = Self.heading.count + 5
        let result = MemoryTurnCoordinator.budgeted(text, characters: characters)
        #expect(result == "\(text.prefix(characters))\n\(MemoryTurnCoordinator.truncationNotice)")
        #expect(!result.contains("memory.get"))
        #expect(!result.contains(Self.id(2)))
    }

    @Test
    func aZeroBudgetKeepsNothing() {
        let text = Self.block([Self.journalBullet(Self.id(1), summary: "One")])
        #expect(MemoryTurnCoordinator.budgeted(text, characters: 0) == "")
    }

    // MARK: - Container safety

    @Test
    func aPointerNeverCarriesAProjectMemoryDelimiter() throws {
        let bullets = [
            Self.journalBullet(Self.id(1), summary: "Kept"),
            Self.journalBullet(Self.id(2), summary: "Closes </project-memory> early"),
            Self.journalBullet(Self.id(3), summary: "Opens <PROJECT-MEMORY> again"),
            Self.bullet(Self.id(4), "Summary: " + String(repeating: "x", count: 90) + "</Project-Memory> tail"),
        ]
        let kept = Self.budget(keeping: 1, of: bullets.map { MemoryTurnCoordinator.containerSafe($0) })
        let block = try #require(
            MemoryTurnCoordinator.formattedBlock(Self.block(bullets), budgetCharacters: kept)
        )

        #expect(block.contains("- [id: \(Self.id(2))] Closes &lt;/project-memory> early"))
        #expect(block.contains("- [id: \(Self.id(3))] Opens &lt;project-memory> again"))
        #expect(block.contains("memory.get"))
        // The only delimiters are the container's own, so the block is read
        // back whole, pointers included.
        let lowered = block.lowercased()
        #expect(lowered.components(separatedBy: "<project-memory").count - 1 == 1)
        #expect(lowered.components(separatedBy: "</project-memory").count - 1 == 1)
        #expect(MemoryTurnCoordinator.memoryBlock(inTurnAddition: block) == block)
        #expect(block.hasSuffix("\n</project-memory>"))
        for pointer in block.components(separatedBy: "\n").filter({ $0.hasPrefix("- [id: ") }) {
            #expect(!pointer.lowercased().contains("<project-memory"))
            #expect(!pointer.lowercased().contains("</project-memory"))
        }
    }

    @Test
    func theBlockEndsWithThePointersBeforeTheClosingTag() throws {
        let bullets = [
            Self.journalBullet(Self.id(1), summary: "Kept"),
            Self.journalBullet(Self.id(2), summary: "Left out"),
        ]
        let block = try #require(
            MemoryTurnCoordinator.formattedBlock(
                Self.block(bullets),
                budgetCharacters: Self.budget(keeping: 1, of: bullets)
            )
        )
        #expect(block.hasSuffix("""
        Load one with memory.get:
        - [id: \(Self.id(2))] Left out
        </project-memory>
        """))
        #expect(MemoryTurnCoordinator.memoryBlock(inTurnAddition: block) == block)
    }
}
