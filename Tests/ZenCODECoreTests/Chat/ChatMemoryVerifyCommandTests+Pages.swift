//
//  ChatMemoryVerifyCommandTests+Pages.swift
//  ZenCODECoreTests
//
//  `/memory verify page <n>`: every entry with signals is reachable, six per page, also past the
//  listing limit of the check; a wrong or enormous page number is answered without reading past the
//  list. Same throwaway support directory, workspace and synthetic entries as the rest of the suite.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ChatMemoryVerifyCommandTests {
    @Test("Every entry with signals is on exactly one page, past the summary and past the listing limit of the check")
    func everyFlaggedEntryIsOnOnePage() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            let size = ChatMemoryVerificationText.Bound.summaryEntries
            let total = MemoryVerification.Limits.default.maximumListedEntries + size
            let pages = (total + size - 1) / size
            var written: Set<String> = []
            // A path is missing only in a directory that can be listed.
            try FileManager.default.createDirectory(
                at: fixture.workspace.appendingPathComponent("Sources", isDirectory: true), withIntermediateDirectories: true
            )
            for index in 0..<total {
                let entry = try await Self.write(
                    "Summary: Paging entry number \(index)\nState: see `Sources/Gone\(index).swift`", in: fixture
                )
                written.insert(entry.id.uuidString)
            }
            let before = try Self.fileStates(in: fixture.support, fixture.workspace)

            let summary = try Self.report(await controller.runMemoryCommand(line: "/memory verify"))
            #expect(summary.contains("Entries with signals (\(total), newest first):"))
            #expect(summary.contains(
                "   ... and \(total - size) more with signals: /memory verify page 2 lists the next ones (\(pages) pages of \(size))."
            ))

            var listed: [String] = []
            for page in 1...pages {
                let outcome = await controller.handleCommandLine("/memory verify page \(page)", context: [])
                #expect(outcome.action == .none)
                #expect(outcome.notices.first?.channel == .system)
                let text = try Self.report(outcome)
                let first = (page - 1) * size + 1
                let last = min(page * size, total)
                #expect(text.hasPrefix("Memory verification for agent Developer, entries with signals: page \(page) of \(pages). "))
                #expect(text.contains("Entries with signals \(first)-\(last) of \(total), newest first:"))
                #expect(text.contains("\n\(first). [other] Paging entry number "))
                #expect(text.contains("Next: /memory verify page \(page + 1).") == (page < pages))
                let ids = Self.listedIDs(text)
                #expect(ids.count == last - first + 1, "page \(page)")
                listed += ids
                Self.expectNoVerdict(text)
            }
            #expect(listed.count == total)
            #expect(Set(listed) == written)
            // The first page is the list the summary begins with.
            #expect(Array(listed.prefix(size)) == Self.listedIDs(summary))
            #expect(try Self.fileStates(in: fixture.support, fixture.workspace) == before)
        }
    }

    @Test("A page past the last one says how many there are, a wrong page is the usage, and no number overflows")
    func wrongPagesAreAnswered() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            // Without any entry there is one, empty, page.
            let empty = try Self.report(await controller.runMemoryCommand(line: "/memory verify page 1"))
            #expect(empty.contains("Entries with signals: none."))
            #expect(!empty.contains("Next:"))
            #expect(await controller.runMemoryCommand(line: "/memory verify page 2").notices == [
                .operationFailed(description: "No page 2 for agent Developer: there are no entries with signals."),
            ])

            _ = try await Self.seed(fixture)
            for page in ["2", "1000000000000000", String(Int.max)] {
                let outcome = await controller.runMemoryCommand(line: "/memory verify page \(page)")
                #expect(
                    outcome.notices == [.operationFailed(
                        description: "No page \(page) for agent Developer: 1 entry with signals makes 1 page."
                    )],
                    "\(page)"
                )
                #expect(outcome.action == .none)
            }
            for line in [
                "/memory verify page", "/memory verify page 0", "/memory verify page -1", "/memory verify page two",
                "/memory verify page 99999999999999999999", "/memory verify page 1 2", "/memory verify page1 2",
            ] {
                #expect(await controller.runMemoryCommand(line: line).notices == [.memoryUsage], "\(line)")
            }
            let upper = try Self.report(await controller.runMemoryCommand(line: "/memory VERIFY PAGE 1"))
            #expect(upper.contains("Entries with signals 1-1 of 1, newest first:"))

            let assistant = try #require(AgentProfileStore.defaultProfiles().first { $0.isAssistant })
            await controller.selectAgentForTesting(assistant)
            let global = try Self.report(await controller.runMemoryCommand(line: "/memory verify page 2"))
            #expect(global == ChatMemoryVerificationText.globalMemoryText + "\n")
        }
    }

    @Test("The offset of a page saturates instead of overflowing")
    func thePageOffsetSaturates() {
        #expect(ChatMemoryVerificationText.pageOffset(1) == 0)
        #expect(ChatMemoryVerificationText.pageOffset(3) == 2 * ChatMemoryVerificationText.Bound.summaryEntries)
        #expect(ChatMemoryVerificationText.pageOffset(Int.max) == Int.max)
        #expect(ChatMemoryVerificationText.pageOffset(0) == 0)
    }

    private static func listedIDs(_ text: String) -> [String] {
        text.split(separator: "\n")
            .filter { $0.hasPrefix("   ID: ") }
            .map { String($0.dropFirst("   ID: ".count)) }
    }
}
