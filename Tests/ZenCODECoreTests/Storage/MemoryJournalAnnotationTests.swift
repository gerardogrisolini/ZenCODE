//
//  MemoryJournalAnnotationTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  The `Timestamp:` and `Updated:` annotations of an entry against the lines
//  of its body that only look like them: `memory.write` and `memory.update`
//  may add or replace the annotations, never the body.
//

import Foundation
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite
struct MemoryJournalAnnotationTests {
    private static let zone = TimeZone(identifier: "Europe/Rome")!
    private static let storedTimestamp = "2026-08-01 09:00 Europe/Rome"
    private static let updateStamp = "2023-11-14 23:13 Europe/Rome"
    private static let updateDate = Date(timeIntervalSince1970: 1_700_000_000)

    /// What an update of an entry holding `stored` saves for `replacement`.
    private static func updated(
        _ replacement: String,
        stored: String = "Timestamp: \(storedTimestamp)\nSummary: stored."
    ) -> [String] {
        MemoryService.contentWithUpdateMetadata(
            replacement,
            existingEntry: GraphEntry(id: "entry", category: .fact, content: stored),
            updatedAt: updateDate,
            timeZone: zone
        )
        .components(separatedBy: "\n")
    }

    private static func execute(
        _ name: String,
        _ arguments: [String: JSONValue],
        workspace: MemoryTestWorkspace,
        service: MemoryService
    ) async throws -> [String: JSONValue] {
        let output = try await MemoryTool.executeAsync(
            ToolRequest(name: name, arguments: arguments),
            context: MemoryToolContext(
                graphTarget: .workspace(workspace.workspaceURL),
                currentDate: updateDate,
                currentTimeZone: zone
            ),
            memoryService: service
        )
        return try #require(output.rawResult?.objectValue)
    }

    // MARK: - Update

    @Test(arguments: [
        "Summary: config.\nfeatures:\n updated: false\n name: cache",
        "Summary: config.\nState: YAML\n timestamp: 2024-01-01 09:00 Europe/Rome\n updated: 2024-01-01 09:00 Europe/Rome",
        "Summary: config.\nupdated: false",
        "Summary: manifest.\nUpdated: Package.swift to tools 6.2",
        "Summary: log.\nUpdated: 2024-01-01 09:00 Europe/Rome",
        "Summary: log.\n```yaml\ntimestamp: 2024-01-01 09:00 Europe/Rome\nupdated: 2024-01-01 09:00 Europe/Rome\n```",
        "Summary: log.\nevent:\n timestamp: 2024-01-01 09:00 Europe/Rome\n updated: 2024-01-01 09:00 Europe/Rome",
        "Updated: 2024-01-01 09:00 Europe/Rome moved to Swift 6.4\nSummary: log.",
        "updated: false\nmode: fast",
        "updated: 2024-01-01\nmode: fast",
    ])
    func updateKeepsEveryLineOfTheBodyAndTheStoredTimestamp(body: String) {
        #expect(
            Self.updated(body)
                == ["Timestamp: \(Self.storedTimestamp)", "Updated: \(Self.updateStamp)"]
                + body.components(separatedBy: "\n")
        )
    }

    @Test
    func updateReplacesTheHeaderAnnotationTheCallerCarriedOver() {
        let timestamp = "Timestamp: \(Self.storedTimestamp)"
        let updated = "Updated: \(Self.updateStamp)"
        let stale = "Updated: 2026-08-02 10:00 Europe/Rome"
        for (header, expected) in [
            ([timestamp, stale], [timestamp, updated]),
            ([stale, timestamp], [updated, timestamp]),
            ([timestamp], [timestamp, updated]),
            ([stale], [timestamp, updated]),
            ([], [timestamp, updated]),
        ] {
            let body = ["Summary: new.", " updated: false"]
            #expect(Self.updated((header + body).joined(separator: "\n")) == expected + body, "\(header)")
        }
    }

    /// An explicit valid `Timestamp` at the top of the replacement is the
    /// caller's decision; anything else must not cost the entry the valid one.
    @Test
    func updateTakesAnExplicitTimestampOnlyWhenItIsValid() {
        #expect(
            Self.updated("Timestamp: 2025-05-05 10:00 Europe/Rome\nSummary: new.")
                == ["Timestamp: 2025-05-05 10:00 Europe/Rome", "Updated: \(Self.updateStamp)", "Summary: new."]
        )
        #expect(
            Self.updated("Timestamp: yesterday\nSummary: new.") == [
                "Timestamp: \(Self.storedTimestamp)", "Updated: \(Self.updateStamp)", "Timestamp: yesterday", "Summary: new.",
            ]
        )
        // Free text against free text: the caller's still wins.
        #expect(
            Self.updated("Timestamp: sprint end\nSummary: new.", stored: "Timestamp: sprint kickoff\nSummary: old.")
                == ["Timestamp: sprint end", "Updated: \(Self.updateStamp)", "Summary: new."]
        )
        // An entry that never had one gets the time of the update.
        #expect(
            Self.updated("Summary: new.", stored: "Summary: old.")
                == ["Timestamp: \(Self.updateStamp)", "Updated: \(Self.updateStamp)", "Summary: new."]
        )
    }

    /// Entries saved with their annotations below the summary keep one of each.
    @Test
    func updateKeepsTheLayoutOfAnEntryWithItsSummaryFirst() {
        let stored = "Summary: old.\nTimestamp: \(Self.storedTimestamp)\nUpdated: 2026-08-02 10:00 Europe/Rome\nState: a."
        #expect(
            Self.updated(stored.replacingOccurrences(of: "old", with: "new"), stored: stored)
                == ["Summary: new.", "Timestamp: \(Self.storedTimestamp)", "Updated: \(Self.updateStamp)", "State: a."]
        )
    }

    /// Twice, sending back what the first update stored: one header, and the
    /// body as it was.
    @Test
    func updateToolStoresTheBodyUntouched() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            let entry = try await service.writeEntry(
                content: "Timestamp: \(Self.storedTimestamp)\nSummary: config.",
                target: target
            )
            let body = """
            Summary: config.
            features:
             updated: false
            ```yaml
            timestamp: 2024-01-01 09:00 Europe/Rome
            updated: 2024-01-01 09:00 Europe/Rome
            ```
            """
            let expected = "Timestamp: \(Self.storedTimestamp)\nUpdated: \(Self.updateStamp)\n\(body)"
            for content in [body, expected] {
                _ = try await Self.execute(
                    "memory.update",
                    ["id": .string(entry.id.uuidString), "content": .string(content)],
                    workspace: workspace,
                    service: service
                )
                #expect(try await service.entry(id: entry.id.uuidString, target: target)?.content == expected)
            }
        }
    }

    // MARK: - Write

    @Test(arguments: [
        "Summary: log.\n```\nTimestamp: 2024-01-01 09:00 Europe/Rome\n```",
        "Summary: event.\npayload:\n  timestamp: 2024-01-01 09:00 Europe/Rome",
        "Summary: event.\ntimestamp: 1700000000",
    ])
    func writeStampsAnEntryWhoseTimestampIsOnlyInTheBody(content: String) async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            let result = try await Self.execute(
                "memory.write",
                ["content": .string(content)],
                workspace: workspace,
                service: service
            )
            #expect(result["written"] == .bool(true))
            let stored = try #require(try await service.readEntries(target: target, limit: 10).first)
            #expect(stored.metadata.timestamp == Self.updateStamp)
            #expect(stored.content == "Timestamp: \(Self.updateStamp)\n\(MemoryContent.normalized(content))")
        }
    }

    /// Such an entry was saved without a stamp before: writing the same fact
    /// again still finds it.
    @Test
    func writeReusesAnEntrySavedWithoutAStampForTheTimestampOfItsBody() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let content = "Summary: log.\n```\nTimestamp: 2024-01-01 09:00 Europe/Rome\n```"
            let saved = try await service.writeEntry(content: content, target: .workspace(workspace.workspaceURL))
            let result = try await Self.execute(
                "memory.write",
                ["content": .string(content)],
                workspace: workspace,
                service: service
            )
            #expect(result["deduplicated"] == .bool(true))
            #expect(result["entry"]?.objectValue?["id"] == .string(saved.id.uuidString))
        }
    }

    @Test
    func writeAddsNoStampToAValidTimestampBelowTheSummary() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let content = "Summary: release.\nTimestamp: \(Self.storedTimestamp)"
            _ = try await Self.execute(
                "memory.write",
                ["content": .string(content)],
                workspace: workspace,
                service: service
            )
            let entries = try await service.readEntries(target: .workspace(workspace.workspaceURL), limit: 10)
            #expect(entries.map(\.content) == [content])
        }
    }

    // MARK: - Reading what is already saved

    @Test
    func savedAnnotationsStayReadable() {
        for content in [
            "Timestamp: \(Self.storedTimestamp)\nUpdated: \(Self.updateStamp)\nSummary: a.",
            "timestamp : \(Self.storedTimestamp)\n\n updated: \(Self.updateStamp)\nSummary: a.",
            "Updated: \(Self.updateStamp)\nTimestamp: \(Self.storedTimestamp)\nSummary: a.",
            "Summary: a.\nState: b.\nTimestamp: \(Self.storedTimestamp)\nNext: c.\nUpdated: \(Self.updateStamp)",
            "# Title\nTimestamp: \(Self.storedTimestamp)\nUpdated: \(Self.updateStamp)\nSummary: a.",
            "Timestamp: \(Self.storedTimestamp)\nUpdated: \(Self.updateStamp)\nupdated: false\nSummary: a.",
        ] {
            let metadata = MemoryEntryMetadata(content: content)
            #expect(metadata.timestamp == Self.storedTimestamp, "\(content)")
            #expect(metadata.updated == Self.updateStamp, "\(content)")
            #expect(metadata.summary == "a.", "\(content)")
        }
        #expect(MemoryEntryMetadata(content: "Timestamp: sprint kickoff\nSummary: a.").timestamp == "sprint kickoff")
    }

    @Test
    func linesOfTheBodyAreNotAnnotations() {
        let body = "Summary: a.\ntimestamp: 1700000000\nupdated: false"
        #expect(MemoryEntryMetadata(content: body).timestamp == nil)
        #expect(MemoryEntryMetadata(content: body).updated == nil)

        // The header wins over a journal timestamp quoted further down.
        let quoting = """
        Timestamp: \(Self.storedTimestamp)
        Updated: \(Self.updateStamp)
        Summary: a.
        ```
        Timestamp: 2020-01-01 00:00 UTC
        Updated: 2020-01-01 00:00 UTC
        ```
        """
        #expect(MemoryEntryMetadata(content: quoting).timestamp == Self.storedTimestamp)
        #expect(MemoryEntryMetadata(content: quoting).updated == Self.updateStamp)
    }
}
