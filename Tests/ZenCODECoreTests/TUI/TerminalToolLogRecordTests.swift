//
//  TerminalToolLogRecordTests.swift
//  ZenCODE
//
//  The record `/tools logs` makes of a call of the session's in-memory
//  history: its title (the marker of how the call ended, the time, the tool,
//  the main parameter of the call, and the duration) and its detail (the
//  metadata lines, then the redacted entry as JSON).
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("TerminalToolLogRecord")
struct TerminalToolLogRecordTests {
    /// 2026-12-04 08:50:45 UTC.
    private static let date = Date(timeIntervalSince1970: 1_796_374_245)
    private static let utc = TimeZone(identifier: "UTC") ?? .current
    private static let time = "2026-12-04 08:50:45"

    /// The built-in descriptors by name, as the session's known-descriptor
    /// lookup gives them.
    private static var builtInDescriptors: [String: DirectToolDescriptor] {
        Dictionary(DirectToolCatalog.baseDescriptors.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func entry(
        tool: String = "local.read",
        id: String = "call_1",
        arguments: [String: Any] = ["path": "Docs/security.md"],
        status: DirectAgentToolResult.Status = .completed,
        summary: String = "ok",
        output: String = "",
        duration: Duration? = .milliseconds(235),
        date: Date = TerminalToolLogRecordTests.date
    ) -> ToolCallHistoryEntry {
        ToolCallHistory.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "model"),
            sessionID: "terminal-\(UUID().uuidString)",
            rootSessionID: nil,
            toolCall: DirectAgentToolCall(id: id, name: tool, argumentsObject: arguments, argumentsJSON: ""),
            workingDirectory: URL(fileURLWithPath: "/work"),
            result: DirectAgentToolResult(output: output, summary: summary, status: status),
            duration: duration,
            error: nil,
            date: date
        )
    }

    private static func record(
        _ entry: ToolCallHistoryEntry,
        toolDescriptors: [String: DirectToolDescriptor] = [:]
    ) -> TerminalToolLogRecord {
        TerminalToolLogRecord(entry: entry, toolDescriptors: toolDescriptors, timeZone: utc)
    }

    private static func containsTerminalControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (scalar.value < 0x20 && scalar.value != 0x0A)
                || (0x7F...0x9F).contains(scalar.value)
                || scalar.value == 0x2028
                || scalar.value == 0x2029
                || scalar.properties.isBidiControl
                || scalar.properties.isJoinControl
                || scalar.properties.generalCategory == .format
        }
    }

    // MARK: - Title

    @Test
    func theMarkerIsTheOneColumnDotThatThePanelColorsByOutcome() {
        #expect(TerminalToolLogRecord.succeededMarker == "\u{25CF}")
        #expect(TerminalToolLogRecord.failedMarker == "\u{25CF}")
        #expect(TerminalANSIText.visibleWidth(TerminalToolLogRecord.succeededMarker) == 1)
    }

    @Test(arguments: [
        DirectAgentToolResult.Status.completed,
        .failed,
        .permissionDenied,
    ])
    func theTitleOpensWithTheMarkerOfTheStatusAndDoesNotSayIt(_ status: DirectAgentToolResult.Status) {
        let record = Self.record(Self.entry(status: status, summary: "done"))

        #expect(record.title == "\u{25CF} \(Self.time) · local.read · Docs/security.md · 235 ms")
        #expect(!record.title.contains(status.rawValue))
        #expect(record.callCompleted == (status == .completed))
        #expect(record.time == Self.time)
        #expect(record.tool == "local.read")
        #expect(record.parameter == "Docs/security.md")
        // The status stays in the detail.
        #expect(record.detail.contains("\"status\" : \"\(status.rawValue)\""))
    }

    @Test
    func aCallWithoutDurationHasNoneInItsTitle() {
        let record = Self.record(Self.entry(duration: nil))

        #expect(record.title == "\u{25CF} \(Self.time) · local.read · Docs/security.md")
    }

    @Test
    func theParameterIsTheTargetTheChatShowsForTheCallWhenTheToolIsKnown() {
        let multiRead = Self.entry(tool: "local.multiRead", arguments: ["paths": ["a.swift", "b.swift"]])
        let target = ToolCallPresentation.compactTarget(
            for: DirectAgentToolCall(
                id: "call_1",
                name: "local.multiRead",
                argumentsObject: ["paths": ["a.swift", "b.swift"]],
                argumentsJSON: ""
            ).presented(withKnown: Self.builtInDescriptors)
        ) ?? ""

        let known = Self.record(multiRead, toolDescriptors: Self.builtInDescriptors)
        let unknown = Self.record(multiRead)

        // Only the descriptor's presentation knows where the paths are.
        #expect(!target.isEmpty)
        #expect(known.title == "\u{25CF} \(Self.time) · local.multiRead · \(target) · 235 ms")
        #expect(known.parameter == target)
        #expect(unknown.title == "\u{25CF} \(Self.time) · local.multiRead · 235 ms")
        #expect(unknown.parameter == nil)
    }

    @Test
    func withoutADescriptorTheParameterIsASafeScalarArgumentOfTheCall() {
        let cases: [(tool: String, arguments: [String: Any], parameter: String)] = [
            ("custom.read", ["path": "Sources/main.swift"], "Sources/main.swift"),
            ("custom.run", ["command": "swift build"], "swift build"),
            ("custom.find", ["query": "TODO", "limit": 3], "TODO"),
            // A payload-like argument is never a parameter.
            ("custom.write", ["content": "secret text"], ""),
        ]
        for example in cases {
            let record = Self.record(Self.entry(tool: example.tool, arguments: example.arguments))

            let expected = example.parameter.isEmpty
                ? "\u{25CF} \(Self.time) · \(example.tool) · 235 ms"
                : "\u{25CF} \(Self.time) · \(example.tool) · \(example.parameter) · 235 ms"
            #expect(record.title == expected)
        }
    }

    @Test
    func aCallWhoseArgumentsTheHistoryCutHasNoParameter() {
        // The history keeps arguments of more than 4 KiB as a cut string.
        let entry = Self.entry(arguments: ["path": "Docs/security.md", "content": String(repeating: "x", count: 10_000)])
        let record = Self.record(entry, toolDescriptors: Self.builtInDescriptors)

        #expect(record.title == "\u{25CF} \(Self.time) · local.read · 235 ms")
        #expect(record.parameter == nil)
    }

    @Test
    func aCallWithoutAToolSaysSoAndHasNoParameter() {
        let record = Self.record(Self.entry(tool: ""), toolDescriptors: Self.builtInDescriptors)

        #expect(record.tool == nil)
        #expect(record.title == "\u{25CF} \(Self.time) · unknown tool · 235 ms")
    }

    @Test
    func theParameterIsRedactedBoundedAndInert() {
        let hostile = "a\u{1B}[2J\u{1B}]8;;http://evil\u{07}b\r\u{9B}31m\u{202E}c\u{2028}d\u{7F}"
        let hostileRecord = Self.record(Self.entry(arguments: ["path": hostile]))
        let longRecord = Self.record(Self.entry(arguments: ["path": String(repeating: "x", count: 500)]))
        let secretRecord = Self.record(Self.entry(
            tool: "local.exec",
            arguments: ["command": "curl -H 'Authorization: Bearer abcdef0123456789'"]
        ))

        #expect(!Self.containsTerminalControl(hostileRecord.title))
        #expect(!hostileRecord.title.contains("\n"))
        #expect(!Self.containsTerminalControl(hostileRecord.detail))
        // The parameter stops at 120 scalars, with an ellipsis.
        let parameter = longRecord.title.components(separatedBy: TerminalToolLogRecord.titleSeparator)[2]
        #expect(parameter == String(repeating: "x", count: 120) + "…")
        #expect(!secretRecord.title.contains("abcdef0123456789"))
        #expect(!secretRecord.detail.contains("abcdef0123456789"))
    }

    @Test
    func theTimeIsTheLocalTimeOfTheCall() {
        let rome = TimeZone(identifier: "Europe/Rome") ?? .current
        let record = TerminalToolLogRecord(entry: Self.entry(), timeZone: rome)

        #expect(record.time == "2026-12-04 09:50:45")
        #expect(record.title.hasPrefix("\u{25CF} 2026-12-04 09:50:45 · "))
    }

    // MARK: - Detail

    @Test
    func theDetailIsTheMetadataThenTheRedactedEntryAsJSON() {
        let record = Self.record(Self.entry(summary: "read 1 file", output: "the file contents"))
        let lines = record.detail.components(separatedBy: "\n")

        #expect(lines[0] == "Time: \(Self.time)")
        #expect(lines[1] == "Source: \(TerminalToolLogRecord.source)")
        #expect(lines[2].isEmpty)
        #expect(lines[3] == "{")
        #expect(lines.last == "}")
        #expect(record.detail.contains("\"tool\" : \"local.read\""))
        #expect(record.detail.contains("\"toolCallID\" : \"call_1\""))
        #expect(record.detail.contains("\"agentName\" : \"Developer\""))
        #expect(record.detail.contains("\"durationMilliseconds\" : 235"))
        #expect(record.detail.contains("\"summary\" : \"read 1 file\""))
        // A call that succeeded keeps nothing of its output, and has no error.
        #expect(!record.detail.contains("the file contents"))
        #expect(!record.detail.contains("errorDescription"))
        #expect(!record.detail.contains("rootSessionID"))
    }

    @Test
    func theDetailOfAFailedCallHoldsTheDescriptionOfItsError() {
        let record = Self.record(Self.entry(
            status: .failed,
            summary: "failed",
            output: "No such file: Docs/security.md"
        ))

        #expect(record.callCompleted == false)
        #expect(record.detail.contains("\"errorDescription\" : \"No such file: Docs/security.md\""))
    }

    // MARK: - Order

    @Test
    func thePanelListsTheHistoryOldestFirstFocusedOnTheNewest() async {
        let entries = (1...3).map {
            Self.entry(id: "call-\($0)", date: Self.date.addingTimeInterval(Double($0)))
        }
        // The read hands the records newest first, as `/tools logs` does.
        let newestFirst = TerminalToolLogRecord.records(entries.reversed(), timeZone: Self.utc)

        #expect(newestFirst.map(\.time) == ["2026-12-04 08:50:48", "2026-12-04 08:50:47", "2026-12-04 08:50:46"])
        let snapshot = TerminalChat.toolLogsSnapshotText(newestFirst)
        #expect(snapshot.hasPrefix("Tool execution logs, newest first (3):\n1. \u{25CF} 2026-12-04 08:50:48 · "))

        let controller = await ToolLogPanelOpening.open(newestFirst)
        #expect(controller.titles == newestFirst.reversed().map(\.title))
        #expect(controller.focusedIndex == 2)
    }
}

/// Opens a `/tools logs` panel on records without a terminal, and reads back
/// the order of its list and its focus.
@ChatSessionActor
private enum ToolLogPanelOpening {
    struct Opened: Sendable {
        let titles: [String]
        let focusedIndex: Int?
    }

    static func open(_ newestFirst: [TerminalToolLogRecord]) -> Opened {
        let controller = TerminalToolLogPanelController(environment: .init(
            viewport: { (rows: 24, columns: 100) },
            present: { _ in },
            isCancelled: { false },
            onClosed: { _ in },
            standardErrorIsTerminal: false,
            viewportPollInterval: .seconds(3600),
            subscribeResize: { _ in { } }
        ))
        defer { controller.stop() }
        controller.open(newestFirst)
        guard case let .choosing(choices, focusedIndex) = controller.panel.mode else {
            return Opened(titles: [], focusedIndex: nil)
        }
        return Opened(titles: choices.map(\.title), focusedIndex: focusedIndex)
    }
}
