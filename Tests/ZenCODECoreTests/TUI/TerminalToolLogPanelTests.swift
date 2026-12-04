import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Everything a `TerminalToolLogPanelController` draws through, faked: the
/// frames, mode changes, and closings it reports. Nothing touches the terminal
/// or the system log.
@ChatSessionActor
private final class ToolLogPanelHarness {
    static let columns = 100
    static let rows = 24

    private(set) var frames: [[String]] = []
    private(set) var modeChanges: [Bool] = []
    private(set) var closeReasons: [TerminalToolLogPanelController.CloseReason] = []

    /// What the panel asked a history for, in order.
    private(set) var reads: [TerminalToolLogRecord] = []

    func makeController(
        resultLookup: (@ChatSessionActor (TerminalToolLogRecord) async -> TerminalToolLogRecord.Result)? = nil
    ) -> TerminalToolLogPanelController {
        TerminalToolLogPanelController(environment: .init(
            viewport: { (rows: Self.rows, columns: Self.columns) },
            present: { [self] lines in frames.append(lines) },
            isCancelled: { false },
            onClosed: { [self] reason in closeReasons.append(reason) },
            modeDidChange: { [self] isChoosing in modeChanges.append(isChoosing) },
            resultLookup: resultLookup,
            standardErrorIsTerminal: false,
            // The viewport poll waits until `stop()` cancels it.
            viewportPollInterval: .seconds(3600),
            subscribeResize: { _ in { } }
        ))
    }

    /// The lookup a panel reads through: `.found` with the id of the record,
    /// and every record it read.
    func foundLookup() -> @ChatSessionActor (TerminalToolLogRecord) async -> TerminalToolLogRecord.Result {
        { [self] record in
            reads.append(record)
            return .found("output of \(record.toolCallID ?? "no id")")
        }
    }

    /// The visible text of the last frame.
    var lastFrame: String {
        (frames.last ?? []).map(TerminalANSIText.stripANSI).joined(separator: "\n")
    }
}

@ChatSessionActor
@Suite("Terminal tool logs panel")
struct TerminalToolLogPanelTests {
    private static let records = [
        TerminalToolLogRecord(
            title: "2026-11-09 10:03:00 shell completed 12 ms",
            detail: "Tool: shell\nStatus: completed"
        ),
        TerminalToolLogRecord(
            title: "2026-11-09 10:02:00 file.read failed 3 ms",
            detail: "{\n  \"tool\": \"file.read\",\n  \"status\": \"failed\"\n}"
        ),
        TerminalToolLogRecord(title: "2026-11-09 10:01:00 web.fetch completed 1.2 s", detail: ""),
    ]

    private func choiceIDs(_ controller: TerminalToolLogPanelController) -> [String] {
        guard case let .choosing(choices, _) = controller.panel.mode else { return [] }
        return choices.map(\.id)
    }

    private func focusedIndex(_ controller: TerminalToolLogPanelController) -> Int? {
        guard case let .choosing(_, focusedIndex) = controller.panel.mode else { return nil }
        return focusedIndex
    }

    // MARK: Navigation

    @Test
    func listOpensOnTheNewestRecordAndEnterShowsItsDetail() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(Self.records)

        #expect(choiceIDs(controller) == ["0", "1", "2"])
        #expect(focusedIndex(controller) == 0)
        #expect(controller.returnsToList)
        for record in Self.records {
            #expect(harness.lastFrame.contains(record.title))
        }
        #expect(harness.lastFrame.contains("Tool logs"))
        #expect(harness.lastFrame.contains("Enter open"))

        await controller.handle(.focusNext)
        await controller.handle(.confirm)

        #expect(controller.shownIndex == 1)
        #expect(harness.modeChanges == [false])
        // The title in full, its place among the records, and the detail rows
        // with their indentation.
        #expect(harness.lastFrame.contains(Self.records[1].title))
        #expect(harness.lastFrame.contains("Record 2 of 3"))
        #expect(harness.lastFrame.contains("  \"tool\": \"file.read\","))
        #expect(harness.lastFrame.contains("Esc back"))
    }

    @Test
    func escGoesBackToTheListOnTheRecordThenClosesIt() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(Self.records)
        await controller.handle(.focusNext)
        await controller.handle(.confirm)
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

        #expect(controller.shownIndex == 0)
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

        controller.open([TerminalToolLogRecord(title: "long", detail: detail)])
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

    // MARK: Result on demand

    @Test
    func theListReadsNoResultAndTheDetailReadsItsOwnWhenItOpens() async {
        let harness = ToolLogPanelHarness()
        let lookup = harness.foundLookup()
        let controller = harness.makeController(resultLookup: lookup)
        defer { controller.stop() }

        controller.open(Self.records)
        await controller.handle(.focusNext)

        // The list shows the records as they were read: nothing was asked yet.
        #expect(harness.reads.isEmpty)
        #expect(!harness.lastFrame.contains(TerminalToolLogPanelController.resultLabel))

        await controller.handle(.confirm)
        await controller.waitForResultRead()

        // Only the record whose detail opened was read, once.
        #expect(harness.reads.map(\.title) == [Self.records[1].title])
        #expect(harness.lastFrame.contains(TerminalToolLogPanelController.resultLabel))
        #expect(harness.lastFrame.contains("output of no id"))
        #expect(controller.shownResult == .found("output of no id"))
    }

    @Test
    func goingBackToTheListReleasesTheResultAndReadsItAgainWhenItReopens() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController(resultLookup: harness.foundLookup())
        defer { controller.stop() }

        controller.open(Self.records)
        await controller.handle(.confirm)
        await controller.waitForResultRead()
        #expect(controller.shownResult != nil)

        await controller.handle(.close)

        #expect(controller.shownResult == nil)
        #expect(!controller.isLoadingResult)
        #expect(!harness.lastFrame.contains("output of no id"))

        await controller.handle(.confirm)
        await controller.waitForResultRead()

        #expect(harness.reads.count == 2)
        #expect(controller.shownResult != nil)
    }

    @Test
    func aDetailAwaitingItsResultSaysSoAndACloseReleasesBoth() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController(resultLookup: { _ in
            // Answers only when the test says so.
            try? await Task.sleep(for: .seconds(3600))
            return .found("late output")
        })
        controller.open(Self.records)

        await controller.handle(.confirm)

        #expect(controller.isLoadingResult)
        #expect(harness.lastFrame.contains(TerminalToolLogPanelController.readingResultRow))
        #expect(!harness.lastFrame.contains("late output"))

        await controller.handle(.close)

        #expect(controller.shownResult == nil)
        #expect(!controller.isLoadingResult)
        #expect(!harness.lastFrame.contains("late output"))

        await controller.waitForResultRead()
        #expect(!harness.lastFrame.contains("late output"))
    }

    @Test
    func aReadThePanelAbandonedIsNotShown() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController(resultLookup: { record in
            // The first record answers after the panel moved on to the list.
            if record.toolCallID == nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            return .found("output of \(record.title)")
        })
        defer { controller.stop() }

        controller.open(Self.records)
        await controller.handle(.confirm)
        // Back to the list while the read still runs.
        await controller.handle(.close)
        await controller.waitForResultRead()

        #expect(controller.shownResult == nil)
        #expect(!harness.lastFrame.contains("output of"))
    }

    @Test
    func aPanelThatReadsNothingDrawsNoResultSection() async {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open(Self.records)
        await controller.handle(.confirm)
        await controller.waitForResultRead()

        #expect(harness.reads.isEmpty)
        #expect(controller.shownResult == nil)
        #expect(!harness.lastFrame.contains(TerminalToolLogPanelController.resultLabel))
    }

    // MARK: Rows

    @Test
    func aDetailIsWrappedKeepingIndentationAndBlankLines() {
        let record = TerminalToolLogRecord(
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
            let record = TerminalToolLogRecord(title: "t", detail: detail)
            #expect(TerminalToolLogPanelController.bodyRows(record, width: 40, standardErrorIsTerminal: false)
                == [TerminalToolLogPanelController.noDetailRow])
            #expect(TerminalToolLogPanelController.bodyRows(record, width: 40, standardErrorIsTerminal: true)
                == [TerminalToolLogPanelController.noDetailRow])
        }
    }

    @Test
    func onATerminalTheListColorsTheToolThatEachTitleNames() {
        let tool = TerminalStyle.Tool.title + "local.read" + TerminalStyle.reset
        let records = [
            TerminalToolLogRecord(
                title: "2026-12-04 08:50:45 · local.read · completed · 235 ms",
                detail: "d",
                tool: "local.read"
            ),
            TerminalToolLogRecord(title: "local.read · completed", detail: "d", tool: "local.read"),
            TerminalToolLogRecord(title: "2026-12-04 08:50:45 · incomplete record", detail: "d"),
            // A title cut before its tool ends: no part of it is the tool.
            TerminalToolLogRecord(title: "2026-12-04 08:50:45 · local.re…", detail: "d", tool: "local.read"),
        ]

        let styled = TerminalToolLogPanelController.choiceEntries(records, standardErrorIsTerminal: true).map(\.title)
        let plain = TerminalToolLogPanelController.choiceEntries(records, standardErrorIsTerminal: false).map(\.title)

        #expect(styled[0] == "2026-12-04 08:50:45 · \(tool) · completed · 235 ms")
        #expect(styled[1] == "\(tool) · completed")
        #expect(styled[2] == records[2].title)
        #expect(styled[3] == records[3].title)
        #expect(plain == records.map(\.title))
        #expect(styled.map(TerminalANSIText.stripANSI) == plain)
        // The header of the detail names the tool in the same color.
        let header = TerminalToolLogPanelController.headerRows(
            records[0],
            position: 1,
            count: 4,
            width: 80,
            standardErrorIsTerminal: true
        )
        #expect(header.first == styled[0])
    }

    @Test
    func onATerminalTheDetailHighlightsItsJSONAndTheLabelsOfItsMetadata() {
        let palette = TerminalMarkdownPalette.detected
        let record = TerminalToolLogRecord(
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
        let record = TerminalToolLogRecord(
            title: "t",
            detail: "Source: test\n\ntool_execution status=failed tool=local.read"
        )

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: true)

        #expect(rows.last == "tool_execution status=failed tool=local.read")
    }

    // MARK: Result section

    private static let resultDetail = "Time: 2026-12-04 08:50:45\nSource: test\n\n{\n  \"tool\" : \"local.read\"\n}"

    @Test
    func aRecordWithoutAResultHasNoResultSection() {
        let record = TerminalToolLogRecord(title: "t", detail: Self.resultDetail)

        for isTerminal in [false, true] {
            let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: isTerminal)
            #expect(rows.count == 6)
            #expect(!rows.map(TerminalANSIText.stripANSI).contains("Result:"))
        }
        // The search that found nothing to say is not the search not made.
        let searched = record.withResult(.unavailable("because"))
        #expect(TerminalToolLogPanelController.bodyRows(searched, width: 80, standardErrorIsTerminal: false).count == 9)
    }

    @Test
    func aFoundResultFollowsTheDetailAfterABlankLine() {
        let text = "first line\n  second line, indented\n\nafter a blank"
        let record = TerminalToolLogRecord(title: "t", detail: Self.resultDetail).withResult(.found(text))

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: false)
        let detail = TerminalToolLogPanelController.bodyRows(
            TerminalToolLogRecord(title: "t", detail: Self.resultDetail),
            width: 80,
            standardErrorIsTerminal: false
        )

        #expect(Array(rows.prefix(detail.count)) == detail)
        #expect(Array(rows.dropFirst(detail.count)) == ["", "Result:", "first line", "  second line, indented", "", "after a blank"])
    }

    @Test
    func theResultIsWrappedAtTheWidthOfThePanel() {
        let record = TerminalToolLogRecord(title: "t", detail: "d").withResult(
            .found("  " + String(repeating: "word ", count: 20))
        )
        let unavailable = TerminalToolLogRecord(title: "t", detail: "d").withResult(
            .unavailable(String(repeating: "reason ", count: 10))
        )

        for candidate in [record, unavailable] {
            for isTerminal in [false, true] {
                let rows = TerminalToolLogPanelController.bodyRows(
                    candidate,
                    width: 20,
                    standardErrorIsTerminal: isTerminal
                )
                #expect(rows.count > 4)
                #expect(rows.allSatisfy { TerminalANSIText.visibleWidth($0) <= 20 })
            }
        }
    }

    @Test
    func onATerminalAFoundJSONResultIsHighlightedUnderALabelInTheColorOfTheMetadataLabels() {
        let palette = TerminalMarkdownPalette.detected
        let text = "{\n  \"count\" : 3,\n  \"name\" : \"x\"\n}"
        let record = TerminalToolLogRecord(title: "t", detail: Self.resultDetail).withResult(.found(text))

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: true)
        let plain = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: false)

        #expect(rows.map(TerminalANSIText.stripANSI) == plain)
        let label = rows.firstIndex { TerminalANSIText.stripANSI($0) == "Result:" }
        #expect(label == 7)
        #expect(rows[7] == "\(palette.syntaxProperty)Result:\(TerminalStyle.reset)")
        #expect(TerminalANSIText.stripANSI(rows[8]) == "{")
        #expect(rows[9].contains("\(palette.syntaxProperty)\"count\""))
        #expect(rows[9].contains("\(palette.syntaxNumber)3"))
        #expect(rows[10].contains("\(palette.syntaxString)\"x\""))
    }

    @Test
    func onATerminalAFoundTextResultIsDrawnAsItIs() {
        let palette = TerminalMarkdownPalette.detected
        let record = TerminalToolLogRecord(title: "t", detail: "d").withResult(.found("plain {braces} output\nsecond"))

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: true)

        #expect(rows == [
            "d",
            "",
            "\(palette.syntaxProperty)Result:\(TerminalStyle.reset)",
            "plain {braces} output",
            "second"
        ])
    }

    @Test
    func anUnavailableResultSaysWhyMuted() {
        let record = TerminalToolLogRecord(title: "t", detail: "d").withResult(.unavailable("not in the transcript"))

        let terminal = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: true)
        let plain = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: false)

        #expect(plain == ["d", "", "Result:", "not in the transcript"])
        #expect(terminal.last == "\(TerminalStyle.Text.muted)not in the transcript\(TerminalStyle.reset)")
        #expect(terminal.map(TerminalANSIText.stripANSI) == plain)
    }

    @Test
    func anEmptyResultSaysTheToolReturnedNothing() {
        let record = TerminalToolLogRecord(title: "t", detail: "d").withResult(.found(" \n"))

        let terminal = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: true)
        let plain = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: false)

        #expect(plain == ["d", "", "Result:", TerminalToolLogPanelController.emptyResultRow])
        #expect(terminal.last == "\(TerminalStyle.Text.muted)\(TerminalToolLogPanelController.emptyResultRow)\(TerminalStyle.reset)")
    }

    @Test
    func aRecordWithoutDetailStillShowsItsResult() {
        let record = TerminalToolLogRecord(title: "t", detail: "").withResult(.found("output"))

        let rows = TerminalToolLogPanelController.bodyRows(record, width: 80, standardErrorIsTerminal: false)

        #expect(rows == [TerminalToolLogPanelController.noDetailRow, "", "Result:", "output"])
    }

    @Test
    func theDetailPanelShowsTheResultOfTheRecordItOpens() {
        let harness = ToolLogPanelHarness()
        let controller = harness.makeController()
        defer { controller.stop() }

        controller.open([
            TerminalToolLogRecord(title: "t", detail: "Source: test").withResult(.found("{\n  \"ok\" : true\n}"))
        ])

        #expect(harness.lastFrame.contains("Source: test"))
        #expect(harness.lastFrame.contains("Result:"))
        #expect(harness.lastFrame.contains("  \"ok\" : true"))
    }

    @Test
    func theSnapshotWithoutTheLayoutDoesNotShowTheResult() {
        let record = TerminalToolLogRecord(title: "t", detail: "Source: test\n\n{}")

        let text = TerminalChat.toolLogsSnapshotText([record.withResult(.found("secret output"))])

        #expect(text == TerminalChat.toolLogsSnapshotText([record]))
        #expect(!text.contains("secret output"))
        #expect(!text.contains("Result"))
    }

    @Test
    func aLongTitleIsWrappedInTheHeaderAboveItsPlace() {
        let record = TerminalToolLogRecord(title: String(repeating: "title ", count: 10), detail: "d")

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
            TerminalToolLogRecord(title: "record \($0) " + wide, detail: detail)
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
