//
//  SessionToolNewsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  Which news of a guided session is work of the one that guides it.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct SessionToolNewsTests {
    @Test
    func theEndOfATurnIsToldOnceAsWorkOfWhoStartedIt() {
        var news = SessionToolNews(surface: .app, snapshot: Self.snapshot(turn: 1, isGenerating: false))

        news.turnWillStart(isWorkOfController: true)
        #expect(news.update(from: Self.snapshot(turn: 2, isGenerating: true), userOnlyRequestIDs: []).events.isEmpty)
        // The session is done, but the channel has not closed the turn yet.
        let done = Self.snapshot(turn: 2, isGenerating: false)
        #expect(news.update(from: done, userOnlyRequestIDs: []).events.isEmpty)

        let guided = news.turnDidEnd(failure: nil, in: done, userOnlyRequestIDs: []).events
        #expect(guided.map(\.kind) == [.turnEnded])
        #expect(guided.first?.isWorkOfController == true)
        #expect(news.update(from: done, userOnlyRequestIDs: []).events.isEmpty)

        // A turn that the channel did not start, such as one of the live voice,
        // is work of the user, whoever started the one before.
        _ = news.update(from: Self.snapshot(turn: 3, isGenerating: true), userOnlyRequestIDs: [])
        let own = news.update(from: Self.snapshot(turn: 3, isGenerating: false), userOnlyRequestIDs: []).events
        #expect(own.map(\.kind) == [.turnEnded])
        #expect(own.first?.isWorkOfController == false)
    }

    @Test
    func aLineOfTheControllerCountsTheLastTurnAndEachAnswerOnItsOwn() {
        var news = SessionToolNews(surface: .app, snapshot: Self.snapshot(turn: 1, isGenerating: false))
        // Only after a turn of the controller may a line of it answer a question
        // that the session waits for.
        #expect(!news.isTurnOfController)
        news.turnWillStart(isWorkOfController: true)
        _ = news.turnDidEnd(failure: nil, in: Self.snapshot(turn: 2, isGenerating: false), userOnlyRequestIDs: [])
        #expect(news.isTurnOfController)
        _ = news.update(from: Self.snapshot(turn: 3, isGenerating: true), userOnlyRequestIDs: [])
        #expect(!news.isTurnOfController)

        // The controller knows of the menu it answered, even when a later answer
        // came too late.
        news.lineWillStart()
        news.controllerDidAnswer()
        news.controllerDidAnswer()
        news.controllerAnsweredNothing()
        #expect(news.lineDidEndWithoutTurn("/models", title: nil) == nil)
    }

    @Test
    func everyMessageOfTheSharedChatIsAnEventAndOnlyOneToTheUserIsANotice() {
        var news = SessionToolNews(surface: .app)
        news.turnWillStart(isWorkOfController: true)
        let worker = AgentSharedChat.Participant(id: "a1", name: "Worker", kind: .agent)
        let reviewer = AgentSharedChat.Participant(id: "a2", name: "Reviewer", kind: .agent)
        let coordinatorID = AgentSharedChat.coordinatorID(for: "room")
        let text = String(repeating: "All the text. ", count: 100)
        let toAgent = AgentSharedChat.Message(
            roomID: "room", sender: worker, recipientIDs: [reviewer.id], text: text
        )
        let toUser = AgentSharedChat.Message(
            roomID: "room", sender: worker, recipientIDs: [AgentSharedChat.operatorID(for: "room")], text: "Done."
        )
        let ofController = AgentSharedChat.Message(
            roomID: "room",
            sender: AgentSharedChat.implicitOperator(roomID: "room"),
            recipientIDs: [coordinatorID],
            text: "Go on."
        )
        news.controllerWrites(ofController.id)
        let messages = [toAgent, toUser, ofController]

        let events = news.sharedChatDidGrow(messages, participants: [reviewer.id: reviewer], title: nil)
        #expect(events.map(\.kind) == [.chat, .message, .chat])
        #expect(events.compactMap(\.chat?.message) == messages)
        #expect(events.first?.chat?.route.hasPrefix("Worker [") == true)
        #expect(events.first?.chat?.route.hasSuffix("] → Reviewer") == true)
        #expect(events.map(\.isNotice) == [false, true, false])
        // The model knows what the controller wrote.
        #expect(events.map(\.isToldToModel) == [true, true, false])

        // A room that is observed again sends its messages again.
        #expect(news.sharedChatDidGrow(messages, participants: [:], title: nil).isEmpty)
    }

    /// Only a request that waits for the user in work of the controller leaves its
    /// session, whole or not at all.
    @Test
    func onlyWorkOfTheControllerCarriesWhatTheUserIsAsked() throws {
        func event(
            for request: ChatPendingRequest, isWorkOfController: Bool, isUserOnly: Bool = true
        ) -> SessionToolEvent? {
            var news = SessionToolNews(surface: .app, snapshot: Self.snapshot(turn: 1, isGenerating: false))
            news.turnWillStart(isWorkOfController: isWorkOfController)
            var snapshot = Self.snapshot(turn: 2, isGenerating: true)
            snapshot.pendingRequests = [request]
            return news.update(from: snapshot, userOnlyRequestIDs: isUserOnly ? [request.id] : []).events.first
        }
        func consent(_ command: String) -> ChatPendingRequest {
            ChatPendingRequest(kind: .toolConsent(AgentToolAuthorizationRequest(
                sessionID: "session", toolCallID: "call", toolName: "local.exec", title: "Run", kind: "execute",
                command: command, workingDirectory: "/tmp"
            )))
        }

        let request = consent("ls")
        let asked = try #require(event(for: request, isWorkOfController: true))
        #expect(asked.needsUser)
        #expect(asked.userRequest == SessionToolUserRequest(request))
        #expect(asked.userRequest?.id == request.id)

        #expect(event(for: request, isWorkOfController: false)?.needsUser == true)
        #expect(event(for: request, isWorkOfController: false)?.userRequest == nil)
        // One that a call can answer is not asked of the user.
        let menu = ChatPendingRequest(kind: .chooseOne(
            title: "Model", items: [ChatChoiceItem(id: "a", title: "Alpha")], selectedID: nil
        ))
        let question = try #require(event(for: menu, isWorkOfController: true, isUserOnly: false))
        #expect(question.isWorkOfController && question.userRequest == nil)

        let long = try #require(event(
            for: consent(String(repeating: "x", count: SessionToolUserRequest.maximumBytes)),
            isWorkOfController: true
        ))
        #expect(long.needsUser && long.userRequest == nil)
    }

    private static func snapshot(turn: Int, isGenerating: Bool) -> ChatSessionSnapshot {
        var snapshot = ChatSessionSnapshot(
            sessionID: "session",
            epoch: 1,
            firstRetainedSequence: 0,
            workspace: URL(filePath: "/tmp"),
            activeChannel: .app,
            state: ChatSessionState()
        )
        snapshot.turn.turnID = turn
        snapshot.turn.isGenerating = isGenerating
        if !isGenerating {
            snapshot.log = [ChatTurnEntry(sequence: turn, turnID: turn, kind: .turnPhase(.finishing))]
        }
        return snapshot
    }
}
