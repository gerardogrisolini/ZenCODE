import Foundation
import Testing
import ToolCore
import ZenCODERuntime
@testable import ZenCODECore

/// Everything a `TerminalArtifactsPanelController` reads and draws through,
/// faked: a snapshot the tests replace, the read state a terminal keeps for an
/// incarnation (``TerminalArtifactsReadState``, bound to ``epoch``), and the
/// frames, mode changes, and closings the controller reports. Nothing touches
/// the disk, the terminal, or the clock of the viewport polling.
@ChatSessionActor
private final class ArtifactsPanelHarness {
    var snapshot: ChatFileArtifactSnapshot
    /// The terminal's state, shared by the controllers it opens.
    var readState = TerminalArtifactsReadState()
    /// The incarnation the next controller opens in.
    var epoch: UInt64 = 1
    let standardErrorIsTerminal: Bool
    /// The ids the controllers passed to `markEntryRead`, in order.
    private(set) var markedEntryIDs: [String] = []
    private(set) var frames: [[String]] = []
    private(set) var modeChanges: [Bool] = []
    private(set) var closeReasons: [TerminalArtifactsPanelController.CloseReason] = []

    static let columns = 100
    static let rows = 24

    init(snapshot: ChatFileArtifactSnapshot, standardErrorIsTerminal: Bool = false) {
        self.snapshot = snapshot
        self.standardErrorIsTerminal = standardErrorIsTerminal
    }

    /// A controller as `TerminalChat.openArtifactsPanel` makes it: the epoch is
    /// the one of the moment, kept for the life of the panel.
    func makeController() -> TerminalArtifactsPanelController {
        let epoch = epoch
        return TerminalArtifactsPanelController(environment: .init(
            snapshot: { [self] in snapshot },
            viewport: { (rows: Self.rows, columns: Self.columns) },
            present: { [self] lines in frames.append(lines) },
            isCancelled: { false },
            onClosed: { [self] reason in closeReasons.append(reason) },
            modeDidChange: { [self] isChoosing in modeChanges.append(isChoosing) },
            readEntryIDs: { [self] in readState.readEntryIDs(epoch: epoch) },
            markEntryRead: { [self] entryID in
                markedEntryIDs.append(entryID)
                readState.markRead(entryID, epoch: epoch)
            },
            standardErrorIsTerminal: standardErrorIsTerminal,
            // The reads' pause returns at once; the viewport poll, whose
            // interval is long, waits until `stop()` cancels it.
            sleep: { duration in
                guard duration < .seconds(1) else { return try await Task.sleep(for: duration) }
                await Task.yield()
            },
            reloadInterval: .milliseconds(1),
            viewportPollInterval: .seconds(3600),
            subscribeResize: { _ in { } }
        ))
    }

    /// Asks `controller` for a read and waits until it was applied and drawn.
    func reload(_ controller: TerminalArtifactsPanelController) async {
        let reads = controller.snapshotReadCount
        let drawn = frames.count
        controller.reload()
        for _ in 0..<5000 {
            if controller.snapshotReadCount > reads, frames.count > drawn { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("The read of the snapshot was not applied.")
    }
}

@ChatSessionActor
@Suite("Terminal artifacts panel read state")
struct TerminalArtifactsPanelReadStateTests {
    // MARK: Fixtures

    private static func artifact(
        _ path: String,
        status: FileChangeArtifact.Status = .modified,
        additions: Int = 1,
        deletions: Int = 0
    ) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: "/work/\(path)",
            displayPath: path,
            status: status,
            additions: additions,
            deletions: deletions
        )
    }

    private static func snapshot(
        _ turns: [(number: UInt64, artifacts: [FileChangeArtifact])],
        activeTurnNumber: UInt64? = nil
    ) -> ChatFileArtifactSnapshot {
        ChatFileArtifactSnapshot(
            turns: turns.map { SessionFileArtifactHistory.Turn(number: $0.number, artifacts: $0.artifacts) },
            activeTurnNumber: activeTurnNumber
        )
    }

    /// Turn 1 with `a.swift` and `b.swift`, turn 2 (the most recent, listed last) with `c.swift`:
    /// ids `1:/work/a.swift`, `1:/work/b.swift`, `2:/work/c.swift`, in that order.
    private static let threeFiles = snapshot([
        (number: 1, artifacts: [artifact("a.swift"), artifact("b.swift", status: .added)]),
        (number: 2, artifacts: [artifact("c.swift")]),
    ])

    private static let cID = "2:/work/c.swift"
    private static let aID = "1:/work/a.swift"
    private static let bID = "1:/work/b.swift"

    // MARK: Reading the panel

    private func choices(_ controller: TerminalArtifactsPanelController) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        guard case let .choosing(choices, _) = controller.panel.mode else { return [] }
        return choices
    }

    private func focusedIndex(_ controller: TerminalArtifactsPanelController) -> Int? {
        guard case let .choosing(_, focusedIndex) = controller.panel.mode else { return nil }
        return focusedIndex
    }

    private func isChoosing(_ controller: TerminalArtifactsPanelController) -> Bool {
        if case .choosing = controller.panel.mode { return true }
        return false
    }

    /// The visible text of each list row.
    private func titles(_ controller: TerminalArtifactsPanelController) -> [String] {
        choices(controller).map { TerminalANSIText.stripANSI($0.title) }
    }

    /// Whether each list row carries the unread marker, by id.
    private func unreadFlags(_ controller: TerminalArtifactsPanelController) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: choices(controller).map {
            ($0.id, TerminalANSIText.stripANSI($0.title).hasPrefix(TerminalArtifactsPanelController.unreadMarker))
        })
    }

    private func readFlags(_ controller: TerminalArtifactsPanelController) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: controller.entries.map { ($0.id, $0.readed) })
    }

    private func titleFrame(_ harness: ArtifactsPanelHarness) -> String {
        TerminalANSIText.stripANSI(harness.frames.last?.first ?? "")
    }

    // MARK: Born unread

    @Test
    func entriesAreBornUnread() {
        let entries = TerminalArtifactsPanelController.entries(Self.threeFiles)

        #expect(entries.map(\.id) == [Self.aID, Self.bID, Self.cID])
        #expect(entries.allSatisfy { !$0.readed })

        let withRead = TerminalArtifactsPanelController.entries(Self.threeFiles, readEntryIDs: [Self.aID, "9:/gone"])
        #expect(withRead.map(\.readed) == [true, false, false])
    }

    @Test
    func theListGoesFromTheOldestToTheNewestAndOpensOnTheLastRow() {
        let live = Self.snapshot([
            (number: 2, artifacts: [Self.artifact("b.swift")]),
            (number: 1, artifacts: [Self.artifact("a.swift"), Self.artifact("z.swift")]),
            (number: 3, artifacts: [Self.artifact("c.swift")]),
        ], activeTurnNumber: 3)
        let entries = TerminalArtifactsPanelController.entries(live)

        // The finished turns, the oldest first, then the turn in progress.
        #expect(entries.map(\.id) == ["1:/work/a.swift", "1:/work/z.swift", "2:/work/b.swift", "3:/work/c.swift"])
        #expect(entries.map(\.isInProgress) == [false, false, false, true])

        let harness = ArtifactsPanelHarness(snapshot: live)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: live)

        #expect(focusedIndex(controller) == entries.count - 1)
    }

    @Test
    func openingTheListFlagsEveryRowAndRecordsNothing() {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(choosing: harness.snapshot)

        #expect(unreadFlags(controller) == [Self.cID: true, Self.aID: true, Self.bID: true])
        #expect(readFlags(controller) == [Self.cID: false, Self.aID: false, Self.bID: false])
        #expect(harness.markedEntryIDs.isEmpty)
        #expect(harness.readState.readEntryIDs(epoch: 1).isEmpty)
        #expect(titleFrame(harness).contains("Artifacts (3 unread / 3 total)"))
    }

    @Test
    func listCountsOnlyItsCurrentEntriesIncludingAfterReload() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        harness.readState.markRead(Self.aID, epoch: 1)
        harness.readState.markRead("9:/gone", epoch: 1)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)

        #expect(titleFrame(harness).contains("Artifacts (2 unread / 3 total)"))

        harness.snapshot = Self.snapshot([(number: 1, artifacts: [Self.artifact("a.swift")])])
        await harness.reload(controller)
        #expect(titleFrame(harness).contains("Artifacts (0 unread / 1 total)"))

        harness.snapshot = Self.snapshot([])
        await harness.reload(controller)
        #expect(titleFrame(harness).contains("Artifacts (0 unread / 0 total)"))

        harness.snapshot = Self.threeFiles
        await harness.reload(controller)
        #expect(titleFrame(harness).contains("Artifacts (2 unread / 3 total)"))
    }

    @Test
    func theFocusedUnreadRowShowsTheMarkerAfterTheFocusCursor() throws {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(choosing: harness.snapshot)

        let frame = try #require(harness.frames.last).map(TerminalANSIText.stripANSI)
        let rows = frame.filter { $0.contains("turn ") }
        #expect(rows.count == 3)
        // The list opens on its last row, the newest file.
        #expect(rows.last?.contains("▸ ● turn 2") == true)
        #expect(rows.dropLast().allSatisfy { $0.contains("  ● turn 1") })
        #expect(TerminalArtifactsPanelController.unreadMarker != "▸")
    }

    @Test
    func aListLongerThanTheFrameKeepsOneBlankRowBetweenRows() async throws {
        let files = (1...30).map { Self.artifact(String(format: "file%02d.swift", $0)) }
        let harness = ArtifactsPanelHarness(snapshot: Self.snapshot([(number: 1, artifacts: files)]))
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(choosing: harness.snapshot)
        // Away from the last row, so rows show above and below the focus.
        for _ in 0..<15 { await controller.handle(.focusPrevious) }

        let frame = try #require(harness.frames.last).map(TerminalANSIText.stripANSI)
        let interior = Array(frame.dropFirst().dropLast())
        let rowIndices = interior.indices.filter { interior[$0].contains("turn 1") }
        // Clipped: 30 rows with their blank rows need more than the frame.
        #expect(rowIndices.count > 1 && rowIndices.count < files.count)
        #expect(zip(rowIndices, rowIndices.dropFirst()).allSatisfy { $1 - $0 == 2 })
        for index in rowIndices.dropLast() {
            #expect(interior[index + 1].allSatisfy { $0 == "│" || $0 == " " })
        }
        #expect(frame.last?.contains("/30") == true)

        // The same after a read of the snapshot.
        await harness.reload(controller)
        let reloaded = Array(try #require(harness.frames.last).map(TerminalANSIText.stripANSI).dropFirst().dropLast())
        let reloadedIndices = reloaded.indices.filter { reloaded[$0].contains("turn 1") }
        #expect(reloadedIndices == rowIndices)
    }

    // MARK: Focus and reload are not readings

    @Test
    func listFocusStopsAtBothEndsWithoutRedrawing() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)

        // The list opens on its last row, the newest file.
        let lastFrameCount = harness.frames.count
        for action: TerminalSubAgentDetailAction in [.focusNext, .scrollDown, .focusNext, .scrollDown] {
            await controller.handle(action)
        }
        #expect(focusedIndex(controller) == 2)
        #expect(harness.frames.count == lastFrameCount)

        await controller.handle(.focusPrevious)
        #expect(focusedIndex(controller) == 1)
        #expect(harness.frames.count == lastFrameCount + 1)
        await controller.handle(.scrollUp)
        #expect(focusedIndex(controller) == 0)
        #expect(harness.frames.count == lastFrameCount + 2)

        let firstFrameCount = harness.frames.count
        for action: TerminalSubAgentDetailAction in [.focusPrevious, .scrollUp, .focusPrevious, .scrollUp] {
            await controller.handle(action)
        }
        #expect(focusedIndex(controller) == 0)
        #expect(harness.frames.count == firstFrameCount)

        await controller.handle(.focusNext)
        #expect(focusedIndex(controller) == 1)
        #expect(harness.frames.count == firstFrameCount + 1)
    }

    @Test
    func focusAndScrollingDoNotMarkAnyRead() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)

        await controller.handle(.focusNext)
        await controller.handle(.focusNext)
        await controller.handle(.scrollDown)
        await controller.handle(.focusPrevious)
        await controller.handle(.scrollUp)
        await controller.handle(.pageDown)
        await controller.handle(.top)

        #expect(isChoosing(controller))
        #expect(unreadFlags(controller) == [Self.cID: true, Self.aID: true, Self.bID: true])
        #expect(harness.markedEntryIDs.isEmpty)
        #expect(harness.readState.readEntryIDs(epoch: 1).isEmpty)
    }

    @Test
    func reloadDoesNotMarkAnyRead() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)

        await harness.reload(controller)
        await controller.handle(.focusPrevious)
        await harness.reload(controller)

        #expect(controller.snapshotReadCount == 2)
        #expect(unreadFlags(controller) == [Self.cID: true, Self.aID: true, Self.bID: true])
        #expect(harness.markedEntryIDs.isEmpty)
    }

    // MARK: Enter and Esc

    @Test
    func enterMarksOnlyTheEntryItShows() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)

        await controller.handle(.focusPrevious)
        await controller.handle(.confirm)

        #expect(controller.entryID == Self.bID)
        #expect(controller.entry?.readed == true)
        #expect(readFlags(controller) == [Self.cID: false, Self.aID: false, Self.bID: true])
        #expect(harness.markedEntryIDs == [Self.bID])
        #expect(harness.readState.readEntryIDs(epoch: 1) == [Self.bID])
        #expect(harness.modeChanges == [false])
    }

    @Test
    func escGoesBackToTheListWithTheRowRead() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)

        await controller.handle(.focusPrevious)
        await controller.handle(.confirm)
        #expect(titleFrame(harness).contains("Artifacts"))
        #expect(!titleFrame(harness).contains("unread /"))
        await controller.handle(.close)

        #expect(isChoosing(controller))
        #expect(focusedIndex(controller) == 1)
        #expect(unreadFlags(controller) == [Self.cID: true, Self.aID: true, Self.bID: false])
        #expect(titles(controller)[1].hasPrefix("  turn 1"))
        #expect(harness.markedEntryIDs == [Self.bID])
        #expect(harness.modeChanges == [false, true])
        #expect(harness.closeReasons.isEmpty)
        #expect(titleFrame(harness).contains("Artifacts (2 unread / 3 total)"))
    }

    @Test
    func scrollingTheDetailAndReloadingItDoNotRecordAgain() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)
        await controller.handle(.confirm)

        await controller.handle(.scrollDown)
        await harness.reload(controller)

        #expect(controller.entry?.readed == true)
        #expect(harness.markedEntryIDs == [Self.cID])
    }

    // MARK: The state outlives the panel

    @Test
    func reopeningWithANewControllerKeepsTheRead() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let first = harness.makeController()
        first.open(choosing: harness.snapshot)
        await first.handle(.focusPrevious)
        await first.handle(.confirm)
        await first.handle(.close)
        await first.handle(.close)
        #expect(harness.closeReasons == [.dismissed])
        #expect(first.isStopped)

        let second = harness.makeController()
        defer { second.stop() }
        second.open(choosing: harness.snapshot)

        #expect(unreadFlags(second) == [Self.cID: true, Self.aID: true, Self.bID: false])
        #expect(harness.markedEntryIDs == [Self.bID])
    }

    @Test
    func theReadSurvivesReloadsOfTheSameRow() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)
        await controller.handle(.confirm)
        await controller.handle(.close)

        // The same file changes again in the same turn: same id, still read.
        harness.snapshot = Self.snapshot([
            (number: 1, artifacts: [Self.artifact("a.swift"), Self.artifact("b.swift", status: .added)]),
            (number: 2, artifacts: [Self.artifact("c.swift", additions: 7, deletions: 3)]),
        ])
        await harness.reload(controller)

        #expect(unreadFlags(controller) == [Self.cID: false, Self.aID: true, Self.bID: true])
        #expect(harness.markedEntryIDs == [Self.cID])
    }

    @Test
    func aNewRowOfTheSameFileIsBornUnread() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)
        await controller.handle(.confirm)
        await controller.handle(.close)

        // `c.swift` changes again in a later turn: a new row, not the one read.
        harness.snapshot = Self.snapshot([
            (number: 1, artifacts: [Self.artifact("a.swift"), Self.artifact("b.swift", status: .added)]),
            (number: 2, artifacts: [Self.artifact("c.swift")]),
            (number: 3, artifacts: [Self.artifact("c.swift")]),
        ])
        await harness.reload(controller)

        #expect(controller.entries.map(\.id) == [Self.aID, Self.bID, Self.cID, "3:/work/c.swift"])
        #expect(unreadFlags(controller) == [
            "3:/work/c.swift": true, Self.cID: false, Self.aID: true, Self.bID: true,
        ])
    }

    // MARK: A single artifact opens directly

    @Test
    func openingTheOnlyArtifactDirectlyMarksTheRead() {
        let only = Self.snapshot([(number: 4, artifacts: [Self.artifact("only.swift")])])
        let harness = ArtifactsPanelHarness(snapshot: only)
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(entryID: "4:/work/only.swift", in: only)

        #expect(controller.entry?.readed == true)
        #expect(controller.returnsToList == false)
        #expect(harness.markedEntryIDs == ["4:/work/only.swift"])
        #expect(harness.readState.readEntryIDs(epoch: 1) == ["4:/work/only.swift"])
    }

    @Test
    func theOnlyArtifactReadDirectlyShowsReadInALaterList() {
        let only = Self.snapshot([(number: 4, artifacts: [Self.artifact("only.swift")])])
        let harness = ArtifactsPanelHarness(snapshot: only)
        let direct = harness.makeController()
        direct.open(entryID: "4:/work/only.swift", in: only)
        direct.stop()

        // A later turn adds a file: the list shows the old row read, the new one unread.
        harness.snapshot = Self.snapshot([
            (number: 4, artifacts: [Self.artifact("only.swift")]),
            (number: 5, artifacts: [Self.artifact("new.swift")]),
        ])
        let list = harness.makeController()
        defer { list.stop() }
        list.open(choosing: harness.snapshot)

        #expect(unreadFlags(list) == ["5:/work/new.swift": true, "4:/work/only.swift": false])
    }

    @Test
    func anUnknownEntryIDRecordsNothing() {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(entryID: "7:/work/missing.swift", in: harness.snapshot)

        #expect(controller.entry == nil)
        #expect(harness.markedEntryIDs.isEmpty)
        #expect(harness.readState.readEntryIDs(epoch: 1).isEmpty)
    }

    // MARK: Repeated occurrences

    @Test
    func twoOccurrencesOfTheSameFileInATurnAreIndependent() async {
        let twice = Self.snapshot([
            (number: 3, artifacts: [
                Self.artifact("dup.swift", additions: 1),
                Self.artifact("dup.swift", additions: 2),
            ]),
        ])
        let harness = ArtifactsPanelHarness(snapshot: twice)
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: twice)
        #expect(controller.entries.map(\.id) == ["3:/work/dup.swift", "3:/work/dup.swift#2"])

        // The list opens on the last occurrence.
        await controller.handle(.confirm)
        await controller.handle(.close)

        #expect(unreadFlags(controller) == ["3:/work/dup.swift": true, "3:/work/dup.swift#2": false])
        #expect(harness.readState.readEntryIDs(epoch: 1) == ["3:/work/dup.swift#2"])

        // Reading the first one then marks it too, and only it.
        await controller.handle(.focusPrevious)
        await controller.handle(.confirm)
        #expect(harness.markedEntryIDs == ["3:/work/dup.swift#2", "3:/work/dup.swift"])
        #expect(readFlags(controller) == ["3:/work/dup.swift": true, "3:/work/dup.swift#2": true])
    }

    // MARK: Epoch

    @Test
    func theStateIsBoundToTheEpochOfItsIncarnation() {
        var state = TerminalArtifactsReadState()
        #expect(state.readEntryIDs(epoch: 1).isEmpty)

        state.markRead(Self.aID, epoch: 1)
        #expect(state.readEntryIDs(epoch: 1) == [Self.aID])
        #expect(state.readEntryIDs(epoch: 2).isEmpty)

        // The next incarnation drops what the previous one read.
        state.markRead(Self.bID, epoch: 2)
        #expect(state.readEntryIDs(epoch: 2) == [Self.bID])
        #expect(state.readEntryIDs(epoch: 1).isEmpty)

        // A panel of the incarnation that ended records nothing in the next one.
        state.markRead(Self.cID, epoch: 1)
        #expect(state.readEntryIDs(epoch: 2) == [Self.bID])
        #expect(state.epoch == 2)
    }

    @Test
    func aNewIncarnationDoesNotInheritTheReadOfAnEarlierOne() async {
        let harness = ArtifactsPanelHarness(snapshot: Self.threeFiles)
        let earlier = harness.makeController()
        earlier.open(choosing: harness.snapshot)
        await earlier.handle(.confirm)
        await earlier.handle(.close)
        #expect(harness.readState.readEntryIDs(epoch: 1) == [Self.cID])

        // `/sessions new`: the turn numbers start over, so the ids collide.
        harness.epoch = 2
        let later = harness.makeController()
        defer { later.stop(); earlier.stop() }
        later.open(choosing: harness.snapshot)

        #expect(unreadFlags(later) == [Self.cID: true, Self.aID: true, Self.bID: true])

        await later.handle(.focusPrevious)
        await later.handle(.focusPrevious)
        await later.handle(.confirm)
        #expect(harness.readState.readEntryIDs(epoch: 2) == [Self.aID])
        #expect(harness.readState.readEntryIDs(epoch: 1).isEmpty)

        // The panel of the earlier incarnation, still open, cannot write into the new one.
        await earlier.handle(.focusPrevious)
        await earlier.handle(.confirm)
        #expect(earlier.entryID == Self.bID)
        #expect(harness.readState.readEntryIDs(epoch: 2) == [Self.aID])
    }

    // MARK: Columns

    private static let mixedEntries: [TerminalArtifactsPanelController.Entry] = [
        .init(id: "12:/work/a.swift", turnNumber: 12, isInProgress: true, artifact: artifact(
            "Sources/A.swift", status: .modified, additions: 120, deletions: 4
        )),
        .init(id: "9:/work/b.swift", turnNumber: 9, isInProgress: false, artifact: artifact(
            "b.swift", status: .added, additions: 3, deletions: 0
        ), readed: true),
        .init(id: "9:/work/c.bin", turnNumber: 9, isInProgress: false, artifact: FileChangeArtifact(
            absolutePath: "/work/c.bin", displayPath: "c.bin", status: .deleted, hasLineCounts: false, isBinary: true
        )),
        .init(id: "2:/work/d.swift", turnNumber: 2, isInProgress: false, artifact: artifact(
            "d.swift", status: .modified, additions: 0, deletions: 15
        ), readed: true),
    ]

    @Test(arguments: [false, true])
    func theMarkerColumnKeepsTheOtherColumnsAligned(standardErrorIsTerminal: Bool) throws {
        let entries = Self.mixedEntries
        func titles(readed: Bool?) -> [String] {
            let adjusted = entries.map { entry in
                var entry = entry
                entry.readed = readed ?? entry.readed
                return entry
            }
            return TerminalArtifactsPanelController
                .choiceEntries(adjusted, standardErrorIsTerminal: standardErrorIsTerminal)
                .map(\.title)
        }
        let rows = titles(readed: nil)
        let allRead = titles(readed: true)
        let allUnread = titles(readed: false)

        // Read or unread, a row is exactly as wide, and only its first column differs.
        for (read, unread) in zip(allRead, allUnread) {
            #expect(TerminalANSIText.visibleWidth(read) == TerminalANSIText.visibleWidth(unread))
            let readText = TerminalANSIText.stripANSI(read)
            let unreadText = TerminalANSIText.stripANSI(unread)
            #expect(readText.hasPrefix("  "))
            #expect(unreadText.hasPrefix("\(TerminalArtifactsPanelController.unreadMarker) "))
            #expect(readText.dropFirst() == unreadText.dropFirst())
        }
        #expect(TerminalANSIText.visibleWidth(TerminalArtifactsPanelController.unreadMarker) == 1)

        // The columns start at the same place in every row, mixed states included.
        let plain = rows.map(TerminalANSIText.stripANSI)
        let turnOffsets = try plain.map { text in
            text.distance(from: text.startIndex, to: try #require(text.range(of: "turn ")).lowerBound)
        }
        #expect(Set(turnOffsets) == [2])
        // The status cell follows the widest turn cell on every row.
        let statusOffsets = try plain.map { text in
            let statusRange = try #require(["modified", "added", "deleted"].compactMap { text.range(of: $0) }.first)
            return text.distance(from: text.startIndex, to: statusRange.lowerBound)
        }
        #expect(Set(statusOffsets).count == 1)

        // The marker is styled on a terminal only.
        let unreadTitle = try #require(rows.first)
        #expect(unreadTitle.contains("\u{1B}[") == standardErrorIsTerminal)
        if standardErrorIsTerminal {
            #expect(unreadTitle.hasPrefix(
                TerminalStyle.Status.active + TerminalArtifactsPanelController.unreadMarker + TerminalStyle.reset
            ))
        }
        let readTitle = try #require(rows.dropFirst().first)
        #expect(readTitle.hasPrefix("  "))
    }

    @Test(arguments: [false, true])
    func theListFrameKeepsItsWidthWithMixedRows(standardErrorIsTerminal: Bool) async throws {
        let harness = ArtifactsPanelHarness(
            snapshot: Self.threeFiles,
            standardErrorIsTerminal: standardErrorIsTerminal
        )
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(choosing: harness.snapshot)
        await controller.handle(.focusPrevious)
        await controller.handle(.confirm)
        await controller.handle(.close)

        let frame = try #require(harness.frames.last)
        #expect(frame.count == ArtifactsPanelHarness.rows)
        #expect(frame.allSatisfy { TerminalANSIText.visibleWidth($0) == ArtifactsPanelHarness.columns })
    }
}
