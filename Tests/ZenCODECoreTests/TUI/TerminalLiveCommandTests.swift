//
//  TerminalLiveCommandTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  `/live` in the terminal: when its user has the command, and what the panel
//  calls a live call. Nothing opens a microphone or reaches the network.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Environment credentials replace every account by design.
private var environmentProvidesNoCredentials: Bool {
    !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "chatgpt")
}

@Suite(.timeLimit(.minutes(1)))
struct TerminalLiveCommandTests: SubscriptionCredentialFixtures {
    @Test(
        "/live is listed, completed, and run only with a ChatGPT subscription account on a Mac",
        .enabled(if: environmentProvidesNoCredentials)
    )
    func isACommandOnlyWithASubscription() async throws {
        try await ChatFixture.run { fixture in
            let chat = try await Self.chat(in: fixture)
            await Self.expectLiveCommand(false, in: chat)

            try AgentSettingsManifestStore.save(AgentSettingsManifest(
                models: [],
                chatGPTSubscriptionCredentials: Self.chatGPT("personal")
            ))
            await chat.refreshModelCommandFacts()
            #if os(macOS)
            await Self.expectLiveCommand(true, in: chat)
            #else
            await Self.expectLiveCommand(false, in: chat)
            #endif
        }
    }

    @Test("Outside the panel loop neither /live nor /live on reaches the microphone")
    func startsOnlyInThePanelLoop() async throws {
        try await ChatFixture.run { fixture in
            let chat = try await Self.chat(in: fixture)
            #expect(await Self.callsCreated(by: ["/live", "/live on"], in: chat) == 0)

            // The same line creates a call in the loop.
            await Self.enterPanelLoop(chat)
            #expect(await Self.callsCreated(by: ["/live"], in: chat) == 1)
        }
    }

    @Test("The panel names what a live call does")
    func namesALiveCall() {
        let states: [(state: VoiceModeSessionState, text: String)] = [
            (VoiceModeSessionState(isOn: true, isPaused: false, isSpeaking: false, isStarting: true), "live starting"),
            (VoiceModeSessionState(isOn: true, isPaused: false, isSpeaking: false), "live on"),
            (VoiceModeSessionState(isOn: true, isPaused: true, isSpeaking: true), "live speaking"),
            (VoiceModeSessionState(isOn: true, isPaused: true, isSpeaking: false), "live paused")
        ]
        for (state, text) in states {
            var call = state
            call.isLiveCall = true
            #expect(TerminalInteractiveLineReader.panelVoiceModeText(call) == text)
        }
    }

    /// The command menu, the completion, `/help`, and the line typed in full.
    @ChatSessionActor
    private static func expectLiveCommand(_ isOffered: Bool, in chat: TerminalChat) async {
        let names = chat.visibleCommandNamesForCurrentAgent()
        #expect(names.firstIndex(of: "/live") == (isOffered ? names.firstIndex(of: "/voice").map { $0 + 1 } : nil))

        let commands = chat.commandSuggestionsForCurrentAgent()
        func completions(of draft: String) -> [String] {
            TerminalPromptCompletion
                .matches(buffer: Array(draft), cursorIndex: draft.count, commands: commands)
                .map(\.command)
        }
        #expect(completions(of: "/li") == (isOffered ? ["/live"] : []))
        #expect(completions(of: "/live ") == (isOffered ? ["on", "off", "pause", "resume"] : []))

        let context = chat.currentCommandContext()
        let help = await chat.chatSession.handleCommandLine("/help", context: context)
        if case let .help(lines) = help.notices.first {
            #expect(lines.contains(VoiceModeSession.liveCommandDescriptor.help) == isOffered)
        } else {
            Issue.record("/help wrote no command list")
        }
        let typed = await chat.chatSession.handleCommandLine("/live on", context: context)
        #expect(typed == (isOffered
            ? ChatCommandOutcome(action: .channelCommand)
            : ChatCommandOutcome(notices: [.unknownCommand(line: "/live on")])))
    }

    /// How many live calls `lines` try to create. None of them opens: what would
    /// carry it is not available.
    @ChatSessionActor
    private static func callsCreated(by lines: [String], in chat: TerminalChat) async -> Int {
        let count = CallCount()
        chat.voiceSession.makeLiveCallController = { _, _, _ in
            count.value.withLock { $0 += 1 }
            return .unavailable("No call in tests.\n")
        }
        for line in lines {
            await chat.handleVoiceCommand(line)
        }
        return count.value.withLock { $0 }
    }

    @ChatSessionActor
    private static func enterPanelLoop(_ chat: TerminalChat) {
        chat.voiceEventQueue = TerminalChatEventQueue()
    }

    /// A terminal chat that never reads the real terminal.
    @ChatSessionActor
    private static func chat(in fixture: ChatFixture) throws -> TerminalChat {
        let configuration = try AgentConfiguration.withoutPersistedConfiguration(
            arguments: ["zen", "--model", "test-model", "--working-directory", fixture.workspace.path]
        )
        return TerminalChat(
            configuration: configuration,
            stdinIsTerminal: false,
            sessionHost: ChatSessionHost(
                runner: ChatSessionRuntimeFactory.makeSessionRunner(toolAuthorizationHandler: nil),
                environment: ChatSessionEnvironment(
                    configuration: configuration,
                    featureRuntime: nil,
                    userHomeDirectoryURL: nil
                )
            ),
            permissionAuthorizer: LocalExecPermissionAuthorizer(inputOwnership: TerminalConsentInputOwnership())
        )
    }
}

private final class CallCount: Sendable {
    let value = Mutex(0)
}
