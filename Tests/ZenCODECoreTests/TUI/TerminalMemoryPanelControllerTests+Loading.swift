//
//  TerminalMemoryPanelControllerTests+Loading.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension TerminalMemoryPanelControllerTests {
    // MARK: - Loading, keyboard and stop

    @Test("While loading only Esc and q act, and they cancel the read", arguments: [
        TerminalSubAgentDetailAction.close,
        TerminalSubAgentDetailAction.closeList,
    ])
    func loadingActsOnlyOnTheCloseKeys(closing action: TerminalSubAgentDetailAction) async {
        let rig = MemoryPanelRig()
        let probe = MemoryPanelCancellationProbe()
        let second = MemoryPanelCancellationProbe()
        rig.controller.load(probe.read)
        rig.controller.load(second.read)

        #expect(rig.controller.isLoading)
        #expect(rig.recorder.text.contains(Controller.loadingRow))
        #expect(rig.recorder.bottomBorder.contains("Esc close"))
        let frames = rig.recorder.frames.count
        for ignored in [
            TerminalSubAgentDetailAction.focusNext, .focusPrevious, .confirm,
            .scrollDown, .scrollUp, .pageDown, .pageUp, .top, .bottom,
        ] {
            await rig.controller.handle(ignored)
        }
        #expect(rig.recorder.frames.count == frames)
        #expect(rig.recorder.closed.isEmpty)

        await rig.controller.handle(action)

        #expect(rig.recorder.closed == [.dismissed])
        #expect(rig.controller.isStopped)
        #expect(await memoryPanelEventually { probe.wasCancelled })
        #expect(!second.hasStarted)
        #expect(rig.hub.cancellationCount == 1)
    }

    @Test("After stop the controller calls nothing, not even for a read still in flight")
    func stopDropsTheResultOfARunningRead() async {
        let rig = MemoryPanelRig()
        let gate = MemoryPanelGate()
        rig.controller.load {
            await gate.wait()
            return [Fixtures.entry("Late note"), Fixtures.entry("Later note")]
        }
        let task = rig.controller.loadTask
        #expect(await memoryPanelEventually { gate.hasStarted })

        rig.controller.stop()
        rig.controller.stop()
        #expect(rig.hub.cancellationCount == 1)
        let frames = rig.recorder.frames.count
        gate.open()
        await task?.value

        #expect(rig.recorder.frames.count == frames)
        #expect(rig.recorder.modes.isEmpty)
        #expect(rig.recorder.failures.isEmpty)
        #expect(rig.recorder.closed.isEmpty)
        #expect(rig.controller.records.isEmpty)
        #expect(!rig.controller.isLoading)

        await rig.controller.handle(.close)
        rig.controller.open([Fixtures.entry("Another note")])
        rig.controller.load { [Fixtures.entry("Another note")] }
        rig.controller.redraw()
        await rig.controller.close(reason: .sessionEnded)
        #expect(rig.recorder.frames.count == frames)
        #expect(rig.recorder.closed.isEmpty)
        #expect(rig.controller.loadTask == nil)
        #expect(rig.controller.records.isEmpty)
    }

    @Test("A read of the entries is applied once, and a second load while one runs is ignored")
    func aSecondLoadIsIgnoredWhileOneRuns() async {
        let rig = MemoryPanelRig()
        let gate = MemoryPanelGate()
        let second = MemoryPanelCancellationProbe()
        rig.controller.load {
            await gate.wait()
            return [Fixtures.entry("First note")]
        }
        let task = rig.controller.loadTask
        rig.controller.load(second.read)
        gate.open()
        await task?.value

        #expect(rig.recorder.modes == [false])
        #expect(rig.controller.records.map(\.title) == ["First note"])
        #expect(!second.hasStarted)
    }

    // MARK: - Viewport

    @Test("A resize signal draws the panel again for the new viewport, and the width renders the detail again")
    func resizeRedrawsThePanel() async {
        let rig = MemoryPanelRig()
        await rig.load([Fixtures.entry("Resizable note")])
        #expect(rig.controller.detailRenderCount == 1)

        rig.controller.redraw()
        rig.controller.redraw()
        #expect(rig.controller.detailRenderCount == 1)

        rig.recorder.viewport = (rows: 20, columns: 80)
        rig.hub.fire()
        #expect(await memoryPanelEventually {
            rig.recorder.lastFrame.count == 20
                && rig.recorder.lastFrame.allSatisfy { TerminalANSIText.visibleWidth($0) == 80 }
        })
        #expect(rig.controller.detailRenderCount == 2)

        // The panel closes itself once the screen fell back to append-only output.
        rig.recorder.isCancelled = true
        rig.hub.fire()
        #expect(await memoryPanelEventually { rig.recorder.closed == [.layoutUnavailable] })
        #expect(rig.controller.isStopped)
        #expect(rig.hub.cancellationCount == 1)
    }

    @Test("The poll notices a new viewport without any resize signal")
    func pollRedrawsThePanel() async {
        let rig = MemoryPanelRig(pollInterval: .milliseconds(5))
        await rig.load(Self.threeEntries)

        rig.recorder.viewport = (rows: 18, columns: 70)

        #expect(await memoryPanelEventually {
            rig.recorder.lastFrame.count == 18
                && rig.recorder.lastFrame.allSatisfy { TerminalANSIText.visibleWidth($0) == 70 }
        })
        rig.controller.stop()
    }

    @Test("The bottom border carries the unread shared-chat badge")
    func borderCarriesTheUnreadBadge() async {
        let rig = MemoryPanelRig(columns: 100)
        await rig.load(Self.threeEntries)
        #expect(!rig.recorder.bottomBorder.contains("Chat:"))

        rig.recorder.unreadCount = 2
        rig.controller.redraw()

        #expect(rig.recorder.bottomBorder.contains("Chat: 2 new"))
        #expect(rig.recorder.bottomBorder.contains("Esc close"))
    }

    // MARK: - Help

    @Test("The help is static and the same as the other panels' lists and details")
    func helpIsStaticAndReusable() {
        #expect(Controller.modeText == "Memory")
        #expect(Controller.panelModeOverride(for: .closed) == nil)
        #expect(Controller.panelModeOverride(for: .list)?.helpText == "↑↓ choose · Enter open · Esc close")
        #expect(Controller.panelModeOverride(for: .detail)?.helpText == "↑↓ PgUp PgDn Home End scroll · Esc close")
        #expect(
            Controller.panelModeOverride(for: .detail, detailReturnsToList: true)?.helpText
                == "↑↓ PgUp PgDn Home End scroll · Esc back"
        )
        #expect(Controller.loadingHelpText == "Esc close")
        for mode in [TerminalInteractiveLineReader.SubAgentDetailMode.list, .detail] {
            for returns in [false, true] {
                #expect(
                    Controller.panelModeOverride(for: mode, detailReturnsToList: returns)?.helpText
                        == TerminalChat.toolLogsPanelModeOverride(for: mode, detailReturnsToList: returns)?.helpText
                )
            }
        }
    }

    // MARK: - The read of the workspace

    @Test("The read loads the workspace graph of the author with its archived entries, and nothing else")
    nonisolated func memoryReadLoadsTheWorkspaceOfTheAuthor() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let url = workspace.workspaceURL.standardizedFileURL

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(url)
            let first = try await service.writeEntry(
                content: "Summary: first note of the author", target: target, author: "Tester"
            )
            let second = try await service.writeEntry(
                content: "Summary: second note, archived later", target: target, author: "Tester"
            )
            try await service.setArchived(true, id: second.id.uuidString, target: target, author: "Tester")
            try await service.writeEntry(
                content: "Summary: a note of another author", target: target, author: "Other"
            )

            let read = TerminalMemoryPanelController.memoryRead(service: service, workspace: url, author: "Tester")
            let entries = try await read()
            #expect(Set(entries.map(\.id)) == [first.id, second.id])
            #expect(entries.first { $0.id == second.id }?.isArchived == true)
            #expect(entries.first { $0.id == first.id }?.isArchived == false)

            // Another author sees none of them.
            let otherAuthor = TerminalMemoryPanelController.memoryRead(
                service: service, workspace: url, author: "Nobody"
            )
            #expect(try await otherAuthor().isEmpty)

            // The panel takes the read as it is.
            let opened = await Self.openPanel(reading: read)
            #expect(opened.count == 2)
            #expect(opened.archivedCount == 1)
            #expect(opened.modes == [true])
            #expect(opened.showsArchivedIndicator)
        }
    }

    /// What a panel shows after it loaded `read`.
    private static func openPanel(
        reading read: @escaping @Sendable () async throws -> [MemoryEntry]
    ) async -> (count: Int, archivedCount: Int, modes: [Bool], showsArchivedIndicator: Bool) {
        let rig = MemoryPanelRig(columns: 100)
        await rig.load(read)
        defer { rig.controller.stop() }
        return (
            rig.controller.records.count,
            rig.controller.records.filter(\.isArchived).count,
            rig.recorder.modes,
            rig.recorder.text.contains(MemoryEntry.archivedLabel)
        )
    }
}
