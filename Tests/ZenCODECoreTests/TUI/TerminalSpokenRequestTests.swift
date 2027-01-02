//
//  TerminalSpokenRequestTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 03/01/27.
//
//  What the terminal does with what the user asks for by voice in a `/live`
//  call, through the queue of its panel loop, on a backend that the test
//  watches. Nothing opens a microphone or reaches the network.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct TerminalSpokenRequestTests {
    @Test("What was said is a prompt, also when it reads like a command or a mention")
    func neverRunsWhatWasSaid() async throws {
        try await Self.withBench { bench in
            let request = ChatSpokenRequest(text: "/exit @all", turnInstruction: "User: um, leave them")
            await bench.chat.interactiveReader.setPanelText("A draft")

            #expect(await bench.submit(request) == .started)
            #expect(await bench.run())

            let prompts = await bench.backend.prompts
            #expect(prompts.map(\.text) == [request.text])
            #expect(prompts.first?.instruction?.contains(request.turnInstruction) == true)
            #expect(bench.chat.interactiveReader.withPanelLock { String($0.panelBuffer) } == "A draft")
            #expect(bench.chat.interactiveReader.withPanelLock { $0.history }.isEmpty)
            // In progress it is work, whatever its text reads like.
            bench.loop.lineInProgress = ChatQueuedPrompt(text: "/agents", origin: .live(request))
            #expect(bench.loop.isLineOfWork)
        }
    }

    @Test("What was said answers a question that waits, but never gives the goal that approves a plan")
    func answersQuestionsButApprovesNothing() async throws {
        try await Self.withBench { bench in
            let told = bench.followAsALiveCall()
            var planning = PlanningCommandRuntimeState(goal: "Ship it")
            planning.recordPlannerOutput("Which platform?", agentID: "planner", revision: 1)
            bench.chat.chatSession.planBrainstorming = planning
            let reply = ChatSpokenRequest(text: "/plan clear", turnInstruction: "User: um, clear")

            #expect(await bench.submit(reply) == .started)
            #expect(await bench.run())

            // The turn of the Planner that takes the reply answers the request.
            let turn = try #require(await bench.backend.prompts.first)
            #expect(turn.text != reply.text && turn.text.contains(reply.text))
            #expect(turn.instruction?.contains(reply.turnInstruction) == true)
            #expect(told().contains(.turnStarted(requestID: reply.id)))

            // A request that waited already when the goal of an approval is asked.
            let late = ChatSpokenRequest(text: "Go ahead", turnInstruction: "")
            #expect(await bench.submit(late) == .started)
            bench.chat.chatSession.planBrainstorming = nil
            bench.chat.chatSession.pendingPlanApprovalPlanID = "plan"
            #expect(await bench.run())

            #expect(await bench.backend.prompts.count == 1)
            #expect(bench.chat.chatSession.pendingPlanApprovalPlanID == "plan")
            #expect(told().last == .requestReturned(
                requestID: late.id,
                outcome: .refused(reason: ChatSessionController.planApprovalSpokenRequestReason)
            ))
        }
    }

    @Test("The staged attachments go with what was said, as with a typed prompt")
    func takesTheStagedAttachments() async throws {
        try await Self.withBench { bench in
            let attachment = AgentRuntimeAttachment(
                kind: .image, data: Data([1]), contentType: "image/png", originalFilename: "shot.png"
            )
            bench.chat.pendingAttachments = [attachment]

            // A linked session takes none of them.
            #expect(await bench.loop.enqueue("From the link", origin: .link) == .started)
            #expect(await bench.run())
            #expect(await bench.submit(ChatSpokenRequest(text: "What is it?", turnInstruction: "")) == .started)
            #expect(await bench.run())

            #expect(await bench.backend.prompts.map(\.attachments) == [[], [attachment]])
            #expect(bench.chat.pendingAttachments.isEmpty)
        }
    }

    @Test("A request waits behind the turn, also one that makes it, and is refused, never lost, when it cannot wait")
    func waitsForItsTurn() async throws {
        try await Self.withBench { bench in
            let first = ChatSpokenRequest(text: "First", turnInstruction: "")
            let second = ChatSpokenRequest(text: "Second", turnInstruction: "")
            let submitted = Mutex<SessionToolSubmission?>(nil)
            // From inside the turn: it would never end, were it waited for.
            await bench.backend.onNextTurn { [host = bench.chat.voiceModeHost] in
                let submission = await host.voiceModeSubmit(second)
                submitted.withLock { $0 = submission }
            }

            #expect(await bench.submit(first) == .started)
            #expect(await bench.run())
            #expect(submitted.withLock { $0 } == .queued(position: 1))
            #expect(await bench.backend.prompts.map(\.text) == [first.text, second.text])

            while bench.loop.queuedPrompts.enqueue(ChatQueuedPrompt(text: "Typed", origin: .local)) {}
            #expect(await bench.submit(second) == .refused(TerminalVoiceModeHost.fullQueueReason))
            bench.loop.queuedPrompts = ChatPromptQueue()

            // The chat ends while the request waits, then takes no other one.
            let told = bench.followAsALiveCall()
            #expect(await bench.submit(second) == .started)
            await bench.loop.exitFromLink()
            #expect(told() == [.requestReturned(
                requestID: second.id,
                outcome: .refused(reason: TerminalVoiceModeHost.closingChatReason)
            )])
            #expect(await bench.submit(second) == .refused(TerminalVoiceModeHost.closingChatReason))
        }
    }

    @Test("A prompt of a linked session still runs as the command it is")
    func keepsTheLinkedSessionAsItWas() async throws {
        try await Self.withBench { bench in

            #expect(await bench.loop.enqueue("/exit", origin: .link) == .started)
            #expect(await bench.run() == false)
            #expect(await bench.backend.prompts.isEmpty)
        }
    }

    /// Runs `body` on the chat actor, with a terminal chat of its own.
    private static func withBench(
        _ body: @ChatSessionActor @Sendable (Bench) async throws -> Void
    ) async throws {
        try await ChatFixture.run { fixture in
            try await body(try await Bench(fixture))
        }
    }
}

// MARK: - Support

/// A terminal chat that never reads the real terminal, with its panel loop,
/// whose events the test consumes in place of `run`, which needs a terminal.
@ChatSessionActor
private final class Bench {
    let backend = PromptLogBackend()
    let chat: TerminalChat
    let loop: TerminalInteractivePanelLoop

    init(_ fixture: ChatFixture) async throws {
        let configuration = try AgentConfiguration(
            hostedModelID: "test-model",
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model")],
            workingDirectory: fixture.workspace,
            appMode: true
        )
        chat = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: false,
            sessionHost: ChatSessionHost(
                runner: ChatSessionRuntimeFactory.makeSessionRunner(
                    toolAuthorizationHandler: nil,
                    backendFactory: { [backend] _, _ in backend }
                ),
                environment: ChatSessionEnvironment(
                    configuration: configuration,
                    featureRuntime: nil,
                    userHomeDirectoryURL: nil
                )
            ),
            permissionAuthorizer: LocalExecPermissionAuthorizer(inputOwnership: TerminalConsentInputOwnership())
        )
        loop = await TerminalInteractivePanelLoop(chat: chat, eventQueue: TerminalChatEventQueue())
        chat.voiceModeHost.loop = loop
    }

    func submit(_ request: ChatSpokenRequest) async -> SessionToolSubmission {
        await chat.voiceModeHost.voiceModeSubmit(request)
    }

    /// Handles the events of the loop until no turn runs and nothing waits in
    /// the queue; `false` when one of them ends the chat.
    func run() async -> Bool {
        for await event in loop.eventQueue.events {
            guard await loop.handle(event) else { return false }
            if !loop.isGenerating, loop.queuedPrompts.isEmpty { break }
        }
        return true
    }

    /// What a live call about the session is told from now on.
    func followAsALiveCall() -> @Sendable () -> [LiveCallSessionEvent] {
        let log = LiveCallLog()
        LiveCallSessionObserver { log.append($0) }.start(on: chat.chatSession)
        return { log.events }
    }
}

private final class LiveCallLog: Sendable {
    private let storage = Mutex<[LiveCallSessionEvent]>([])

    var events: [LiveCallSessionEvent] { storage.withLock { $0 } }

    func append(_ event: LiveCallSessionEvent) {
        storage.withLock { $0.append(event) }
    }
}

/// A backend that keeps what it is asked, and lets the test act during a turn.
private actor PromptLogBackend: InertAgentBackend {
    struct Prompt: Sendable {
        let text: String
        let attachments: [AgentRuntimeAttachment]
        let instruction: String?
    }

    private(set) var prompts: [Prompt] = []
    private var nextTurnAction: (@Sendable () async -> Void)?

    func onNextTurn(_ action: @escaping @Sendable () async -> Void) {
        nextTurnAction = action
    }

    func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        // The memory of the workspace asks the model too, in a session of its own.
        guard !sessionID.hasPrefix("memory-proposal-") else {
            return DirectAgentResponse(text: "null", stopReason: "end_turn", modelID: "test-model")
        }
        prompts.append(Prompt(
            text: prompt,
            attachments: attachments,
            instruction: AgentTurnInstructionContext.currentTurnInstruction
        ))
        let action = nextTurnAction
        nextTurnAction = nil
        await action?()
        return DirectAgentResponse(text: "Done", stopReason: "end_turn", modelID: "test-model")
    }
}
