//
//  TerminalPrimaryScreenFullScreenModalTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
import Synchronization
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The full-screen modal of the primary screen (the `/subagent`,
/// `/artifacts` and `/tools logs` panels): drawn on the alternate screen, so
/// that a resize never reflows it into the transcript, with the main screen
/// anchored again only when it ends after a resize.
@Suite
struct TerminalPrimaryScreenFullScreenModalTests {
    private static let enterAlternate = "\u{1B}[?1049h"
    private static let leaveAlternate = "\u{1B}[?1049l"
    private static let cursorQuery = "\u{1B}[6n"

    /// Everything the screen writes, taken by the test step by step.
    private final class Recorder: Sendable {
        private let text = Mutex("")
        func append(_ value: String) { text.withLock { $0 += value } }
        func take() -> String { text.withLock { value in defer { value = "" }; return value } }
        var current: String { text.withLock { $0 } }
    }

    /// The physical resize generation the screen reads.
    private final class Generation: Sendable {
        private let value = Mutex<UInt64>(0)
        var current: UInt64 { value.withLock { $0 } }
        func bump() { value.withLock { $0 &+= 1 } }
    }

    private struct Harness {
        let screen: TerminalPrimaryScreen
        let reports: TerminalCursorReport
        let recorder: Recorder
        let generation: Generation
    }

    /// A screen installed with the hidden footer, as a panel opens on it.
    private static func makeHarness(rows: Int = 30, columns: Int = 100) -> Harness {
        let recorder = Recorder()
        let generation = Generation()
        let reports = TerminalCursorReport()
        let screen = TerminalPrimaryScreen(
            reports: reports,
            resizeGeneration: { generation.current },
            output: { recorder.append($0) }
        )
        screen.commitFooter(geometry: .init(rows: rows, columns: columns), reservedRows: 0, sequence: "")
        _ = recorder.take()
        return Harness(screen: screen, reports: reports, recorder: recorder, generation: generation)
    }

    private static func panel(_ title: String = "Panel") -> TerminalDialogPresentation {
        TerminalDialogPresentation(prompt: "╭─ \(title) ─╮\n│ row │\n╰─────╯")
    }

    @Test
    func theFirstFrameEntersTheAlternateScreenWithTheWholeViewport() {
        let harness = Self.makeHarness()
        let id = harness.screen.beginFullScreenModal()
        let viewport = harness.screen.dialogViewport(for: id)
        #expect(viewport.rows == 30)
        #expect(viewport.columns == 100)

        harness.screen.updateDialog(id, value: Self.panel())
        let written = harness.recorder.take()
        #expect(written.hasPrefix(Self.enterAlternate))
        #expect(written.contains("Panel"))
        #expect(!written.contains(Self.cursorQuery))

        harness.screen.endModal(id)
    }

    @Test
    func outputAndResizesStayOffTheHiddenMainScreen() {
        let harness = Self.makeHarness()
        let id = harness.screen.beginFullScreenModal()
        harness.screen.updateDialog(id, value: Self.panel())
        _ = harness.recorder.take()

        #expect(harness.screen.append("held transcript\n") == nil)
        #expect(harness.screen.validReceipt == nil)
        #expect(harness.recorder.take().isEmpty)

        harness.generation.bump()
        harness.screen.commitFooter(
            geometry: .init(rows: 24, columns: 80), reservedRows: 0, sequence: "", rebuild: true
        )
        let written = harness.recorder.take()
        #expect(written.contains("Panel"))
        #expect(!written.contains(Self.cursorQuery))
        #expect(!written.contains("held transcript"))
        #expect(!written.contains(Self.leaveAlternate))
        let viewport = harness.screen.dialogViewport(for: id)
        #expect(viewport.rows == 24)
        #expect(viewport.columns == 80)

        harness.screen.stop()
    }

    @Test
    func endingWithoutAResizeRedrawsTheMainScreenAndWritesTheHeldOutput() {
        let harness = Self.makeHarness()
        let id = harness.screen.beginFullScreenModal()
        harness.screen.updateDialog(id, value: Self.panel())
        _ = harness.screen.append("held transcript\n")
        _ = harness.recorder.take()

        harness.screen.endModal(id)
        let written = harness.recorder.take()
        #expect(written.hasPrefix(Self.leaveAlternate))
        #expect(written.contains("\u{1B}[1;29r"))
        #expect(written.contains("held transcript"))
        #expect(!written.contains(Self.cursorQuery))
        #expect(harness.screen.validReceipt != nil)
    }

    @Test
    func endingAfterAResizeAnchorsTheMainScreenBeforeWritingTheHeldOutput() async throws {
        let harness = Self.makeHarness()
        let id = harness.screen.beginFullScreenModal()
        harness.screen.updateDialog(id, value: Self.panel())
        harness.generation.bump()
        harness.screen.commitFooter(
            geometry: .init(rows: 30, columns: 80), reservedRows: 0, sequence: "", rebuild: true
        )
        _ = harness.screen.append("held transcript\n")
        _ = harness.recorder.take()

        harness.screen.endModal(id)
        let written = harness.recorder.take()
        #expect(written.hasPrefix(Self.leaveAlternate + Self.cursorQuery))
        #expect(!written.contains("held transcript"))

        // The main screen has nothing below its parked cursor: the report
        // marks where its chrome starts.
        for byte in Array("\u{1B}[30;1R".utf8) { _ = harness.reports.consume(byte) }
        try await Self.waitUntil { harness.recorder.current.contains("held transcript") }
        #expect(harness.screen.validReceipt != nil)
        harness.screen.stop()
    }

    @Test
    func theAlternateScreenIsEnteredOnlyOnceTheMainScreenIsAnchored() async throws {
        let harness = Self.makeHarness()
        harness.generation.bump()
        let id = harness.screen.beginFullScreenModal()
        harness.screen.updateDialog(id, value: Self.panel())
        #expect(harness.recorder.take().isEmpty)

        harness.screen.commitFooter(
            geometry: .init(rows: 30, columns: 100), reservedRows: 0, sequence: "", rebuild: true
        )
        let query = harness.recorder.take()
        #expect(query.contains(Self.cursorQuery))
        #expect(!query.contains(Self.enterAlternate))

        for byte in Array("\u{1B}[30;1R".utf8) { _ = harness.reports.consume(byte) }
        try await Self.waitUntil { harness.recorder.current.contains(Self.enterAlternate) }
        #expect(harness.recorder.current.contains("Panel"))
        harness.screen.endModal(id)
    }

    @Test
    func theLayoutNoticeIsWrittenOnTheMainScreen() {
        let harness = Self.makeHarness()
        let id = harness.screen.beginFullScreenModal()
        harness.screen.updateDialog(id, value: Self.panel())
        _ = harness.recorder.take()

        harness.screen.enterAppendOnly(reason: "test")
        let written = harness.recorder.take()
        #expect(written.hasPrefix(Self.leaveAlternate))
        #expect(written.contains("Terminal layout disabled (test)"))
        harness.screen.endModal(id)
        #expect(harness.recorder.take().isEmpty)
    }

    @Test
    func aTerminationLeavesTheAlternateScreenFirst() {
        let sequence = TerminalSignalRestoration.resetSequence(
            for: .init(primaryScreen: true, alternateScreen: true)
        )
        #expect(sequence.hasPrefix(TerminalSignalRestoration.alternateScreenReset))
        #expect(sequence.contains(TerminalSignalRestoration.screenModesReset))
        #expect(!TerminalSignalRestoration.resetSequence(for: .init(primaryScreen: true))
            .contains(TerminalSignalRestoration.alternateScreenReset))
    }

    private static func waitUntil(_ condition: @escaping @Sendable () -> Bool) async throws {
        var attempts = 0
        while !condition(), attempts < 200 {
            attempts += 1
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
