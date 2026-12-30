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
