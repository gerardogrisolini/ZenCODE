//
//  TerminalToolLogReaderTests+Title.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The title of a record: the marker of how the call ended, the time, the tool,
/// the main parameter of the call, and the duration.
extension TerminalToolLogReaderTests {
    /// The status of a record and the marker its title opens with.
    struct MarkerCase: Sendable, CustomTestStringConvertible {
        let status: String
        let marker: String

        var testDescription: String { status }
    }

    static let markerCases = [
        MarkerCase(status: "completed", marker: "\u{25CF}"),
        MarkerCase(status: "failed", marker: "\u{25CF}"),
        MarkerCase(status: "permissionDenied", marker: "\u{25CF}"),
        MarkerCase(status: "anythingElse", marker: "\u{25CF}")
    ]

    /// The built-in descriptors by name, as the session's known-descriptor
    /// lookup gives them.
    static var builtInDescriptors: [String: DirectToolDescriptor] {
        Dictionary(DirectToolCatalog.baseDescriptors.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Test
    func theMarkerIsTheOneColumnDotThatThePanelColorsByOutcome() {
        #expect(Reader.succeededMarker == "\u{25CF}")
        #expect(Reader.failedMarker == "\u{25CF}")
        #expect(TerminalANSIText.visibleWidth(Reader.succeededMarker) == 1)
    }

    @Test(arguments: markerCases)
    func theTitleOpensWithTheMarkerOfTheStatusAndDoesNotSayIt(_ example: MarkerCase) {
        let message = Fixture.message(status: example.status)

        let record = Reader.makeRecord(message: message, time: "2026-12-04 08:50:45", source: "test")

        #expect(record.title == "\(example.marker) 2026-12-04 08:50:45 · local.read · Docs/security.md · 235 ms")
        #expect(!record.title.contains(example.status))
        // The status stays in the detail.
        #expect(record.detail.contains("\"status\" : \"\(example.status)\""))
        // Without a time the marker still comes first.
        let untimed = Reader.makeRecord(message: message, time: nil, source: "test")
        #expect(untimed.title == "\(example.marker) local.read · Docs/security.md · 235 ms")
    }

    @Test
    func aRecordWithoutAStatusHasNoMarkerAndSaysSo() {
        let message = Fixture.encode([
            "event": .string("tool_execution"),
            "tool": .string("local.read"),
            "arguments": .object(["path": .string("Docs/security.md")]),
            "durationMilliseconds": .number(7)
        ])

        let record = Reader.makeRecord(message: message, time: "2026-12-04 08:50:45", source: "test")

        #expect(record.title == "2026-12-04 08:50:45 · local.read · Docs/security.md · unknown status · 7 ms")
        #expect(!record.title.contains(Reader.succeededMarker))
        #expect(!record.title.contains(Reader.failedMarker))
        // An empty status is no status.
        let empty = Reader.makeRecord(message: Fixture.message(status: ""), time: nil, source: "test")
        #expect(empty.title == "local.read · Docs/security.md · unknown status · 235 ms")
    }

    /// The call of the descriptor-aware tests: only the descriptor of
    /// `local.multiRead` knows where its targets are.
    private static let multiReadMessage = Fixture.message(
        tool: "local.multiRead",
        arguments: .object(["paths": .array([.string("a.swift"), .string("b.swift")])])
    )

    /// The compact target the chat shows for ``multiReadMessage``'s call.
    private static var multiReadTarget: String {
        ToolCallPresentation.compactTarget(
            for: DirectAgentToolCall(
                id: "call_1",
                name: "local.multiRead",
                argumentsObject: ["paths": ["a.swift", "b.swift"]],
                argumentsJSON: ""
            ).presented(withKnown: builtInDescriptors)
        ) ?? ""
    }

    @Test
    func theParameterIsTheTargetTheChatShowsForTheCallWhenTheToolIsKnown() {
        let descriptors = Self.builtInDescriptors
        let readCall = Fixture.message(arguments: .object(["path": .string("Docs/security.md")]))

        let read = Reader.makeRecord(message: readCall, time: nil, source: "test", toolDescriptors: descriptors)
        let multiRead = Reader.makeRecord(
            message: Self.multiReadMessage,
            time: nil,
            source: "test",
            toolDescriptors: descriptors
        )
        let unknown = Reader.makeRecord(message: Self.multiReadMessage, time: nil, source: "test")

        #expect(read.title == "\u{25CF} local.read · Docs/security.md · 235 ms")
        // Only the descriptor's presentation knows where the paths are.
        #expect(!Self.multiReadTarget.isEmpty)
        #expect(multiRead.title == "\u{25CF} local.multiRead · \(Self.multiReadTarget) · 235 ms")
        // Without the descriptor the arguments hold no scalar the fallback knows.
        #expect(unknown.title == "\u{25CF} local.multiRead · 235 ms")
        // The record keeps the parameter its title shows, for the list's color.
        #expect(read.parameter == "Docs/security.md")
        #expect(multiRead.parameter == Self.multiReadTarget)
        #expect(unknown.parameter == nil)
    }

    @Test
    func withoutADescriptorTheParameterIsASafeScalarArgumentOfTheCall() {
        let cases: [(tool: String, arguments: [String: JSONValue], parameter: String)] = [
            ("custom.read", ["path": .string("Sources/main.swift")], "Sources/main.swift"),
            ("custom.run", ["command": .string("swift build")], "swift build"),
            ("custom.find", ["query": .string("TODO"), "limit": .number(3)], "TODO"),
            // A payload-like argument is never a parameter.
            ("custom.write", ["content": .string("secret text")], "")
        ]
        for example in cases {
            let message = Fixture.message(tool: example.tool, arguments: .object(example.arguments))

            let record = Reader.makeRecord(message: message, time: nil, source: "test")

            let expected = example.parameter.isEmpty
                ? "\u{25CF} \(example.tool) · 235 ms"
                : "\u{25CF} \(example.tool) · \(example.parameter) · 235 ms"
            #expect(record.title == expected)
        }
    }

    @Test
    func aRecordWhoseArgumentsAreNotAnObjectHasNoParameter() {
        // The writer cuts arguments over 4 KB to a string.
        let cut = #"{"path":"Docs/security.md","content":"…"#
        for arguments in [JSONValue.string(cut), .array([.string("Docs/security.md")]), .null] {
            let record = Reader.makeRecord(
                message: Fixture.message(arguments: arguments),
                time: nil,
                source: "test",
                toolDescriptors: Self.builtInDescriptors
            )

            #expect(record.title == "\u{25CF} local.read · 235 ms")
        }
    }

    @Test
    func aRecordWithoutAToolHasNoParameter() {
        let record = Reader.makeRecord(
            message: Fixture.message(tool: ""),
            time: nil,
            source: "test",
            toolDescriptors: Self.builtInDescriptors
        )

        #expect(record.tool == nil)
        #expect(record.title == "\u{25CF} unknown tool · 235 ms")
    }

    @Test
    func theParameterIsRedactedBoundedAndInert() {
        let hostile = "a\u{1B}[2J\u{1B}]8;;http://evil\u{07}b\r\u{9B}31m\u{202E}c\u{2028}d\u{7F}"
        let hostileRecord = Reader.makeRecord(
            message: Fixture.message(arguments: .object(["path": .string(hostile)])),
            time: nil,
            source: "test"
        )
        let longRecord = Reader.makeRecord(
            message: Fixture.message(arguments: .object(["path": .string(String(repeating: "x", count: 500))])),
            time: nil,
            source: "test"
        )
        let secretRecord = Reader.makeRecord(
            message: Fixture.message(arguments: .object(["command": .string("curl -H 'Authorization: Bearer abcdef0123456789'")])),
            time: nil,
            source: "test"
        )

        #expect(!Fixture.containsTerminalControl(hostileRecord.title))
        #expect(!hostileRecord.title.contains("\n"))
        // The parameter stops at 120 scalars, with an ellipsis.
        let parameter = longRecord.title.components(separatedBy: Reader.titleSeparator)[1]
        #expect(parameter == String(repeating: "x", count: 120) + "…")
        #expect(!secretRecord.title.contains("abcdef0123456789"))
    }

    @Test
    func theWritersPlainTextRecordOpensWithTheMarkerOfItsStatus() {
        let cases = [
            ("tool_execution status=completed tool=local.read", "\u{25CF} "),
            ("tool_execution status=failed tool=local.read", "\u{25CF} "),
            ("tool_execution status=permissionDenied tool=local.read", "\u{25CF} "),
            // No status token: no marker.
            ("tool_execution status= tool=local.read", "")
        ]
        for (message, marker) in cases {
            let record = Reader.makeRecord(message: message, time: "2026-12-04 08:50:45", source: "test")

            #expect(record.title == "\(marker)2026-12-04 08:50:45 · \(message)")
        }
    }

    @Test
    func aRecordTheLoggerCutHasNoMarkerAndNoParameter() {
        let cut = Reader.makeRecord(
            message: Fixture.cut(Fixture.message(), bytes: 120),
            time: "2026-12-04 08:50:45",
            source: "test",
            toolDescriptors: Self.builtInDescriptors
        )

        #expect(cut.title == "2026-12-04 08:50:45 · incomplete record")
    }

    @Test
    func everyBackendGivesTheDescriptorsToTheTitlesOfItsRecords() async throws {
        let descriptors = Self.builtInDescriptors
        let message = Self.multiReadMessage
        let withoutTarget = " · local.multiRead · 235 ms"
        let withTarget = " · local.multiRead · \(Self.multiReadTarget) · 235 ms"
        #expect(!Self.multiReadTarget.isEmpty)

        var environments = [
            Fixture.environment(backend: .unifiedLog, executables: [Reader.logPath]) { _ in
                Fixture.result([Fixture.unifiedLine(message: message)])
            },
            Fixture.environment(backend: .journalAndSyslog, executables: ["/usr/bin/journalctl"]) { _ in
                Fixture.result([Fixture.journalLine(message: message)])
            },
            Fixture.environment(
                backend: .journalAndSyslog,
                files: ["/var/log/user.log": .tail(Fixture.syslogLine(message: message))]
            )
        ]
        for environment in environments {
            let records = try await Reader.recent(in: environment)
            #expect(records.count == 1)
            #expect(records.first?.title.hasSuffix(withoutTarget) == true)
        }

        for index in environments.indices {
            environments[index].toolDescriptors = descriptors
        }
        for environment in environments {
            let records = try await Reader.recent(in: environment)
            #expect(records.count == 1)
            #expect(records.first?.title.hasSuffix(withTarget) == true)
        }
    }
}
