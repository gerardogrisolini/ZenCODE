//
//  TelegramGuidedSessionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  A session that guides others while Telegram drives it, without a network: no
//  message reaches the chat, so nobody can decide there.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct TelegramGuidedSessionTests {
    /// A request that the chat did not get is neither answered nor lost: the
    /// slot keeps it until it ends, whoever drives the slot.
    @Test
    func aRequestThatTheChatDidNotGetIsKeptUnanswered() async throws {
        try await ChatFixture.run { fixture in
            let session = try await Self.session(in: fixture, backend: RecordingBackend())
            let answers = Mutex<[SessionToolUserAnswer]>([])
            let consent = try #require(SessionToolUserRequest(Self.consent))
            let menu = try #require(SessionToolUserRequest(ChatPendingRequest(
                kind: .chooseOne(title: "Open tasks", items: [ChatChoiceItem(id: "a", title: "A")], selectedID: nil)
            )))
            func add(_ request: SessionToolUserRequest, of guided: String) async -> Bool {
                await session.host.addGuidedRequest(request, of: guided, named: "[site]", in: session.slotID) { answer in
                    answers.withLock { $0.append(answer) }
                }
            }

            #expect(await !add(consent, of: "s1"))
            try await session.driveFromTelegram()
            #expect(await add(menu, of: "s2"))
            await session.waitUntilIdle()
            #expect(await session.keptRequestIDs == [consent.id, menu.id])

            await session.takeBackFromTelegram()
            #expect(await session.keptRequestIDs == [consent.id, menu.id])

            await session.host.removeGuidedRequests(of: "s1", in: session.slotID)
            await session.host.removeGuidedRequest(menu.id, in: session.slotID)
            #expect(await session.keptRequestIDs.isEmpty)
            #expect(answers.withLock { $0.isEmpty })
        }
    }

    /// The source of the notices is asked once each time it has something to
    /// tell, and not again because it had nothing, a turn failed, or a question
    /// waits for the user.
    @Test
    func theNoticesStartOneTurnForEachSignal() async throws {
        try await ChatFixture.run { fixture in
            let backend = RecordingBackend()
            let session = try await Self.session(in: fixture, backend: backend)
            let source = NoticeSource()
            await session.host.setNoticeSource(
                SessionToolNoticeSource(begin: { await source.begin() }, end: { await source.end($0) }),
                in: session.slotID
            )

            // While Telegram does not drive the slot nothing asks.
            await session.host.noticesAreReady(in: session.slotID)
            try await session.driveFromTelegram()
            await session.waitUntilIdle()
            #expect(await source.asked == 1)

            // What comes while the source is asked gets a turn of its own.
            await source.hold(["First.", "Second."], whileAsked: {
                await session.host.noticesAreReady(in: session.slotID)
            })
            await session.host.noticesAreReady(in: session.slotID)
            await session.waitUntilIdle()
            #expect(await source.outcomes == [.told, .told])
            #expect(await source.asked == 3)

            await backend.failNextPrompt()
            await source.hold(["Third."])
            await session.host.noticesAreReady(in: session.slotID)
            await session.waitUntilIdle()
            #expect(await source.outcomes == [.told, .told, .failed])
            #expect(await source.asked == 4)

            // The user's next line answers a question: the notices wait.
            await session.setAwaitsReply(true)
            await source.hold(["Fourth."])
            await session.host.noticesAreReady(in: session.slotID)
            await session.waitUntilIdle()
            #expect(await source.asked == 4)

            // The slot is taken back while the source is asked: its prompt ends
            // once, and stays with the source.
            await session.setAwaitsReply(false)
            await source.hold(["Fourth."], whileAsked: { await session.setDriver(.primary) })
            await session.host.noticesAreReady(in: session.slotID)
            await session.waitUntilIdle()
            #expect(await source.outcomes == [.told, .told, .failed, .notStarted])
            #expect(await source.asked == 5)
        }
    }

    // MARK: - Session

    private static let consent = ChatPendingRequest(kind: .toolConsent(AgentToolAuthorizationRequest(
        sessionID: "guided",
        toolCallID: "call",
        toolName: "local.exec",
        title: "Run",
        kind: "execute",
        command: "ls",
        workingDirectory: "/tmp"
    )))

    /// What a session holds for the model, one prompt at a time.
    private actor NoticeSource {
        private(set) var asked = 0
        private(set) var outcomes: [SessionToolNoticeSource.Outcome] = []
        private var prompts: [String] = []
        private var whileAsked: (@Sendable () async -> Void)?

        /// `whileAsked` runs the next time the source is asked.
        func hold(_ prompts: [String], whileAsked: (@Sendable () async -> Void)? = nil) {
            self.prompts = prompts
            self.whileAsked = whileAsked
        }

        func begin() async -> String? {
            asked += 1
            guard !prompts.isEmpty else { return nil }
            let prompt = prompts.removeFirst()
            let whileAsked = whileAsked
            self.whileAsked = nil
            await whileAsked?()
            return prompt
        }

        func end(_ outcome: SessionToolNoticeSource.Outcome) {
            outcomes.append(outcome)
        }
    }

    @ChatSessionActor
    private struct Session {
        let host: ChatSessionHost
        let slotID: ChatSlotID
        let channel: TelegramChannel

        var keptRequestIDs: [UUID] {
            host.guidedRequests(in: slotID).map(\.request.id)
        }

        func setDriver(_ channel: ChatSlotChannel) {
            host.slots[slotID]?.setActiveChannel(channel)
        }

        /// As `/telegram on` does once the link is up.
        func driveFromTelegram() async throws {
            channel.controlState.isActive = true
            channel.activeRouteLease = try await channel.router.create(roomID: "default")
            setDriver(.telegram)
            channel.startDriving()
        }

        func takeBackFromTelegram() async {
            setDriver(.primary)
            await channel.stopDriving()
        }

        func setAwaitsReply(_ awaitsReply: Bool) {
            channel.controller?.pendingPlanApprovalPlanID = awaitsReply ? "plan" : nil
        }

        /// A task that ends starts at once what follows it, which here is little:
        /// more tasks than that are one that starts over and over.
        func waitUntilIdle() async {
            for _ in 0 ..< 20 {
                guard let task = channel.guidedRequestTasks.values.first ?? channel.activeTurnTask else { return }
                await task.value
            }
            Issue.record("The channel never gets idle.")
        }
    }

    @ChatSessionActor
    private static func session(in fixture: ChatFixture, backend: RecordingBackend) throws -> Session {
        let environment = try fixture.makeController().environment
        let host = ChatSessionHost(
            runner: ChatSessionRuntimeFactory.makeSessionRunner(
                toolAuthorizationHandler: nil,
                backendFactory: { _, _ in backend }
            ),
            environment: environment
        )
        host.telegramRouterStorage = TerminalTelegramSessionRouter(linkedChatID: 1, ownerUserID: 1)
        let interactionHost = HeadlessInteractionHost()
        let incarnation = try host.openSlot(
            ChatSlotDescriptor(
                identity: .terminal,
                workingDirectory: fixture.workspace,
                presenter: HeadlessSilentPresenter(),
                interaction: .host(interactionHost),
                authorizer: ChatToolConsentAuthorizer(host: interactionHost)
            ),
            sessionID: "session"
        )
        return Session(
            host: host,
            slotID: incarnation.slotID,
            channel: try #require(host.telegramChannelCreatingIfNeeded(in: incarnation.slotID))
        )
    }
}
