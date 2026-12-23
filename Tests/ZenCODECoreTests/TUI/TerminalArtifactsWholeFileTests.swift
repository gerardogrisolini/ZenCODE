//
//  TerminalArtifactsWholeFileTests.swift
//  ZenCODECoreTests
//
//  The whole file of the `/artifacts` panel: `F` in the detail of a file
//  switches between its changed lines and the whole file with its changes
//  highlighted, with the help of the bottom
//  border, the header, the preference that holds from one file to the next, and
//  the keys the terminal is told after a read. Every case draws into a
//  recorder, never a terminal.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - The controller

/// What the controller drew and reported, in the order it did.
@ChatSessionActor
private final class ArtifactsPanelRecorder {
    var viewport: (rows: Int, columns: Int)
    var frames: [[String]] = []
    var closed: [TerminalArtifactsPanelController.CloseReason] = []
    var modes: [Bool] = []
    /// The keys the controller routes at each report of ``modes``.
    var readerModes: [TerminalInteractiveLineReader.SubAgentDetailMode] = []
    var probe: (@ChatSessionActor () -> TerminalInteractiveLineReader.SubAgentDetailMode)?

    init(viewport: (rows: Int, columns: Int)) {
        self.viewport = viewport
    }

    /// The last frame without any styling, one line per row.
    var text: String {
        (frames.last ?? []).map(TerminalANSIText.stripANSI).joined(separator: "\n")
    }

    /// The bottom border of the last frame, without styling.
    var bottomBorder: String {
        frames.last?.last.map(TerminalANSIText.stripANSI) ?? ""
    }
}

/// The snapshot the controller reads, which a test changes between reads.
@ChatSessionActor
private final class ArtifactsSnapshotSource {
    var snapshot: ChatFileArtifactSnapshot

    init(_ snapshot: ChatFileArtifactSnapshot) {
        self.snapshot = snapshot
    }
}

/// A controller of the `/artifacts` panel drawing into a recorder.
@ChatSessionActor
private struct ArtifactsPanelRig {
    let recorder: ArtifactsPanelRecorder
    let source: ArtifactsSnapshotSource
    let controller: TerminalArtifactsPanelController

    init(_ snapshot: ChatFileArtifactSnapshot, rows: Int = 40, columns: Int = 100) {
        let recorder = ArtifactsPanelRecorder(viewport: (rows, columns))
        let source = ArtifactsSnapshotSource(snapshot)
        self.recorder = recorder
        self.source = source
        let controller = TerminalArtifactsPanelController(environment: .init(
            snapshot: { source.snapshot },
            viewport: { recorder.viewport },
            present: { recorder.frames.append($0) },
            isCancelled: { false },
            onClosed: { recorder.closed.append($0) },
            modeDidChange: { isChoosing in
                recorder.modes.append(isChoosing)
                if let probe = recorder.probe {
                    recorder.readerModes.append(probe())
                }
            },
            standardErrorIsTerminal: false,
            sleep: { try await Task.sleep(for: $0) },
            reloadInterval: .milliseconds(1),
            viewportPollInterval: .seconds(3600),
            subscribeResize: { _ in {} }
        ))
        recorder.probe = { controller.readerMode }
        self.controller = controller
    }

    /// Opens the list of the snapshot and the diff of the file focused (the last).
    func openFocusedFile() async {
        controller.open(choosing: source.snapshot)
        await controller.handle(.confirm)
    }

    /// Waits, up to a few seconds, for `condition`.
    func wait(until condition: @ChatSessionActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

@Suite
@ChatSessionActor
struct TerminalArtifactsWholeFileTests {
    typealias Controller = TerminalArtifactsPanelController
    private typealias Mode = TerminalInteractiveLineReader.SubAgentDetailMode

    /// Twenty numbered lines: `row-01` … `row-20`.
    private static let original = (1...20).map { "row-" + String(format: "%02d", $0) }.joined(separator: "\n") + "\n"

    private static func artifact(
        _ path: String = "Sources/File.swift",
        status: FileChangeArtifact.Status = .modified,
        oldText: String? = nil,
        newText: String? = nil,
        patch: String? = nil,
        explanation: String? = nil
    ) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: "/w/" + path,
            displayPath: path,
            status: status,
            additions: 1,
            deletions: status == .added ? 0 : 1,
            oldText: oldText,
            newText: newText,
            patch: patch,
            explanation: explanation
        )
    }

    /// A modified file whose only change, at line 10, leaves `row-01` and
    /// `row-20` outside the hunk of its changed lines.
    private static func longFile(_ path: String = "Sources/File.swift") -> FileChangeArtifact {
        artifact(
            path,
            oldText: original,
            newText: original.replacingOccurrences(of: "row-10\n", with: "ten\n")
        )
    }

    private static func snapshot(_ artifacts: [FileChangeArtifact], turn: UInt64 = 1) -> ChatFileArtifactSnapshot {
        ChatFileArtifactSnapshot(turns: [.init(number: turn, artifacts: artifacts)], activeTurnNumber: nil)
    }

    // MARK: - Opening

    @Test("A panel that opens on its only file offers the key at once, and Esc closes the panel")
    func theOnlyFileOffersTheKeyAtOnce() async {
        let rig = ArtifactsPanelRig(Self.snapshot([Self.longFile()]))
        let recorder = rig.recorder

        // While the panel loads nothing is shown yet: the key does nothing.
        rig.controller.load()
        #expect(rig.controller.readerMode == .list)
        await rig.controller.handle(.toggleWholeFile)
        #expect(!rig.controller.showsWholeFile)

        await rig.wait { !recorder.modes.isEmpty }
        #expect(recorder.modes == [false])
        #expect(recorder.readerModes == [.artifactDetail(showsWholeFile: false)])
        #expect(!rig.controller.returnsToList)
        #expect(recorder.bottomBorder.contains("F whole file"))
        #expect(recorder.bottomBorder.contains("Esc close"))

        await rig.controller.handle(.toggleWholeFile)
        #expect(recorder.text.contains("row-01"))
        #expect(recorder.bottomBorder.contains("F changes"))
        #expect(recorder.bottomBorder.contains("Esc close"))

        // The panel has no list to go back to.
        await rig.controller.handle(.close)
        #expect(recorder.closed == [.dismissed])
    }

    // MARK: - The view

    @Test("The diff opens on the changed lines and F switches to the whole file and back")
    func theKeySwitchesBetweenTheChangedLinesAndTheWholeFile() async {
        let rig = ArtifactsPanelRig(Self.snapshot([Self.longFile()]))
        await rig.openFocusedFile()
        let recorder = rig.recorder

        // The changed lines with their context: the line before the hunk and the end are out.
        #expect(rig.controller.readerMode == .artifactDetail(showsWholeFile: false))
        #expect(recorder.text.contains("row-07"))
        #expect(recorder.text.contains("ten"))
        #expect(!recorder.text.contains("row-01"))
        #expect(!recorder.text.contains("row-20"))
        #expect(!recorder.text.contains("turn 1 · whole file"))
        #expect(recorder.bottomBorder.contains("F whole file"))
        #expect(recorder.bottomBorder.contains("Esc back"))

        await rig.controller.handle(.toggleWholeFile)
        #expect(rig.controller.showsWholeFile)
        #expect(rig.controller.readerMode == .artifactDetail(showsWholeFile: true))
        #expect(recorder.text.contains("row-01"))
        #expect(recorder.text.contains("row-20"))
        #expect(recorder.text.contains("ten"))
        #expect(recorder.text.contains("turn 1 · whole file"))
        #expect(recorder.bottomBorder.contains("F changes"))
        #expect(!recorder.bottomBorder.contains("F whole file"))

        await rig.controller.handle(.toggleWholeFile)
        #expect(!rig.controller.showsWholeFile)
        #expect(!recorder.text.contains("row-01"))
        #expect(!recorder.text.contains("turn 1 · whole file"))
        #expect(recorder.bottomBorder.contains("F whole file"))

        // The terminal was told of the keys each time the file's diff changed them.
        #expect(recorder.readerModes == [
            .artifactDetail(showsWholeFile: false),
            .artifactDetail(showsWholeFile: true),
            .artifactDetail(showsWholeFile: false),
        ])
        #expect(recorder.modes == [false, false, false])
        rig.controller.stop()
    }

    @Test("The other view opens from its first rows")
    func theOtherViewOpensFromItsFirstRows() async {
        let rig = ArtifactsPanelRig(Self.snapshot([Self.longFile()]), rows: 12)
        await rig.openFocusedFile()
        let recorder = rig.recorder

        await rig.controller.handle(.toggleWholeFile)
        await rig.controller.handle(.bottom)
        #expect(!recorder.text.contains("row-01"))
        #expect(recorder.text.contains("row-20"))

        // Switching again does not keep the position of the view left.
        await rig.controller.handle(.toggleWholeFile)
        await rig.controller.handle(.toggleWholeFile)
        #expect(recorder.text.contains("row-01"))
        #expect(!recorder.text.contains("row-20"))
        rig.controller.stop()
    }

    @Test("The switch draws the diff once per view and width, not once per frame")
    func theViewsAreRenderedOncePerChange() async {
        let rig = ArtifactsPanelRig(Self.snapshot([Self.longFile()]), rows: 12)
        await rig.openFocusedFile()
        #expect(rig.controller.diffRenderCount == 1)

        await rig.controller.handle(.toggleWholeFile)
        #expect(rig.controller.diffRenderCount == 2)
        await rig.controller.handle(.scrollDown)
        await rig.controller.handle(.pageDown)
        #expect(rig.controller.diffRenderCount == 2)

        rig.controller.redraw()
        #expect(rig.controller.diffRenderCount == 2)
        rig.controller.stop()
    }

    @Test("The file of a turn, which keeps only its patch, is read again when F asks for the whole file")
    func theFileOfATurnIsReadAgain() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("File.swift")
        let edited = Self.original.replacingOccurrences(of: "row-10\n", with: "ten\n")
        try Self.original.write(to: file, atomically: true, encoding: .utf8)
        let tracker = TurnFileChangeTracker(baseDirectoryURL: directory)
        await tracker.captureBaselineIfNeeded(for: ToolRequest(name: "local.edit", arguments: ["path": .string("File.swift")]))
        try edited.write(to: file, atomically: true, encoding: .utf8)
        let summary = try #require(await tracker.makeSummary())

        let rig = ArtifactsPanelRig(Self.snapshot(
            FileChangeArtifactMapper.artifacts(from: summary, workingDirectory: directory)
        ))
        await rig.openFocusedFile()
        let recorder = rig.recorder
        #expect(recorder.bottomBorder.contains("F whole file"))
        #expect(!recorder.text.contains("row-01"))

        await rig.controller.handle(.toggleWholeFile)
        for line in ["row-01", "row-10", "ten", "row-20", "turn 1 · whole file"] {
            #expect(recorder.text.contains(line), "\(line)")
        }
        await rig.controller.handle(.toggleWholeFile)
        #expect(!recorder.text.contains("row-01"))

        // After a later change of the same lines F shows the file as it is now.
        try Self.original.write(to: file, atomically: true, encoding: .utf8)
        await rig.controller.handle(.toggleWholeFile)
        #expect(recorder.text.contains("row-01"))
        #expect(!recorder.text.contains("ten"))
        rig.controller.stop()
    }

    @Test("F is there for every file, also one with nothing to read")
    func theKeyIsThereForEveryFile() async {
        let artifacts = [
            Self.artifact(status: .added, newText: Self.original),
            Self.artifact(status: .deleted, oldText: Self.original),
            Self.artifact(patch: "@@ -1 +1 @@\n-row-01\n+one\n", explanation: "Diff truncated"),
            Self.artifact(oldText: "a\nb\nc\n", newText: "a\nB\nc\n"),
        ]
        for artifact in artifacts {
            let rig = ArtifactsPanelRig(Self.snapshot([artifact]))
            await rig.openFocusedFile()
            #expect(rig.recorder.bottomBorder.contains("F whole file"))
            await rig.controller.handle(.toggleWholeFile)
            #expect(rig.recorder.bottomBorder.contains("F changes"))
            #expect(!rig.recorder.text.contains(Controller.noDiffRow))
            rig.controller.stop()
        }
    }

    @Test("The key does nothing in the list")
    func theKeyDoesNothingInTheList() async {
        let rig = ArtifactsPanelRig(Self.snapshot([Self.longFile("A.swift"), Self.longFile("B.swift")]))
        rig.controller.open(choosing: rig.source.snapshot)
        let framesBefore = rig.recorder.frames.count

        await rig.controller.handle(.toggleWholeFile)
        #expect(!rig.controller.showsWholeFile)
        #expect(rig.controller.readerMode == .list)
        #expect(rig.recorder.frames.count == framesBefore)
        rig.controller.stop()
    }

    // MARK: - The preference

    @Test("The whole-file choice holds from one file to the next")
    func theChoiceHoldsFromOneFileToTheNext() async {
        let rig = ArtifactsPanelRig(Self.snapshot([Self.longFile("A.swift"), Self.longFile("B.swift")]))
        let recorder = rig.recorder
        rig.controller.open(choosing: rig.source.snapshot)

        await rig.controller.handle(.confirm)
        #expect(rig.controller.readerMode == .artifactDetail(showsWholeFile: false))
        await rig.controller.handle(.toggleWholeFile)
        #expect(recorder.text.contains("row-01"))

        // Back to the list and on to another file: it opens as the whole file.
        await rig.controller.handle(.close)
        await rig.controller.handle(.focusPrevious)
        await rig.controller.handle(.confirm)
        #expect(rig.controller.readerMode == .artifactDetail(showsWholeFile: true))
        #expect(recorder.text.contains("row-01"))
        #expect(recorder.text.contains("turn 1 · whole file"))
        #expect(recorder.bottomBorder.contains("F changes"))
        rig.controller.stop()
    }

    // MARK: - Reads

    @Test("A read that leaves the keys as they were tells the terminal nothing")
    func aReadThatKeepsTheKeysIsNotReported() async {
        let rig = ArtifactsPanelRig(Self.snapshot([Self.longFile()]))
        await rig.openFocusedFile()
        await rig.controller.handle(.toggleWholeFile)
        let reported = rig.recorder.readerModes.count
        let framesBefore = rig.recorder.frames.count

        // Every read that is applied draws the panel again.
        rig.controller.reload()
        await rig.wait { rig.recorder.frames.count > framesBefore }
        #expect(rig.recorder.frames.count > framesBefore)
        #expect(rig.recorder.readerModes.count == reported)
        #expect(rig.controller.showsWholeFile)
        #expect(rig.recorder.text.contains("row-01"))
        rig.controller.stop()
    }

    // MARK: - Rows

    @Test("The header says whole file after the turn, and the body is the whole file with its changes marked")
    func theRowsOfTheWholeFile() {
        let entry = Controller.Entry(
            id: "1:/w/Sources/File.swift",
            turnNumber: 1,
            isInProgress: false,
            artifact: Self.longFile()
        )
        let inProgress = Controller.Entry(
            id: "2:/w/Sources/File.swift",
            turnNumber: 2,
            isInProgress: true,
            artifact: Self.longFile()
        )

        let plain = Controller.headerRows(entry, width: 60, standardErrorIsTerminal: false)
        #expect(plain[1] == "turn 1")
        let whole = Controller.headerRows(entry, width: 60, showsWholeFile: true, standardErrorIsTerminal: false)
        #expect(whole[0] == plain[0])
        #expect(whole[1] == "turn 1 · whole file")
        #expect(Controller.headerRows(inProgress, width: 60, showsWholeFile: true, standardErrorIsTerminal: false)[1]
            == "turn 2 · in progress · whole file")

        let styled = Controller.headerRows(entry, width: 60, showsWholeFile: true, standardErrorIsTerminal: true)
        #expect(TerminalANSIText.stripANSI(styled[1]) == "turn 1 · whole file")

        let changes = Controller.bodyRows(entry.artifact, width: 60, standardErrorIsTerminal: false)
            .map(TerminalANSIText.stripANSI).joined(separator: "\n")
        let file = Controller.bodyRows(entry.artifact, width: 60, showsWholeFile: true, standardErrorIsTerminal: false)
            .map(TerminalANSIText.stripANSI).joined(separator: "\n")
        #expect(!changes.contains("row-01"))
        for line in ["row-01", "row-09", "ten", "row-10", "row-11", "row-20"] {
            #expect(file.contains(line), "\(line)")
        }
        // The changed lines are the same lines inside the whole file.
        #expect(file.split(separator: "\n").count > changes.split(separator: "\n").count)
    }

    @Test("A binary file says so, whatever the view")
    func binaryFilesIgnoreTheView() {
        let binary = FileChangeArtifact(
            absolutePath: "/w/logo.png",
            displayPath: "logo.png",
            status: .modified,
            hasLineCounts: false,
            isBinary: true
        )
        #expect(Controller.bodyRows(binary, width: 40, showsWholeFile: true, standardErrorIsTerminal: false)
            == [Controller.binaryRow])
    }
}
