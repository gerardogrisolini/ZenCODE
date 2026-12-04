import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct TerminalSubAgentDetailRenderingTests {
    @Test
    func choosingFocusStopsAtBothEnds() {
        let entries = ["one", "two", "three"].map {
            TerminalSubAgentDetailPanel.ChoiceEntry(id: $0, title: $0)
        }
        var panel = TerminalSubAgentDetailPanel(mode: .choosing(entries: entries, focusedIndex: 0))

        panel.apply(.focusPrevious, frameRows: 24)
        #expect(panel.mode == .choosing(entries: entries, focusedIndex: 0))
        panel.apply(.focusNext, frameRows: 24)
        #expect(panel.mode == .choosing(entries: entries, focusedIndex: 1))
        panel.apply(.focusNext, frameRows: 24)
        #expect(panel.mode == .choosing(entries: entries, focusedIndex: 2))
        panel.apply(.focusNext, frameRows: 24)
        #expect(panel.mode == .choosing(entries: entries, focusedIndex: 2))
        panel.apply(.focusPrevious, frameRows: 24)
        #expect(panel.mode == .choosing(entries: entries, focusedIndex: 1))
    }

    @Test
    func headerLeavesOneBlankRowAboveBottomBorder() {
        let snapshot = DirectSubAgentRuntime.AgentSnapshot(
            id: "agent-1",
            name: "Worker",
            status: .running,
            pending: true,
            modelID: "example-model",
            latestOutput: nil,
            latestError: nil,
            createdAt: .now,
            updatedAt: .now
        )
        let columns = 80
        let header = TerminalChat.subAgentDetailHeaderRows(
            snapshot,
            modelTitleResolver: { $0 },
            width: columns - 4
        )
        let panel = TerminalSubAgentDetailPanel(headerRows: header, bodyRows: ["Transcript"])
        let frame = panel.frameLines(rows: 24, columns: columns).map(TerminalANSIText.stripANSI)
        let bottom = Array(frame.suffix(3))

        #expect(bottom.first?.contains("example-model") == true)
        #expect(bottom.dropFirst().first == "│" + String(repeating: " ", count: columns - 2) + "│")
        #expect(bottom.last?.hasPrefix("╰") == true)

        // With room for metadata but not the spacer, retain the full header.
        let compact = panel.frameLines(rows: 2 * header.count + 2, columns: columns)
            .map(TerminalANSIText.stripANSI)
        #expect(compact.dropLast().last?.contains("example-model") == true)
    }
}
