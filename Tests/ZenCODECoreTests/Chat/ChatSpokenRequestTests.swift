//
//  ChatSpokenRequestTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 03/01/27.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// What a chat session does with what the user asks for by voice, and what the
/// live call is told of it, on a backend that the test scripts.
@Suite(.timeLimit(.minutes(1)))
struct ChatSpokenRequestTests {
    private static let request = ChatSpokenRequest(text: "/plan @all Run the tests", turnInstruction: "User: um, the tests")

    @Test("A turn by voice answers its request, with what was said for the model alone; a typed one answers none")
    func tellsSpokenAndTypedTurns() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            #expect(await bench.submit(Self.request) == .queued(position: 1))
            #expect(bench.queued == [Self.request])

            try await bench.runTurn(Self.request.text, channelInstruction: "Be brief.", spoken: Self.request) { turn in
                await turn.write("Reading")
                _ = await turn.runTool()
                await turn.write("Green")
            }
            try await bench.runTurn("Typed") { await $0.write("Blue") }

            #expect(bench.events == [
                .turnStarted(requestID: Self.request.id), .textBlock("Reading"), .finalAnswer("Green"), .turnEnded(.completed),
                .turnStarted(requestID: nil), .finalAnswer("Blue"), .turnEnded(.completed)
            ])
            #expect(await bench.backend.prompts.map(\.text) == [Self.request.text, "Typed"])
            #expect(await bench.backend.prompts.map(\.instruction) == [
                "Be brief.\n\n" + AgentSpokenContext.marked(Self.request.turnInstruction), nil
            ])
        }
    }

    @Test("The end of a line tells the call of a request that started no turn, and of no other")
    func tellsTheRequestThatStartedNoTurn() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            let unstarted = ChatSpokenRequest(text: "Plan it", turnInstruction: "")
            try await bench.runTurn(Self.request.text, spoken: Self.request) { await $0.write("Green") }
            await bench.controller.spokenRequestLineDidEnd(Self.request)
            await bench.controller.spokenRequestLineDidEnd(unstarted)

            #expect(bench.events == [
                .turnStarted(requestID: Self.request.id), .finalAnswer("Green"), .turnEnded(.completed),
                .requestReturned(
                    requestID: unstarted.id,
                    outcome: .refused(reason: ChatSessionController.unstartedSpokenRequestReason)
                )
            ])
        }
    }

    @Test("A turn that fails ends with its error")
    func tellsTheFailure() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            await #expect(throws: ChatTurnFailure.self) {
                try await bench.runTurn("Typed") { _ in throw AgentSharedChat.Error.noRecipients }
            }
            let reason = AgentSharedChat.Error.noRecipients.localizedDescription
            #expect(bench.events == [.turnStarted(requestID: nil), .turnEnded(.failed(reason: reason))])
        }
    }

    @Test("The running turn gets a request with its next tool; one that it does not read waits for its own turn")
    func handsRequestsToTheRunningTurn() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            let late = ChatSpokenRequest(text: "And deploy", turnInstruction: "User: and deploy")
            let read = Mutex<String?>(nil)
            try await bench.runTurn("Typed") { turn in
                #expect(await bench.submit(Self.request) == .forwarded)
                let result = await turn.runTool()
                read.withLock { $0 = result.liveChatPrompt }
                await turn.write("Green")
                #expect(await bench.submit(late) == .forwarded)
            }

            let delivered = try #require(read.withLock { $0 })
            #expect(delivered.contains("| \(Self.request.text)\n") && delivered.contains(Self.request.turnInstruction))
            // The chat shows the text alone, and no other turn finds the messages.
            let messages = await bench.runner.sharedChatTranscriptMessages(rootSessionID: bench.controller.sessionID)
            #expect(messages.map(\.text) == [Self.request.text, late.text])
            #expect(await bench.runner.drainCoordinatorSharedChatMessages(rootSessionID: bench.controller.sessionID).isEmpty)
            #expect(bench.queued == [late])
            #expect(bench.events == [
                .turnStarted(requestID: nil), .requestReturned(requestID: late.id, outcome: .queued(position: 1)),
                .finalAnswer("Green"), .turnEnded(.completed)
            ])
        }
    }

    @Test("A request that was not read is done also when the call is over, and nothing observes the session any more")
    func outlivesTheCall() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            try await bench.runTurn("Typed") { _ in
                #expect(await bench.submit(Self.request) == .forwarded)
                await bench.endCall()
            }
            #expect(bench.queued == [Self.request])
            #expect(bench.events == [.turnStarted(requestID: nil)])
            #expect(await bench.controller.observers.isEmpty)
            _ = await bench.controller.authorizer.authorize(bench.consent(for: "local.exec"))
            #expect(bench.events.count == 1)
        }
    }

    @Test("When the user stops a turn, what it did not read starts nothing")
    func stopsWithTheTurn() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            let isForwarded = Gate()
            let turn = Task {
                try await bench.runTurn("Typed") { _ in
                    #expect(await bench.submit(Self.request) == .forwarded)
                    await isForwarded.open()
                    try await Task.sleep(for: .seconds(3_600))
                }
            }
            await isForwarded.pass()
            turn.cancel()
            await #expect(throws: ChatTurnFailure.self) { try await turn.value }

            #expect(bench.queued.isEmpty)
            #expect(bench.events == [
                .turnStarted(requestID: nil),
                .requestReturned(
                    requestID: Self.request.id,
                    outcome: .refused(reason: ChatSessionController.stoppedSpokenRequestReason)
                ),
                .turnEnded(.stoppedByUser)
            ])
            try await bench.runTurn("Typed") { #expect(await $0.runTool().liveChatPrompt == nil) }
        }
    }

    @Test("The call is told the tool that waits for the user, of sub-agents too, and only when the user is asked")
    func tellsTheConsents() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            let authorizer = await bench.controller.authorizer
            let isApproved = await AgentToolAuthorizationContext.$preapprovalCheck.withValue(AgentToolPreapprovalCheck()) {
                await authorizer.authorize(bench.consent(for: "sample.push"))
            }
            #expect(!isApproved)
            #expect(await authorizer.authorize(bench.consent(for: "sample.push", ofSubAgent: true)))
            // The user allowed it for good.
            #expect(await authorizer.authorize(bench.consent(for: "sample.push", ofSubAgent: true)))
            #expect(await authorizer.authorize(bench.consent(for: "sample.pull", sessionID: "other")))
            #expect(bench.events == [.consentPending(toolName: "sample.push")])
        }
    }

    @Test("A session that Telegram drives takes no requests")
    func refusesWhileTelegramDrives() async throws {
        try await ChatFixture.run { fixture in
            let plain = try fixture.makeController()
            let interaction = HeadlessInteractionHost()
            let host = await ChatSessionHost(
                runner: ChatSessionRuntimeFactory.makeSessionRunner(toolAuthorizationHandler: nil),
                environment: plain.environment
            )
            let incarnation = try await host.openSlot(
                ChatSlotDescriptor(
                    identity: .terminal,
                    workingDirectory: fixture.workspace,
                    presenter: HeadlessSilentPresenter(),
                    interaction: .host(interaction),
                    authorizer: ChatToolConsentAuthorizer(host: interaction)
                ),
                sessionID: "session"
            )
            await host.slots[incarnation.slotID]?.setActiveChannel(.telegram)
            let outcome = await incarnation.controller.submitSpokenRequest(Self.request) { _ in
                Issue.record("The request reached the queue")
                return .started
            }
            #expect(outcome == .refused(reason: ChatSessionController.spokenRequestInTelegramReason))
        }
    }

    @Test("A turn that was running before the call is told, and ends when the session changes")
    func followsAChangeOfSession() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture, isObserved: false)
            try? await bench.runTurn("Typed") { turn in
                await bench.startCall()
                _ = try await bench.controller.startNewSession(newSessionID: "next")
                await turn.write("Late")
            }
            _ = await bench.controller.authorizer.authorize(bench.consent(for: "sample.push", sessionID: "next"))
            #expect(bench.events == [
                .turnStarted(requestID: nil), .turnEnded(.stoppedByUser), .consentPending(toolName: "sample.push")
            ])
        }
    }

    @Test("A saved session has the requests and the answers, and nothing else that was said")
    func savesNothingThatWasSaid() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            let forwarded = ChatSpokenRequest(text: "Only the fast ones", turnInstruction: "User: um, the fast ones")
            try await bench.runTurn(Self.request.text, spoken: Self.request) { turn in
                _ = await bench.submit(forwarded)
                _ = await turn.runTool()
                await turn.write("Green")
            }
            let history = await bench.runner.snapshotSession(id: bench.controller.sessionID)?.history ?? []
            #expect(history.compactMap(\.turnAddition).filter { $0.contains("User: um") }.count == 2)

            _ = await bench.controller.saveSession(named: "spoken", contextWindow: nil)
            let saved = try TerminalSessionStore.load(name: "spoken", workingDirectory: fixture.workspace)
            let text = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
            #expect(text.contains("Run the tests") && text.contains(forwarded.text) && text.contains("Green"))
            #expect(!text.contains("User: um"))
        }
    }

    @Test("While a plan waits for the goal that approves it, no request by voice reaches the queue")
    func neverGivesTheGoalOfAPlan() async throws {
        try await ChatFixture.run { fixture in
            let bench = try await Bench(fixture)
            await bench.controller.commitCommandState(ifToken: nil) { $0.pendingPlanApprovalPlanID = "plan" }
            let reason = ChatSessionController.planApprovalSpokenRequestReason
            #expect(await bench.controller.spokenRequestRefusal() == reason)
            #expect(await bench.submit(Self.request) == .refused(reason: reason))
            #expect(bench.queued.isEmpty)
            // A channel tells of one that waited already, and that it did not start.
            await bench.controller.spokenRequestWasRefused(Self.request, reason: reason)
            #expect(bench.events == [.requestReturned(requestID: Self.request.id, outcome: .refused(reason: reason))])
        }
    }

    @Test("A chat that does not take requests by voice refuses them")
    func refusesByDefault() async throws {
        try await ChatFixture.run { fixture in
            let session = try fixture.makeController()
            #expect(await Self.outcome(ofCallAbout: session)
                == .refused(reason: "This chat takes no requests by voice. The user has to write them in it."))
        }
    }

    /// What becomes of a request in the call of `/live`, on a channel that
    /// implements nothing about requests; `nil` when no call starts.
    @ChatSessionActor
    private static func outcome(ofCallAbout session: ChatSessionController) async -> ChatSpokenRequestOutcome? {
        let host = PlainVoiceHost(session: session)
        let voice = VoiceModeSession()
        voice.attachHost(host)
        let submission = Mutex<LiveCallController.RequestSubmission?>(nil)
        voice.makeLiveCallController = { _, submit, _ in
            submission.withLock { $0 = submit }
            return .unavailable("")
        }
        await voice.handleCommand("/live on")
        // The call holds neither.
        defer { withExtendedLifetime((host, voice)) {} }
        return await submission.withLock { $0 }?(request)
    }
}

// MARK: - Support

/// A session, the live call that observes it, and the queue of its channel.
private final class Bench: Sendable {
    let controller: ChatSessionController
    let runner: AgentCoreSessionRunner
    let backend: ScriptedBackend
    private let log = Mutex<[LiveCallSessionEvent]>([])
    private let queue = Mutex<[ChatSpokenRequest]>([])
    private let call = Mutex<Task<Void, Never>?>(nil)

    init(_ fixture: ChatFixture, isObserved: Bool = true) async throws {
        let backend = ScriptedBackend()
        self.backend = backend
        controller = try fixture.makeController(backendFactory: { _, _ in backend }, host: AllowingHost())
        runner = try #require(await controller.managementRuntime as? AgentCoreSessionRunner)
        if isObserved {
            await startCall()
        }
    }

    var events: [LiveCallSessionEvent] { log.withLock { $0 } }
    var queued: [ChatSpokenRequest] { queue.withLock { $0 } }

    func startCall() async {
        let observer = LiveCallSessionObserver { event in
            self.log.withLock { $0.append(event) }
        }
        await observer.start(on: controller)
        call.withLock { $0 = Task { await observer.stopWhenCancelled() } }
    }

    func endCall() async {
        let call = call.withLock { $0 }
        call?.cancel()
        await call?.value
    }

    func submit(_ request: ChatSpokenRequest) async -> ChatSpokenRequestOutcome {
        await controller.submitSpokenRequest(request) { request in
            self.queue.withLock {
                $0.append(request)
                return .queued(position: $0.count)
            }
        }
    }

    func runTurn(
        _ prompt: String,
        channelInstruction: String? = nil,
        spoken: ChatSpokenRequest? = nil,
        script: @escaping ScriptedBackend.Script
    ) async throws {
        await backend.follow(script)
        _ = try await controller.runTurn(ChatTurnRequest(
            prompt: prompt,
            sessionConfiguration: await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil),
            turnInstructionProvider: { channelInstruction },
            spokenRequest: spoken
        ))
    }

    /// A call of `toolName` that needs the consent of the user.
    func consent(
        for toolName: String,
        ofSubAgent: Bool = false,
        sessionID: String? = nil
    ) async -> AgentToolAuthorizationRequest {
        let current = await controller.sessionID
        let sessionID = sessionID ?? current
        return AgentToolAuthorizationRequest(
            sessionID: ofSubAgent ? "child" : sessionID,
            toolCallID: "call",
            toolName: toolName,
            title: "Run",
            kind: "execute",
            command: "a secret command",
            workingDirectory: "/tmp",
            delegatedIdentity: ofSubAgent ? .init(agentID: "agent", rootSessionID: sessionID) : nil
        )
    }
}

/// The user allows everything, for good.
private struct AllowingHost: ChatInteractionHost {
    var capabilities: ChatChannelCapabilities { [.toolConsent] }

    func requestToolConsent(_: AgentToolAuthorizationRequest) async -> ChatConsentDecision? { .allowAlways }
}

/// A backend whose turns the test writes, with a tool executor, and so a shared
/// chat, of its own.
private actor ScriptedBackend: InertAgentBackend, DirectToolRuntimeBackend {
    typealias Script = @Sendable (Turn) async throws -> Void

    struct Turn: Sendable {
        let sessionID: String
        let executor: DirectToolExecutor
        let text: Text
        let onEvent: @Sendable (DirectAgentEvent) async -> Void

        func write(_ content: String) async {
            text.value.withLock { $0 += content }
            await onEvent(.content(content))
        }

        func runTool() async -> DirectAgentToolResult {
            let call = DirectAgentToolCall(
                id: UUID().uuidString, name: "todo.read", argumentsObject: [:], argumentsJSON: "{}"
            )
            await onEvent(.toolCallStarted(call))
            let result = await executor.execute(
                sessionID: sessionID, toolCall: call, workingDirectory: FileManager.default.temporaryDirectory
            )
            await onEvent(.toolCallCompleted(call, result))
            return result
        }
    }

    final class Text: Sendable {
        let value = Mutex("")
    }

    let toolExecutor = DirectToolExecutor(
        subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
    )
    private var script: Script?
    private(set) var prompts: [(text: String, instruction: String?)] = []

    func activeToolDescriptors() async -> [DirectToolDescriptor] { [] }

    func follow(_ script: @escaping Script) {
        self.script = script
    }

    func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        // The memory of the workspace asks the model too, in a session of its own.
        guard !sessionID.hasPrefix("memory-proposal-") else {
            return DirectAgentResponse(text: "null", stopReason: "end_turn", modelID: "test-model")
        }
        prompts.append((prompt, AgentTurnInstructionContext.currentTurnInstruction))
        let turn = Turn(sessionID: sessionID, executor: toolExecutor, text: Text(), onEvent: onEvent)
        try await script?(turn)
        return DirectAgentResponse(text: turn.text.value.withLock { $0 }, stopReason: "end_turn", modelID: "test-model")
    }
}

/// A channel that implements nothing about requests by voice.
@ChatSessionActor
private final class PlainVoiceHost: VoiceModeSessionHost {
    private let session: ChatSessionController

    init(session: ChatSessionController) {
        self.session = session
    }

    func voiceModeShowSystemMessage(_: String) async {}
    func voiceModeShowFailureMessage(_: String) async {}
    func voiceModeDidStart() async {}
    func voiceModeDidStop() async {}
    func voiceModeChatSession() async -> ChatSessionController? { session }
    nonisolated func voiceModeDeliverSpeakingChanged(_: Bool) async {}
}
