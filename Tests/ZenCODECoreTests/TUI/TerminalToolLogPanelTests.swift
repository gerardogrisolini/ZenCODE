import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Everything a `TerminalToolLogPanelController` draws through, faked: the
/// frames, mode changes, and closings it reports. Nothing touches the terminal
/// or a runner's history.
@ChatSessionActor
private final class ToolLogPanelHarness {
    static let columns = 100
    static let rows = 24

    private(set) var frames: [[String]] = []
    private(set) var modeChanges: [Bool] = []
    private(set) var closeReasons: [TerminalToolLogPanelController.CloseReason] = []
    private(set) var loadFailureCount = 0

    func makeController(rows: Int = ToolLogPanelHarness.rows) -> TerminalToolLogPanelController {
        TerminalToolLogPanelController(environment: .init(
            viewport: { (rows: rows, columns: Self.columns) },
            present: { [self] lines in frames.append(lines) },
            isCancelled: { false },
            onClosed: { [self] reason in closeReasons.append(reason) },
            modeDidChange: { [self] isChoosing in modeChanges.append(isChoosing) },
            loadDidFail: { [self] in loadFailureCount += 1 },
            standardErrorIsTerminal: false,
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

/// Whether a read of the records reached a point: its cancellation, or its end.
private actor ToolLogReadProbe {
    private(set) var wasMarked = false

    func mark() {
        wasMarked = true
    }
}

private extension TerminalToolLogRecord {
    /// A record as a panel test needs it: a title and a detail, with a time
    /// and an outcome (completed) unless the test says otherwise. The title
    /// is whatever the test draws; it need not be the one of a real call.
    static func fixture(
        title: String,
        detail: String,
        time: String = "2026-11-09 10:00:00",
        tool: String? = nil,
        parameter: String? = nil,
        callCompleted: Bool = true
    ) -> TerminalToolLogRecord {
        TerminalToolLogRecord(
            title: title,
            detail: detail,
            time: time,
            tool: tool,
            parameter: parameter,
            callCompleted: callCompleted
        )
    }
}

@ChatSessionActor
@Suite("Terminal tool logs panel")
struct TerminalToolLogPanelTests {
    private static let records = [
        TerminalToolLogRecord.fixture(
            title: "2026-11-09 10:03:00 shell completed 12 ms",
            detail: "Tool: shell\nStatus: completed"
        ),
        TerminalToolLogRecord.fixture(
            title: "2026-11-09 10:02:00 file.read failed 3 ms",
            detail: "{\n  \"tool\": \"file.read\",\n  \"status\": \"failed\"\n}"
        ),
        TerminalToolLogRecord.fixture(title: "2026-11-09 10:01:00 web.fetch completed 1.2 s", detail: ""),
    ]

    private func choiceTitles(_ controller: TerminalToolLogPanelController) -> [String] {
        guard case let .choosing(choices, _) = controller.panel.mode else { return [] }
        return choices.map(\.title)
    }

    private func focusedIndex(_ controller: TerminalToolLogPanelController) -> Int? {
        guard case let .choosing(_, focusedIndex) = controller.panel.mode else { return nil }
        return focusedIndex
    }

    /// Waits, boundedly, for the background read of `load(_:)` to be applied.
    private func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0 ..< 2_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Loading

    @Test
    func theLoadingRowIsDrawnAtOnceThenTheReadRecordsReplaceIt() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }
        let (reads, release) = AsyncStream<[TerminalToolLogRecord]>.makeStream()

        controller.load {
            for await records in reads { return records }
            return []
        }

        #expect(controller.isLoading)
        #expect(harness.lastFrame.contains(TerminalToolLogPanelController.loadingRow))
        #expect(harness.lastFrame.contains("Tool logs"))
        #expect(harness.lastFrame.contains("Esc close"))

        // Nothing to choose or scroll while the records are read.
        let frames = harness.frames.count
        await controller.handle(.focusNext)
        await controller.handle(.confirm)
        await controller.handle(.pageDown)
        #expect(harness.frames.count == frames)
        #expect(controller.isLoading)
        #expect(harness.modeChanges.isEmpty)

        release.yield(Self.records)
        await waitUntil { !controller.isLoading }

        #expect(!controller.isLoading)
        #expect(choiceTitles(controller) == Self.records.reversed().map(\.title))
        #expect(focusedIndex(controller) == 2)
        #expect(controller.returnsToList)
        #expect(harness.modeChanges == [true])
        #expect(!harness.lastFrame.contains(TerminalToolLogPanelController.loadingRow))
        #expect(harness.lastFrame.contains("Enter open"))
        #expect(harness.loadFailureCount == 0)
    }

    @Test
    func aSingleReadRecordOpensItsDetail() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }
        let record = Self.records[0]

        controller.load { [record] }
        await waitUntil { !controller.isLoading }

        #expect(controller.shownIndex == 0)
        #expect(!controller.returnsToList)
        #expect(harness.modeChanges == [false])
        #expect(harness.lastFrame.contains("Status: completed"))
    }

    @Test
    func anEmptyReadIsReportedAndAReadThatEndsAfterTheStopReportsNothing() async {
        let empty = ToolLogPanelHarness()
        let emptyController = empty.makeController()
        defer { emptyController.stop() }
        emptyController.load { [] }
        await waitUntil { !emptyController.isLoading }
        #expect(empty.loadFailureCount == 1)
        #expect(empty.closeReasons.isEmpty)
        #expect(empty.modeChanges.isEmpty)

        // A read that ends after `stop()` reports nothing and opens nothing.
        let stopped = ToolLogPanelHarness()
        let stoppedController = stopped.makeController()
        let ended = ToolLogReadProbe()
        let records = Self.records
        stoppedController.load {
            await ended.mark()
            return records
        }
        let readTask = stoppedController.loadTask
        stoppedController.stop()
        // The read runs to its end though it was cancelled; the task ends
        // once it has dropped the records.
        await readTask?.value
        #expect(await ended.wasMarked)
        #expect(stopped.loadFailureCount == 0)
        #expect(stopped.closeReasons.isEmpty)
        #expect(stopped.modeChanges.isEmpty)
        #expect(stoppedController.records.isEmpty)
    }

    @Test
    func escWhileLoadingClosesThePanelAndCancelsTheRead() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        let probe = ToolLogReadProbe()
        let records = Self.records

        controller.load {
            do {
                try await Task.sleep(for: .seconds(3600))
            } catch {
                await probe.mark()
            }
            return records
        }
        await controller.handle(.close)
        await waitUntil { await probe.wasMarked }

        #expect(await probe.wasMarked)
        #expect(controller.isStopped)
        #expect(!controller.isLoading)
        #expect(harness.closeReasons == [.dismissed])
        #expect(harness.loadFailureCount == 0)
        #expect(harness.modeChanges.isEmpty)
    }

    @Test
    func qWhileLoadingClosesThePanel() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        let records = Self.records

        controller.load {
            try? await Task.sleep(for: .seconds(3600))
            return records
        }
        await controller.handle(.closeList)

        #expect(controller.isStopped)
        #expect(harness.closeReasons == [.dismissed])
    }

    // MARK: Navigation

    @Test
    func listOpensOnTheNewestRecordAtTheBottomAndEnterShowsItsDetail() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(Self.records)

        #expect(choiceTitles(controller) == Self.records.reversed().map(\.title))
        #expect(focusedIndex(controller) == 2)
        #expect(controller.returnsToList)
        for record in Self.records {
            #expect(harness.lastFrame.contains(record.title))
        }
        #expect(harness.lastFrame.contains("Tool logs"))
        #expect(harness.lastFrame.contains("Enter open"))

        await controller.handle(.confirm)

        #expect(controller.shownIndex == 2)
        #expect(harness.modeChanges == [false])
        #expect(harness.lastFrame.contains(Self.records[0].title))
        #expect(harness.lastFrame.contains("Record 3 of 3"))
        #expect(harness.lastFrame.contains("Status: completed"))
        #expect(harness.lastFrame.contains("Esc back"))
    }

    @Test
    func escGoesBackToTheListOnTheRecordThenClosesIt() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(Self.records)
        await controller.handle(.focusPrevious)
        await controller.handle(.confirm)
        #expect(harness.lastFrame.contains("  \"tool\": \"file.read\","))
        await controller.handle(.close)

        #expect(controller.shownIndex == nil)
        #expect(focusedIndex(controller) == 1)
        #expect(harness.modeChanges == [false, true])
        #expect(harness.closeReasons.isEmpty)

        await controller.handle(.close)

        #expect(harness.closeReasons == [.dismissed])
        #expect(controller.isStopped)
    }

    @Test
    func theListsQIsIgnoredInADetailAndClosesTheList() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(Self.records)
        await controller.handle(.confirm)
        await controller.handle(.closeList)

        #expect(controller.shownIndex == 2)
        #expect(harness.closeReasons.isEmpty)

        await controller.handle(.close)
        await controller.handle(.closeList)

        #expect(harness.closeReasons == [.dismissed])
    }

    @Test
    func theOnlyRecordOpensItsDetailAndEscClosesThePanel() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open([Self.records[0]])

        #expect(controller.shownIndex == 0)
        #expect(!controller.returnsToList)
        #expect(harness.lastFrame.contains("Status: completed"))
        #expect(harness.lastFrame.contains("Esc close"))

        await controller.handle(.close)

        #expect(harness.closeReasons == [.dismissed])
    }

    @Test
    func aStoppedControllerDrawsAndReportsNothing() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        controller.open(Self.records)
        controller.stop()
        let frames = harness.frames.count

        await controller.handle(.confirm)
        await controller.handle(.close)
        controller.redraw()

        #expect(harness.frames.count == frames)
        #expect(harness.modeChanges.isEmpty)
        #expect(harness.closeReasons.isEmpty)
    }

    @Test
    func aDetailScrollsAndIsRenderedOncePerWidth() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }
        let detail = (1...60).map { "line \($0)" }.joined(separator: "\n")

        controller.open([TerminalToolLogRecord.fixture(title: "long", detail: detail)])
        #expect(harness.lastFrame.contains("line 1\n") || harness.lastFrame.contains("line 1 "))
        #expect(!harness.lastFrame.contains("line 60"))

        await controller.handle(.bottom)
        #expect(harness.lastFrame.contains("line 60"))
        #expect(!harness.lastFrame.contains("line 1 "))

        await controller.handle(.top)
        #expect(harness.lastFrame.contains("line 2"))
        #expect(controller.detailRenderCount == 1)
        #expect(harness.frames.allSatisfy { $0.count == ToolLogPanelHarness.rows })
    }

    // MARK: Rows

    @Test
    func aScrollableListKeepsOneBlankRowBetweenRecords() async throws {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController(rows: 5)
        defer { controller.stop() }

        controller.open(Self.records)

        let bottom = try #require(harness.frames.last).map(TerminalANSIText.stripANSI)
        #expect(bottom.count == 5)
        #expect(bottom[1].contains(Self.records[1].title))
        #expect(bottom[2] == "│" + String(repeating: " ", count: ToolLogPanelHarness.columns - 2) + "│")
        #expect(bottom[3].contains("▸ " + Self.records[0].title))
        #expect(bottom[4].contains("2–3/3"))

        await controller.handle(.focusPrevious)
        await controller.handle(.focusPrevious)

        let top = try #require(harness.frames.last).map(TerminalANSIText.stripANSI)
        #expect(top.count == 5)
        #expect(top[1].contains("▸ " + Self.records[2].title))
        #expect(top[2] == bottom[2])
        #expect(top[3].contains(Self.records[1].title))
        #expect(top[4].contains("1–2/3"))
    }

    @Test
    func aDetailIsWrappedKeepingIndentationAndBlankLines() {
        let record = TerminalToolLogRecord.fixture(
            title: "t",
            detail: "first\n\n  indented " + String(repeating: "word ", count: 12) + "\nlast"
        )

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 20, standardErrorIsTerminal: false)

        #expect(rows.first == "first")
        #expect(rows[1].isEmpty)
        #expect(rows[2].hasPrefix("  indented"))
        #expect(rows.last == "last")
        #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) <= 20 })
        #expect(rows.count > 5)
    }

    @Test
    func aRecordWithoutDetailSaysSo() {
        for detail in ["", " \n  "] {
            let record = TerminalToolLogRecord.fixture(title: "t", detail: detail)
            #expect(TerminalToolLogPanelController.bodyRows(record, width: 40, standardErrorIsTerminal: false)
                == [TerminalToolLogPanelController.noDetailRow])
            #expect(TerminalToolLogPanelController.bodyRows(record, width: 40, standardErrorIsTerminal: true)
                == [TerminalToolLogPanelController.noDetailRow])
        }
    }

    @Test
    func onATerminalTheListColorsTheTimeToolAndParameter() {
        let tool = TerminalStyle.Tool.title + "local.read" + TerminalStyle.reset
        let parameter = TerminalStyle.Tool.value + "Docs/security.md" + TerminalStyle.reset
        let reset = TerminalStyle.reset
        let time = "2026-12-04 08:50:45"
        let grayTime = TerminalStyle.Text.muted + time + reset
        let succeeded = TerminalToolLogRecord.succeededMarker
        let failed = TerminalToolLogRecord.failedMarker
        let records = [
            TerminalToolLogRecord.fixture(
                title: "\(succeeded) \(time) · local.read · Docs/security.md · 235 ms",
                detail: "d",
                time: time,
                tool: "local.read",
                parameter: "Docs/security.md",
                callCompleted: true
            ),
            // A title that does not open with its time: the marker and the
            // tool share the first part.
            TerminalToolLogRecord.fixture(
                title: "\(failed) local.read · Docs/security.md",
                detail: "d",
                tool: "local.read",
                parameter: "Docs/security.md",
                callCompleted: false
            ),
            TerminalToolLogRecord.fixture(
                title: "\(succeeded) local.read",
                detail: "d",
                tool: "local.read",
                callCompleted: true
            ),
            // A title without the marker of its outcome: the rest of the
            // styling is the same.
            TerminalToolLogRecord.fixture(title: "local.read · unknown status", detail: "d", tool: "local.read"),
            TerminalToolLogRecord.fixture(title: "\(time) · incomplete record", detail: "d", time: time),
            // A title cut before its tool ends: no part of it is the tool.
            TerminalToolLogRecord.fixture(title: "\(time) · local.re…", detail: "d", time: time, tool: "local.read"),
            TerminalToolLogRecord.fixture(
                title: "\(failed) local.re…",
                detail: "d",
                tool: "local.read",
                callCompleted: false
            ),
            // A parameter that holds the separator is colored whole.
            TerminalToolLogRecord.fixture(
                title: "local.exec · echo a · b · 3 ms",
                detail: "d",
                tool: "local.exec",
                parameter: "echo a · b"
            ),
            // A title cut inside its parameter colors it up to the cut.
            TerminalToolLogRecord.fixture(
                title: "local.exec · echo abc…",
                detail: "d",
                tool: "local.exec",
                parameter: "echo abcdef"
            ),
        ]
        let exec = TerminalStyle.Tool.title + "local.exec" + TerminalStyle.reset
        let succeededDot = TerminalStyle.Status.toolLogSucceeded + succeeded + reset
        let failedDot = TerminalStyle.Status.toolLogFailed + failed + reset

        let styled = TerminalToolLogPanelController.choiceEntries(records, standardErrorIsTerminal: true).map(\.title)
        let plain = TerminalToolLogPanelController.choiceEntries(records, standardErrorIsTerminal: false).map(\.title)

        // Every entry opens with a reset: the accent of the focused entry
        // colors its `▸` alone, never the time.
        #expect(styled.allSatisfy { $0.hasPrefix(reset) })
        let titles = styled.map { String($0.dropFirst(reset.count)) }
        #expect(titles[0] == "\(succeededDot) \(grayTime) · \(tool) · \(parameter) · 235 ms")
        #expect(titles[1] == "\(failedDot) \(tool) · \(parameter)")
        #expect(titles[2] == "\(succeededDot) \(tool)")
        #expect(titles[3] == "\(tool) · unknown status")
        #expect(titles[4] == "\(grayTime) · incomplete record")
        #expect(titles[5] == "\(grayTime) · local.re…")
        #expect(titles[6] == "\(failedDot) local.re…")
        #expect(titles[7] == "\(exec) · \(TerminalStyle.Tool.value)echo a · b\(reset) · 3 ms")
        #expect(titles[8] == "\(exec) · \(TerminalStyle.Tool.value)echo abc…\(reset)")
        #expect(plain == records.map(\.title))
        #expect(styled.map(TerminalANSIText.stripANSI) == plain)
        // The detail keeps its existing styling: the timestamp is not muted.
        let header = TerminalToolLogPanelController.headerRows(
            records[0],
            position: 1,
            count: 4,
            width: 80,
            standardErrorIsTerminal: true
        )
        #expect(header.first == "\(succeededDot) \(time) · \(tool) · \(parameter) · 235 ms")
    }

    @Test
    func theListStopsTheFocusAtTheLastRecordInsteadOfWrappingToTheFirst() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(Self.records)

        await controller.handle(.focusPrevious)
        #expect(focusedIndex(controller) == 1)

        // More keys than records: the focus ends on the last one, and stays there.
        for action in [TerminalSubAgentDetailAction.focusNext, .scrollDown, .focusNext, .scrollDown, .focusNext] {
            await controller.handle(action)
        }
        #expect(focusedIndex(controller) == Self.records.count - 1)

        // Past the end a key is ignored: no frame is drawn.
        let frames = harness.frames.count
        for action in [TerminalSubAgentDetailAction.focusNext, .scrollDown] {
            await controller.handle(action)
            #expect(focusedIndex(controller) == Self.records.count - 1)
        }
        #expect(harness.frames.count == frames)

        // Enter opens the last record, which Esc goes back to.
        await controller.handle(.confirm)
        #expect(controller.shownIndex == Self.records.count - 1)
        await controller.handle(.close)
        #expect(focusedIndex(controller) == Self.records.count - 1)
    }

    @Test
    func theListStopsTheFocusAtTheFirstRecordInsteadOfWrappingToTheLast() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(Self.records)
        await controller.handle(.focusPrevious)
        await controller.handle(.scrollUp)
        #expect(focusedIndex(controller) == 0)

        // On the first record nothing moves and nothing is drawn.
        let frames = harness.frames.count
        for action in [TerminalSubAgentDetailAction.focusPrevious, .scrollUp, .focusPrevious, .scrollUp] {
            await controller.handle(action)
            #expect(focusedIndex(controller) == 0)
        }
        #expect(harness.frames.count == frames)

        // The keys still move the focus between the ends, one record at a time.
        await controller.handle(.scrollDown)
        #expect(focusedIndex(controller) == 1)
        await controller.handle(.focusPrevious)
        #expect(focusedIndex(controller) == 0)
        await controller.handle(.scrollUp)
        #expect(focusedIndex(controller) == 0)
        #expect(harness.frames.count == frames + 2)
    }

    @Test
    func theListWithTwoRecordsStopsAtBothEnds() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }
        controller.open(Array(Self.records.prefix(2)))

        #expect(focusedIndex(controller) == 1)
        await controller.handle(.focusPrevious)
        #expect(focusedIndex(controller) == 0)
        await controller.handle(.focusNext)
        await controller.handle(.focusNext)
        #expect(focusedIndex(controller) == 1)
        await controller.handle(.scrollUp)
        await controller.handle(.scrollUp)
        #expect(focusedIndex(controller) == 0)
    }

    @Test
    func onATerminalTheDetailHighlightsItsJSONAndTheLabelsOfItsMetadata() {
        let palette = TerminalMarkdownPalette.detected
        let record = TerminalToolLogRecord.fixture(
            title: "t",
            detail: "Time: 2026-12-04 08:50:45\nSource: test\n\n{\n  \"durationMilliseconds\" : 235,\n  \"tool\" : \"local.read\"\n}"
        )

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: true)

        #expect(rows.map(TerminalANSIText.stripANSI)
            == TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: false))
        #expect(rows[0] == "\(palette.syntaxProperty)Time:\(TerminalStyle.reset) 2026-12-04 08:50:45")
        #expect(rows[1].hasPrefix("\(palette.syntaxProperty)Source:"))
        #expect(rows[4].contains("\(palette.syntaxProperty)\"durationMilliseconds\""))
        #expect(rows[4].contains("\(palette.syntaxNumber)235"))
        #expect(rows[5].contains("\(palette.syntaxProperty)\"tool\""))
        #expect(rows[5].contains("\(palette.syntaxString)\"local.read\""))
    }

    @Test
    func onATerminalABodyThatIsNotJSONIsDrawnAsItIs() {
        let record = TerminalToolLogRecord.fixture(
            title: "t",
            detail: "Source: test\n\nplain text, not JSON"
        )

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: true)

        #expect(rows.last == "plain text, not JSON")
    }

    // MARK: A failed call

    /// The record of a failed `local.exec` as the history keeps it: its
    /// `errorDescription` holds the description of the error, and nothing else
    /// of the call's output.
    private static func failedExecRecord() -> TerminalToolLogRecord {
        let entry = ToolCallHistory.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "model"),
            sessionID: "terminal-\(UUID().uuidString)",
            rootSessionID: nil,
            toolCall: DirectAgentToolCall(
                id: "call_1",
                name: "local.exec",
                argumentsObject: ["command": "swift build"],
                argumentsJSON: "{\"command\":\"swift build\"}"
            ),
            workingDirectory: URL(fileURLWithPath: "/work"),
            result: DirectAgentToolResult(
                output: "exit_code: 1\nstderr:\nerror: boom\n",
                summary: "exit_code: 1",
                status: .completed
            ),
            duration: .milliseconds(42),
            error: nil
        )
        return TerminalToolLogRecord(entry: entry, timeZone: TimeZone(identifier: "UTC") ?? .current)
    }

    @Test
    func theDetailOfAFailedCallShowsTheDescriptionOfItsErrorAndNoResultSection() {
        let record = Self.failedExecRecord()

        for isTerminal in [false, true] {
            let rows = TerminalToolLogPanelController
                .bodyRows(record, width: 100, standardErrorIsTerminal: isTerminal)
                .map(TerminalANSIText.stripANSI)
            #expect(rows.contains { $0.contains("\"errorDescription\" : \"exit_code: 1\\nstderr:\\nerror: boom\"") })
            #expect(rows.contains { $0.contains("\"summary\" : \"exit_code: 1\"") })
            #expect(!rows.contains { $0.contains("Result:") })
        }
    }

    @Test
    func thePanelDrawsTheDetailOfAFailedCallWithoutReadingAnything() {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open([Self.failedExecRecord()])

        #expect(harness.lastFrame.contains("error: boom"))
        #expect(!harness.lastFrame.contains("Result:"))
        #expect(harness.frames.count == 1)
    }

    @Test
    func aLongTitleIsWrappedInTheHeaderAboveItsPlace() {
        let record = TerminalToolLogRecord.fixture(title: String(repeating: "title ", count: 10), detail: "d")

        let header = TerminalToolLogPanelController.headerRows(
            record,
            position: 4,
            count: 12,
            width: 30,
            standardErrorIsTerminal: false
        )

        #expect(header.last == "Record 4 of 12")
        #expect(header.count > 2)
        #expect(header.allSatisfy { TerminalANSIText.visibleWidth($0) <= 30 })
    }

    // MARK: Snapshot without the interactive layout

    @Test
    func theSnapshotIsBoundedInRecordsDetailLinesAndWidth() {
        let wide = String(repeating: "x", count: 400)
        let detail = (1...10).map { "detail \($0)" }.joined(separator: "\n") + "\n" + wide
        let records = (1...(TerminalChat.toolLogsSnapshotRecordLimit + 5)).map {
            TerminalToolLogRecord.fixture(title: "record \($0) " + wide, detail: detail)
        }

        let text = TerminalChat.toolLogsSnapshotText(records)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        #expect(text.hasSuffix("\n"))
        #expect(lines.first == "Tool execution logs, newest first (20 of 25):")
        #expect(text.contains("20. record 20 "))
        #expect(!text.contains("21. record 21"))
        #expect(text.contains("    detail 6"))
        #expect(!text.contains("detail 7"))
        #expect(text.contains("    … 5 more detail lines"))
        #expect(lines.contains("… 5 older records not shown."))
        #expect(lines.allSatisfy { TerminalANSIText.visibleWidth($0) <= TerminalChat.toolLogsSnapshotLineWidth })
    }

    @Test
    func aShortSnapshotListsEveryRecordWithoutCounts() {
        let text = TerminalChat.toolLogsSnapshotText([Self.records[0], Self.records[2]])

        #expect(text == """
        Tool execution logs, newest first (2):
        1. 2026-11-09 10:03:00 shell completed 12 ms
            Tool: shell
            Status: completed
        2. 2026-11-09 10:01:00 web.fetch completed 1.2 s

        """)
    }

    // MARK: Command wiring

    @Test
    func toolLogsRunsWhileGeneratingAndIsOfferedByTheCompletion() {
        #expect(TerminalChat.isAvailableDuringGeneration(for: "/tools logs"))
        #expect(TerminalChat.isAvailableDuringGeneration(for: "/tools   LOGS"))
        #expect(!TerminalChat.isAvailableDuringGeneration(for: "/tools"))
        #expect(!TerminalChat.isAvailableDuringGeneration(for: "/tools all"))

        let logs = TerminalPromptCompletionCatalog.argumentSuggestions(for: "/tools")
            .first { $0.command == "logs" }
        #expect(logs?.summary == "view the recent tool execution logs")
        let help = TerminalChat.commandRegistry.descriptor(forLine: "/tools logs")?.help
        #expect(help?.contains("viewer of the recent tool execution logs") == true)
    }

    @Test
    func theToolLogsPanelModesShowTheKeysOfTheModeTheyDraw() {
        let kind = TerminalDetailPanel.Kind.toolLogs

        #expect(kind.panelModeOverride(for: .closed) == nil)
        #expect(kind.panelModeOverride(for: .list)?.helpText == "↑↓ choose · Enter open · Esc close")
        #expect(kind.panelModeOverride(for: .detail)?.helpText == "↑↓ PgUp PgDn Home End scroll · Esc close")
        #expect(kind.panelModeOverride(for: .detail, detailReturnsToList: true)?.helpText
            == "↑↓ PgUp PgDn Home End scroll · Esc back")
        #expect(kind.panelModeOverride(for: .list)?.modeText == "Tool logs")
    }
}
