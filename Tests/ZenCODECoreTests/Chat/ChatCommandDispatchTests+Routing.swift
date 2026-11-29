//
//  ChatCommandDispatchTests+Routing.swift
//  ZenCODE
//
//  The first half of the shared command dispatcher tests: unknown, hidden,
//  and channel-only commands, the routing of every shared command onto its
//  operation, and the order of the channel's command steps against the
//  runtime and the closing notices.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ChatCommandDispatchTests {

    @Test
    func aHiddenCommandAnswersAsUnknownOrWithItsOwnMessage() async throws {
        try await withChatHarness { harness in
            let controller = harness.controller
            controller.commandRegistry = Self.registry

            #expect(await controller.handleCommandLine("/builder-only", context: [])
                == ChatCommandOutcome(notices: [.unknownCommand(line: "/builder-only")]))
            #expect(await controller.handleCommandLine("/builder-feature list", context: [])
                == ChatCommandOutcome(notices: [
                    .commandUnavailable(message: "ZenCODE: only with the Builder agent.\n"),
                ]))
            #expect(ChatSessionNoticeText.text(
                for: .commandUnavailable(message: "ZenCODE: only with the Builder agent.\n")
            ) == "ZenCODE: only with the Builder agent.\n")
            #expect(ChatSessionNotice.commandUnavailable(message: "x").channel == .failure)

            // Once the session has the fact, both are the channel's.
            #expect(await controller.handleCommandLine("/builder-only", context: .builderAgent)
                == ChatCommandOutcome(action: .channelCommand))
            #expect(await controller.handleCommandLine("/builder-feature list", context: .builderAgent)
                == ChatCommandOutcome(action: .channelCommand))
            #expect(await harness.presenter.events.isEmpty)
        }
    }

    @Test
    func aNewSessionRunsTheChannelStepsAroundTheRuntimeReset() async throws {
        try await withChatHarness { harness in
            let controller = harness.controller
            let hooks = RecordingChannelHooks(runtime: harness.runtime)
            controller.channelHooks = hooks
            try await harness.startSession()
            let previousSessionID = controller.sessionID

            let outcome = await controller.handleCommandLine("/sessions new", context: [])

            #expect(outcome == ChatCommandOutcome(notices: [.sessionStarted]))
            // Outside a host's slot the controller mints `chat-<uuid>`.
            #expect(controller.sessionID != previousSessionID)
            #expect(controller.sessionID.hasPrefix("chat-"))
            #expect(UUID(uuidString: String(controller.sessionID.dropFirst("chat-".count))) != nil)
            let calls = await harness.callNames()
            #expect(calls.first == "resetSession")
            #expect(await harness.runtime.calls.first == .resetSession(previousSessionID))
            #expect(hooks.steps == [
                "newSessionWillStart after []",
                "newSessionDidStart after \(calls)",
            ])
        }
    }
}
