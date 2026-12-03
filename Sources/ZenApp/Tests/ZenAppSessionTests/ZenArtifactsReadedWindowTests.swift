//
//  ZenArtifactsReadedWindowTests.swift
//  ZenAppSessionTests
//
//  The read state of the artifacts sidebar over a real window and a scripted
//  backend: entries arrive unread through the session's reducer, opening one
//  reads it, and the state survives the sidebar and new rows and starts over
//  with a new session.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore

@testable import ZenAppSession

@MainActor
@Suite
struct ZenArtifactsReadedWindowTests {
    private nonisolated static func artifact(_ path: String) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: path,
            displayPath: (path as NSString).lastPathComponent,
            status: .modified,
            additions: 1,
            deletions: 1,
            oldText: "x\n",
            newText: "y\n"
        )
    }

    /// Presents a live artifacts row of turn `number` on the reducer of
    /// `slotID`: what the session does when a tool changes files.
    @ChatSessionActor
    private static func presentArtifacts(
        _ paths: [String],
        turn number: UInt64 = 1,
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID
    ) async {
        let turn = SessionFileArtifactHistory.Turn(number: number, artifacts: paths.map { artifact($0) })
        await sessionHost.reducer(in: slotID)?.presentLiveFileArtifacts([turn], agentID: nil)
    }

    private static func entries(of window: ZenWindowSession) -> [ZenArtifactEntry] {
        window.fileArtifacts.flatMap(\.entries)
    }

    @Test("Two entries of the same file: opening one takes the unread count from 2 to 1, reopening it keeps 1, opening the other takes it to 0")
    func countsTheUnreadEntries() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(await eventually { window.snapshot != nil })
            #expect(window.unreadArtifactCount == 0)

            await Self.presentArtifacts(["/p/a.swift"], in: runtime.sessionHost, slotID: window.slotID)
            await Self.presentArtifacts(["/p/a.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { Self.entries(of: window).count == 2 })
            let ids = Self.entries(of: window).map(\.id)
            #expect(Set(ids).count == 2)
            #expect(Self.entries(of: window).allSatisfy { !$0.readed })
            #expect(window.unreadArtifactCount == 2)

            window.markArtifactRead(id: ids[0])
            #expect(window.unreadArtifactCount == 1)
            #expect(Self.entries(of: window).map(\.readed) == [true, false])

            // Reopening a read entry changes nothing, not even a publication.
            let observed = ZenObservationCounter { _ = window.fileArtifacts }
            window.markArtifactRead(id: ids[0])
            #expect(window.unreadArtifactCount == 1)
            try await Task.sleep(for: .milliseconds(50))
            #expect(observed.count == 0)

            window.markArtifactRead(id: ids[1])
            #expect(window.unreadArtifactCount == 0)
            #expect(Self.entries(of: window).allSatisfy { $0.readed })
            #expect(window.readArtifactIDs == Set(ids))
            await runtime.shutdown()
        }
    }

    @Test("An id that is no entry's changes nothing and is not remembered")
    func unknownIDChangesNothing() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            await Self.presentArtifacts(["/p/a.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { window.unreadArtifactCount == 1 })

            window.markArtifactRead(id: "nope-0")
            #expect(window.unreadArtifactCount == 1)
            #expect(window.readArtifactIDs.isEmpty)
            await runtime.shutdown()
        }
    }

    @Test("Showing, hiding, and showing the sidebar again reads nothing")
    func theSidebarDoesNotRead() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            await Self.presentArtifacts(["/p/a.swift", "/p/b.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { window.unreadArtifactCount == 2 })

            window.toggleArtifactsSidebar()
            #expect(window.isArtifactsSidebarPresented)
            #expect(window.unreadArtifactCount == 2)
            window.toggleArtifactsSidebar()
            window.toggleArtifactsSidebar()
            #expect(window.unreadArtifactCount == 2)
            #expect(window.readArtifactIDs.isEmpty)
            await runtime.shutdown()
        }
    }

    @Test("A new row, even for the same file, arrives unread and keeps the entries read before")
    func aNewRowArrivesUnread() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            await Self.presentArtifacts(["/p/a.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { window.unreadArtifactCount == 1 })
            let first = try #require(Self.entries(of: window).first)
            window.markArtifactRead(id: first.id)
            #expect(window.unreadArtifactCount == 0)

            // The same file again: a new row, so a new entry.
            await Self.presentArtifacts(["/p/a.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { Self.entries(of: window).count == 2 })
            #expect(window.unreadArtifactCount == 1)
            let entries = Self.entries(of: window)
            #expect(entries[0].id == first.id)
            #expect(entries[0].readed)
            #expect(!entries[1].readed)
            #expect(entries[1].artifact.absolutePath == first.artifact.absolutePath)

            // A later turn adds one more, and nothing read is lost.
            await Self.presentArtifacts(["/p/c.swift"], turn: 2, in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { Self.entries(of: window).count == 3 })
            #expect(window.fileArtifacts.map(\.number) == [1, 2])
            #expect(window.unreadArtifactCount == 2)
            #expect(Self.entries(of: window)[0].readed)
            await runtime.shutdown()
        }
    }

    @Test("A snapshot that rebuilds the groups without touching the entries keeps the read state")
    func anUnrelatedSnapshotKeepsTheState() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            await Self.presentArtifacts(["/p/a.swift", "/p/b.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { window.unreadArtifactCount == 2 })
            let first = try #require(Self.entries(of: window).first)
            window.markArtifactRead(id: first.id)

            // A prompt writes rows of other kinds; every snapshot re-applies
            // the read state to the rebuilt groups.
            window.draft = "Hello"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            #expect(await eventually { window.transcript.contains { $0.content == .userPrompt(text: "Hello", attachments: [], origin: .app) } })
            #expect(window.unreadArtifactCount == 1)
            #expect(Self.entries(of: window).map(\.readed) == [true, false])
            await runtime.shutdown()
        }
    }

    @Test("A new session starts over: the read state is not inherited")
    func aNewSessionStartsOver() async throws {
        try await withRuntime { runtime, _, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            await Self.presentArtifacts(["/p/a.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { window.unreadArtifactCount == 1 })
            let first = try #require(Self.entries(of: window).first)
            window.markArtifactRead(id: first.id)
            #expect(window.unreadArtifactCount == 0)
            #expect(window.readArtifactIDs == [first.id])
            window.toggleArtifactsSidebar()
            let firstEpoch = window.current.epoch

            window.startNewSession()
            #expect(await window.waitUntilIdle())
            #expect(await eventually { window.current.epoch != firstEpoch && window.snapshot?.epoch == window.current.epoch })
            // Nothing carries over, and the sidebar stays as the operator left it.
            #expect(window.readArtifactIDs.isEmpty)
            #expect(window.fileArtifacts.isEmpty)
            #expect(window.unreadArtifactCount == 0)
            #expect(window.isArtifactsSidebarPresented)

            // The artifacts of the new session arrive unread.
            await Self.presentArtifacts(["/p/a.swift"], in: runtime.sessionHost, slotID: window.slotID)
            #expect(await eventually { window.unreadArtifactCount == 1 })
            #expect(Self.entries(of: window).map(\.readed) == [false])
            await runtime.shutdown()
        }
    }

    // MARK: - Helpers

    /// Polls `condition` on the main actor until it holds or 10 s pass.
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + zenTestDeadline
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-artifacts-readed-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // The support directory is task-local: everything below runs in this
        // task and the tasks it creates.
        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            try await Self.compose(workspace: workspace, body: body)
        }
    }

    private static func compose(
        workspace: URL,
        body: @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let configuration = try AgentConfiguration(
            hostedModelID: "zen-app-model",
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [
                AgentSettingsModelManifest(
                    id: "zen-app-model",
                    kind: .remoteAPI,
                    modelID: "local/zen-app-model"
                ),
            ],
            workingDirectory: workspace,
            appMode: true
        )
        let backend = ZenScriptedBackend()
        let runtime = await ZenAppRuntime(
            configuration: configuration,
            featureRuntime: nil,
            userHomeDirectoryURL: nil,
            backendFactory: { _, _ in backend },
            openExternal: { _ in }
        )
        do {
            try await body(runtime, backend, workspace)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
