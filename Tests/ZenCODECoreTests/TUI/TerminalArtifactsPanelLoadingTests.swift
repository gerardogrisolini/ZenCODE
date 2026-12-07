import Foundation
import Testing
import ToolCore
import ZenCODERuntime
@testable import ZenCODECore

/// Everything a `TerminalArtifactsPanelController` reads and draws through
/// while it loads, faked: a snapshot the tests can hold back (the read of the
/// session is what the panel waits for), and the frames, mode changes, closings,
/// and empty reads it reports. Nothing touches the terminal.
@ChatSessionActor
private final class ArtifactsLoadingHarness {
    static let columns = 100
    static let rows = 24

    var snapshot: ChatFileArtifactSnapshot
    /// While `true` the snapshot read waits (cancellably) before it answers.
    private(set) var isHoldingSnapshot = false
    private(set) var frames: [[String]] = []
    private(set) var modeChanges: [Bool] = []
    private(set) var closeReasons: [TerminalArtifactsPanelController.CloseReason] = []
    private(set) var emptyLoads = 0
    private(set) var markedEntryIDs: [String] = []

    init(snapshot: ChatFileArtifactSnapshot) {
        self.snapshot = snapshot
    }

    func holdSnapshot() {
        isHoldingSnapshot = true
    }

    func releaseSnapshot() {
        isHoldingSnapshot = false
    }

    func makeController() -> TerminalArtifactsPanelController {
        TerminalArtifactsPanelController(environment: .init(
            snapshot: { [self] in
                while isHoldingSnapshot, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                return snapshot
            },
            viewport: { (rows: Self.rows, columns: Self.columns) },
            present: { [self] lines in frames.append(lines) },
            isCancelled: { false },
            onClosed: { [self] reason in closeReasons.append(reason) },
            modeDidChange: { [self] isChoosing in modeChanges.append(isChoosing) },
            loadFoundNoArtifacts: { [self] in emptyLoads += 1 },
            markEntryRead: { [self] entryID in markedEntryIDs.append(entryID) },
            standardErrorIsTerminal: false,
            sleep: { _ in await Task.yield() },
            reloadInterval: .milliseconds(1),
            // The viewport poll waits until `stop()` cancels it.
            viewportPollInterval: .seconds(3600),
            subscribeResize: { _ in { } }
        ))
    }

    /// The visible text of the last frame.
    var lastFrame: String {
        (frames.last ?? []).map(TerminalANSIText.stripANSI).joined(separator: "\n")
    }
}

@ChatSessionActor
@Suite("Terminal artifacts panel loading")
struct TerminalArtifactsPanelLoadingTests {
    private static func artifact(_ path: String) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: "/work/\(path)",
            displayPath: path,
            status: .modified,
            additions: 1,
            deletions: 0
        )
    }

    private static func snapshot(
        _ turns: [(number: UInt64, paths: [String])]
    ) -> ChatFileArtifactSnapshot {
        ChatFileArtifactSnapshot(
            turns: turns.map { turn in
                SessionFileArtifactHistory.Turn(number: turn.number, artifacts: turn.paths.map(artifact))
            },
            activeTurnNumber: nil
        )
    }

    /// Turn 1 with `a.swift` and `b.swift`, turn 2 with `c.swift`: listed as
    /// `a.swift`, `b.swift`, `c.swift`, the oldest first.
    private static let threeFiles = snapshot([
        (number: 1, paths: ["a.swift", "b.swift"]),
        (number: 2, paths: ["c.swift"]),
    ])

    private func focusedIndex(_ controller: TerminalArtifactsPanelController) -> Int? {
        guard case let .choosing(_, focusedIndex) = controller.panel.mode else { return nil }
        return focusedIndex
    }

    /// Waits, boundedly, for the background read of `load()` to be applied.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0 ..< 2_000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Loading

    @Test
    func theLoadingRowIsDrawnAtOnceThenTheSnapshotReplacesIt() async {
        let harness = ArtifactsLoadingHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        harness.holdSnapshot()

        controller.load()

        #expect(controller.isLoading)
        #expect(harness.lastFrame.contains(TerminalArtifactsPanelController.loadingRow))
        #expect(harness.lastFrame.contains("Artifacts"))
        #expect(harness.lastFrame.contains("Esc close"))
        // The same row and help as the `/tools logs` panel.
        #expect(TerminalArtifactsPanelController.loadingRow == TerminalToolLogPanelController.loadingRow)
        #expect(TerminalArtifactsPanelController.loadingHelpText == TerminalToolLogPanelController.loadingHelpText)

        // Nothing to choose or scroll while the snapshot is read.
        let frames = harness.frames.count
        await controller.handle(.focusNext)
        await controller.handle(.confirm)
        await controller.handle(.pageDown)
        #expect(harness.frames.count == frames)
        #expect(controller.isLoading)
        #expect(harness.modeChanges.isEmpty)
        #expect(harness.markedEntryIDs.isEmpty)

        harness.releaseSnapshot()
        await waitUntil { !controller.isLoading }

        #expect(!controller.isLoading)
        #expect(controller.entries.map(\.id) == ["1:/work/a.swift", "1:/work/b.swift", "2:/work/c.swift"])
        // As in the `/tools logs` panel: the oldest first, the focus on the
        // last row, the newest file.
        #expect(focusedIndex(controller) == 2)
        #expect(controller.returnsToList)
        #expect(harness.modeChanges == [true])
        #expect(!harness.lastFrame.contains(TerminalArtifactsPanelController.loadingRow))
        #expect(harness.lastFrame.contains("Artifacts (3 unread / 3 total)"))
        #expect(harness.lastFrame.contains("Enter open"))
        // Loading reads nothing.
        #expect(harness.markedEntryIDs.isEmpty)
        #expect(harness.emptyLoads == 0)
        #expect(harness.closeReasons.isEmpty)
    }

    @Test
    func aSingleLoadedFileOpensItsDiffAndCountsAsRead() async {
        let harness = ArtifactsLoadingHarness(snapshot: Self.snapshot([(number: 1, paths: ["a.swift"])]))
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.load()
        await waitUntil { !controller.isLoading }

        #expect(controller.entryID == "1:/work/a.swift")
        #expect(!controller.returnsToList)
        #expect(harness.modeChanges == [false])
        #expect(harness.markedEntryIDs == ["1:/work/a.swift"])
        #expect(harness.lastFrame.contains("a.swift"))
        #expect(harness.emptyLoads == 0)

        // Esc closes the panel: there is no list to go back to.
        await controller.handle(.close)
        #expect(harness.closeReasons == [.dismissed])
    }

    @Test
    func aSnapshotWithoutFilesIsReportedAndLeavesTheClosingToTheTerminal() async {
        let harness = ArtifactsLoadingHarness(snapshot: Self.snapshot([]))
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.load()
        await waitUntil { !controller.isLoading }

        #expect(harness.emptyLoads == 1)
        #expect(harness.modeChanges.isEmpty)
        #expect(harness.closeReasons.isEmpty)
        #expect(harness.markedEntryIDs.isEmpty)
    }

    @Test
    func escWhileLoadingClosesThePanelAndTheLateSnapshotDrawsNothing() async {
        let harness = ArtifactsLoadingHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        harness.holdSnapshot()

        controller.load()
        await controller.handle(.close)

        #expect(controller.isStopped)
        #expect(!controller.isLoading)
        #expect(harness.closeReasons == [.dismissed])

        let frames = harness.frames.count
        harness.releaseSnapshot()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.frames.count == frames)
        #expect(harness.modeChanges.isEmpty)
        #expect(harness.emptyLoads == 0)
        #expect(harness.closeReasons == [.dismissed])
    }

    @Test
    func qWhileLoadingClosesThePanel() async {
        let harness = ArtifactsLoadingHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        harness.holdSnapshot()

        controller.load()
        await controller.handle(.closeList)

        #expect(controller.isStopped)
        #expect(harness.closeReasons == [.dismissed])
        harness.releaseSnapshot()
    }

    @Test
    func aReloadAskedWhileLoadingWaitsForTheLoadThenReadsAgain() async {
        let harness = ArtifactsLoadingHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()
        defer { controller.stop() }
        harness.holdSnapshot()

        controller.load()
        controller.reload()
        // The load read is the only one in flight: the reload waits.
        await waitUntil { controller.snapshotReadCount == 1 }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(controller.snapshotReadCount == 1)
        #expect(controller.isLoading)

        // A change reported meanwhile: the load's snapshot may be older.
        harness.snapshot = Self.snapshot([
            (number: 1, paths: ["a.swift", "b.swift"]),
            (number: 2, paths: ["c.swift", "d.swift"]),
        ])
        harness.releaseSnapshot()
        await waitUntil { !controller.isLoading && controller.snapshotReadCount == 2 && controller.entries.count == 4 }

        #expect(!controller.isLoading)
        #expect(controller.snapshotReadCount == 2)
        #expect(controller.entries.count == 4)
        #expect(harness.modeChanges == [true])
        #expect(harness.lastFrame.contains("Artifacts (4 unread / 4 total)"))
    }

    @Test
    func aStoppedControllerDoesNotLoad() async {
        let harness = ArtifactsLoadingHarness(snapshot: Self.threeFiles)
        let controller = harness.makeController()

        controller.stop()
        controller.load()

        #expect(!controller.isLoading)
        #expect(harness.frames.isEmpty)
        #expect(controller.snapshotReadCount == 0)
    }
}
