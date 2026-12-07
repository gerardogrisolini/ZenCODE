//
//  TerminalChatVoiceModelTests.swift
//  ZenCODE
//
//  The terminal's step of the live voice model: a model reaches voice mode
//  only inside the interactive panel loop, never in `-p` or another
//  non-interactive mode, where no FIFO consumes what the controller reports.
//

import Foundation
import Testing
@testable import ZenCODECore
import ZenCODERuntime

@ChatSessionActor
@Suite("TerminalChatVoiceModel")
struct TerminalChatVoiceModelTests {
    /// A host that outlived its chat reports no live voice and attaches no
    /// link, so the session falls back to dictation or to its failure text.
    @Test("a host without a chat has no live voice")
    func hostWithoutChatHasNoLiveVoice() async throws {
        let host = TerminalVoiceModeHost(reader: TerminalInteractiveLineReader())

        let usesRealtime = await host.voiceModeUsesRealtimeModel()
        let link = try await host.voiceModeAttachRealtimeVoice()

        #expect(usesRealtime == false)
        #expect(link == nil)
    }

    /// Voice mode that the user switched off stays off until another live model
    /// is selected: the host names the model its chat runs, which a host that
    /// outlived its chat cannot.
    @Test("a host without a chat names no model")
    func hostWithoutChatNamesNoModel() async {
        let host = TerminalVoiceModeHost(reader: TerminalInteractiveLineReader())

        #expect(await host.voiceModeModelIdentifier() == nil)
    }

    @Test("the host names the model of its chat as the status bar does")
    func hostNamesTheModelOfItsChat() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalChatVoiceModel-\(UUID().uuidString)", isDirectory: true)
        let workingDirectory = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let configuration = try AgentConfiguration(
            hostedModelID: "remote-community/test",
            availableAgents: AgentProfileStore.defaultProfiles(),
            workingDirectory: workingDirectory
        )
        let terminal = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: false,
            sessionRunner: AgentCoreSessionRunner(taskGraphStore: nil),
            telegramTransportFactory: nil
        )

        let identifier = await terminal.voiceModeHost.voiceModeModelIdentifier()

        #expect(identifier == terminal.chatSession.statusModel().modelID)
    }

    /// Outside the panel loop there is no FIFO to feed, so following the model
    /// leaves voice mode off: `-p`, ACP, and the other non-interactive modes
    /// never start it on their own, whatever model they run.
    @Test("following the model outside the panel loop starts no voice")
    func followingOutsideLoopStartsNoVoice() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalChatVoiceModel-\(UUID().uuidString)", isDirectory: true)
        let workingDirectory = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let configuration = try AgentConfiguration(
            hostedModelID: "remote-community/test",
            availableAgents: AgentProfileStore.defaultProfiles(),
            workingDirectory: workingDirectory
        )
        let terminal = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: false,
            sessionRunner: AgentCoreSessionRunner(taskGraphStore: nil),
            telegramTransportFactory: nil
        )

        #expect(terminal.voiceEventQueue == nil)

        await terminal.followVoiceModel()

        let controller = await terminal.voiceSession.activeController()
        #expect(controller == nil)
        #expect(terminal.voiceSession.state == .off)
    }
}
