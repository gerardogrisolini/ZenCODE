//
//  SessionFileArtifactPanelEvidenceTests.swift
//  ZenCODE
//
//  The evidence of the file artifacts under the two policies: the turn budget
//  (256 KiB shared by the files of a turn, what the printed history, ACP and the
//  badge keep) and the per-file limit alone (64 KiB each, what the terminal
//  `/artifacts` panel shows, one file at a time).
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct SessionFileArtifactPanelEvidenceTests {
    // MARK: - Mapper

    @Test
    func publicMappingKeepsTheTurnBudget() {
        let fixture = Self.makeFixture()
        let artifacts = FileChangeArtifactMapper.artifacts(
            from: fixture.summary, workingDirectory: fixture.workingDirectory
        )
        #expect(artifacts.map(\.displayPath) == Self.names)
        // The first files fit the 256 KiB of the turn whole.
        for index in 0..<4 {
            let whole = artifacts[index].patch == fixture.summary.entries[index].patch
            #expect(whole, "\(Self.names[index]) keeps its whole patch")
            #expect(artifacts[index].explanation == nil)
        }
        // The next one gets what is left of the budget, cut to whole lines.
        let cut = artifacts[4]
        #expect(cut.patch != nil)
        #expect(cut.explanation?.hasPrefix("Diff truncated: showing the first ") == true)
        // The budget is spent: no evidence for the following files.
        for index in 5..<artifacts.count {
            #expect(artifacts[index].patch == nil)
            #expect(artifacts[index].explanation == FileChangeArtifactMapper.byteLimitExplanation)
        }
        let retained = artifacts.reduce(0) { $0 + ($1.patch?.utf8.count ?? 0) }
        #expect(retained <= OperationFileChangeRecorder.maximumOperationBytes)
        // The overload with the default budget is the same mapping.
        let sameMapping = artifacts == FileChangeArtifactMapper.artifacts(
            from: fixture.summary, workingDirectory: fixture.workingDirectory,
            turnByteLimit: OperationFileChangeRecorder.maximumOperationBytes
        )
        #expect(sameMapping)
    }

    @Test
    func perFileMappingGivesEveryFileItsOwnLimit() throws {
        let fixture = Self.makeFixture()
        let artifacts = FileChangeArtifactMapper.artifacts(
            from: fixture.summary, workingDirectory: fixture.workingDirectory,
            turnByteLimit: FileChangeArtifactMapper.noTurnByteLimit
        )
        try Self.expectPerFileEvidence(artifacts, of: fixture)
        // The files, their order and their counts do not depend on the budget.
        let budgeted = FileChangeArtifactMapper.artifacts(
            from: fixture.summary, workingDirectory: fixture.workingDirectory
        )
        #expect(artifacts.map(\.absolutePath) == budgeted.map(\.absolutePath))
        #expect(artifacts.map(\.additions) == budgeted.map(\.additions))
        #expect(artifacts.map(\.deletions) == budgeted.map(\.deletions))
    }

    @Test
    func aTurnBudgetOfZeroOrLessWithholdsEveryPatch() {
        let fixture = Self.makeFixture()
        for limit in [0, -1] {
            let artifacts = FileChangeArtifactMapper.artifacts(
                from: fixture.summary, workingDirectory: fixture.workingDirectory, turnByteLimit: limit
            )
            #expect(artifacts.count == Self.names.count)
            #expect(artifacts.allSatisfy { $0.patch == nil })
            #expect(artifacts.allSatisfy { $0.explanation == FileChangeArtifactMapper.byteLimitExplanation })
        }
    }

    // MARK: - History

    @Test
    func historyKeepsTheTurnBudgetAndTheMappingPerFile() async throws {
        let fixture = Self.makeFixture()
        let budgeted = FileChangeArtifactMapper.artifacts(
            from: fixture.summary, workingDirectory: fixture.workingDirectory
        )
        let perFile = FileChangeArtifactMapper.artifacts(
            from: fixture.summary, workingDirectory: fixture.workingDirectory,
            turnByteLimit: FileChangeArtifactMapper.noTurnByteLimit
        )
        let differ = budgeted != perFile
        #expect(differ)
        let history = SessionFileArtifactHistory()
        #expect(await history.snapshot().isEmpty)
        #expect(await history.panelSnapshot().isEmpty)

        let token = try #require(await history.beginTurn(sessionID: "session"))
        let unseen = await history.finishTurn(
            token, summary: fixture.summary, matchingLivePaths: [],
            workingDirectory: fixture.workingDirectory
        )
        // What a channel presents at the end of the turn keeps the turn budget.
        let sealed = unseen == SessionFileArtifactHistory.Turn(number: 1, artifacts: budgeted)
        #expect(sealed)
        let kept = await history.snapshot() == [SessionFileArtifactHistory.Turn(number: 1, artifacts: budgeted)]
        #expect(kept)
        let keptPerFile = await history.panelSnapshot()
            == [SessionFileArtifactHistory.Turn(number: 1, artifacts: perFile)]
        #expect(keptPerFile)

        // The live paths already shown are not presented again, in either mapping.
        let secondToken = try #require(await history.beginTurn(sessionID: "session"))
        let shown = try #require(budgeted.first?.absolutePath)
        let rest = await history.finishTurn(
            secondToken, summary: fixture.summary, matchingLivePaths: [shown],
            workingDirectory: fixture.workingDirectory
        )
        let unseenRest = rest == SessionFileArtifactHistory.Turn(number: 2, artifacts: Array(budgeted.dropFirst()))
        #expect(unseenRest)
        #expect(await history.snapshot().map(\.number) == [1, 2])
        #expect(await history.panelSnapshot().map(\.number) == [1, 2])
    }

    @Test
    func bothHistoriesFollowTheTurnNumbersWhenTurnsFinishOutOfOrder() async throws {
        let fixture = Self.makeFixture()
        let history = SessionFileArtifactHistory()
        let first = try #require(await history.beginTurn(sessionID: "session"))
        let second = try #require(await history.beginTurn(sessionID: "session"))
        // The first turn reserves its number from a live checkpoint, then the second
        // one finishes before it.
        let live = await history.recordLiveSummary(
            fixture.summary, turnID: first, workingDirectory: fixture.workingDirectory
        )
        #expect(live?.number == 1)
        _ = await history.finishTurn(
            second, summary: fixture.summary, matchingLivePaths: [],
            workingDirectory: fixture.workingDirectory
        )
        _ = await history.finishTurn(
            first, summary: fixture.summary, matchingLivePaths: [],
            workingDirectory: fixture.workingDirectory
        )
        let budgeted = await history.snapshot()
        let perFile = await history.panelSnapshot()
        #expect(budgeted.map(\.number) == [1, 2])
        #expect(perFile.map(\.number) == [1, 2])
        for (turn, panelTurn) in zip(budgeted, perFile) {
            #expect(turn.artifacts.map(\.absolutePath) == panelTurn.artifacts.map(\.absolutePath))
            try Self.expectPerFileEvidence(panelTurn.artifacts, of: fixture)
        }
    }

    @Test
    func discardingTheFinishedTurnsEmptiesBothHistories() async throws {
        let fixture = Self.makeFixture()
        let history = SessionFileArtifactHistory()
        await history.append(
            summary: fixture.summary, sessionID: "session", workingDirectory: fixture.workingDirectory
        )
        #expect(await history.snapshot().count == 1)
        #expect(await history.panelSnapshot().count == 1)

        await history.discardFinishedTurns()
        #expect(await history.snapshot().isEmpty)
        #expect(await history.panelSnapshot().isEmpty)

        // The numbering continues, in both.
        await history.append(
            summary: fixture.summary, sessionID: "session", workingDirectory: fixture.workingDirectory
        )
        #expect(await history.snapshot().map(\.number) == [2])
        #expect(await history.panelSnapshot().map(\.number) == [2])
    }

    // MARK: - Controller

    @Test
    func theArtifactsSnapshotShowsEachFileOfAFinishedTurnWithItsOwnLimit() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            let fixture = Self.makeFixture(workingDirectory: controller.workingDirectory)
            await controller.fileArtifactHistory.append(
                summary: fixture.summary, sessionID: controller.sessionID,
                workingDirectory: controller.workingDirectory
            )

            let snapshot = await controller.fileArtifactSnapshot()
            #expect(snapshot.activeTurnNumber == nil)
            #expect(snapshot.turns.map(\.number) == [1])
            try Self.expectPerFileEvidence(try #require(snapshot.turns.first).artifacts, of: fixture)

            // The finished turns the badge counts keep the budget of the turn.
            let finished = await controller.finishedFileArtifactTurns()
            let budgeted = FileChangeArtifactMapper.artifacts(
                from: fixture.summary, workingDirectory: controller.workingDirectory
            )
            let keepsTheBudget = finished == [SessionFileArtifactHistory.Turn(number: 1, artifacts: budgeted)]
            #expect(keepsTheBudget)
        }
    }

    // MARK: - Support

    /// Seven modified files of one turn: six patches of about 60 KiB (360 KiB
    /// together, past the 256 KiB of a turn and each within 64 KiB), then one of
    /// about 100 KiB, past the limit of a file.
    private struct Fixture {
        let summary: TurnFileChangeSummary
        let workingDirectory: URL
        /// The patch of the last file, and its diff body lines.
        let largePatch: String
        let largeBodyLines: [String]
    }

    private static let names = [
        "a.swift", "b.swift", "c.swift", "d.swift", "e.swift", "f.swift", "g-large.swift",
    ]

    private static func makeFixture(workingDirectory: URL? = nil) -> Fixture {
        let workingDirectory = workingDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("artifact-panel-evidence-\(UUID().uuidString)", isDirectory: true)
        var entries: [TurnFileChangeSummary.Entry] = []
        var largePatch = ""
        var largePairs = 0
        for name in names {
            let large = name == names.last
            let (patch, pairs) = makePatch(path: name, targetBytes: (large ? 100 : 60) * 1024)
            if large {
                largePatch = patch
                largePairs = pairs
            }
            entries.append(TurnFileChangeSummary.Entry(
                path: name, additions: pairs, deletions: pairs, status: .modified,
                isBinary: false, existedBefore: true, beforeDataBase64: nil, patch: patch
            ))
        }
        return Fixture(
            summary: TurnFileChangeSummary(entries: entries),
            workingDirectory: workingDirectory,
            largePatch: largePatch,
            largeBodyLines: bodyLines(of: largePatch, expecting: 2 * largePairs)
        )
    }

    /// A valid single-file git patch of at most `targetBytes`: one hunk of alternating
    /// removed and added lines of 64 bytes each, with its header counting them.
    private static func makePatch(path: String, targetBytes: Int) -> (patch: String, pairs: Int) {
        let header = "diff --git a/\(path) b/\(path)\nindex 1111111..2222222 100644\n"
            + "--- a/\(path)\n+++ b/\(path)\n"
        func line(_ sign: String, _ kind: String, _ number: Int) -> String {
            let text = "\(kind) line \(number) "
            return sign + text + String(repeating: "x", count: 62 - text.utf8.count) + "\n"
        }
        // Room for the hunk header, then two lines of 64 bytes per pair.
        let pairs = (targetBytes - header.utf8.count - 40) / 128
        var patch = header + "@@ -1,\(pairs) +1,\(pairs) @@\n"
        for number in 1...pairs {
            patch += line("-", "old", number)
            patch += line("+", "new", number)
        }
        return (patch, pairs)
    }

    /// The lines of a patch's hunks, after the first `@@` line.
    private static func bodyLines(of patch: String, expecting count: Int? = nil) -> [String] {
        let lines = patch.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard let start = lines.firstIndex(where: { $0.hasPrefix("@@") }) else { return [] }
        let body = Array(lines[(start + 1)...])
        if let count { #expect(body.count == count) }
        return body
    }

    /// Every file of the mapping holds its patch whole, but the last: a patch past
    /// the limit of a file shows its beginning, with the truncation note.
    private static func expectPerFileEvidence(
        _ artifacts: [FileChangeArtifact], of fixture: Fixture
    ) throws {
        #expect(artifacts.map(\.displayPath) == names)
        for index in 0..<(names.count - 1) {
            let artifact = artifacts[index]
            let whole = artifact.patch == fixture.summary.entries[index].patch
            #expect(whole, "\(names[index]) keeps its whole patch")
            #expect(artifact.explanation == nil)
            #expect(artifact.hasLineCounts)
            #expect((artifact.patch?.utf8.count ?? .max) <= OperationFileChangeRecorder.maximumTextBytes)
        }
        let large = try #require(artifacts.last)
        let patch = try #require(large.patch)
        #expect(patch.utf8.count <= OperationFileChangeRecorder.maximumTextBytes)
        #expect(patch.utf8.count < fixture.largePatch.utf8.count)
        #expect(patch.hasPrefix("diff --git a/g-large.swift b/g-large.swift\n"))
        let shown = bodyLines(of: patch)
        #expect(!shown.isEmpty)
        // The beginning of the patch, whole lines, nothing reordered or rewritten.
        let isPrefix = shown == Array(fixture.largeBodyLines.prefix(shown.count))
        #expect(isPrefix)
        #expect(large.explanation == FileChangeArtifactMapper.truncatedPatchExplanation(
            shown: shown.count, total: fixture.largeBodyLines.count
        ))
        // The counts are the file's, not the cut's.
        #expect(large.additions == fixture.summary.entries.last?.additions)
        #expect(large.deletions == fixture.summary.entries.last?.deletions)
        #expect(large.hasLineCounts)
    }
}
