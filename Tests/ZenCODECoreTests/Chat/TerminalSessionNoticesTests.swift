//
//  TerminalSessionNoticesTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What a session is told of those it opened: what starts a turn of its model,
//  and what is not told any more.
//

import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct TerminalSessionNoticesTests {
    @Test
    func onlyWorkThatTheModelCanGoOnWithStartsATurn() {
        for kind in [SessionLinkEvent.Kind.turnEnded, .lineEnded, .message, .request] {
            var notices = TerminalSessionNotices()
            notices.receive(Self.event(kind, "News."), from: "s1", headline: "s1:")
            let prompt = notices.beginTelling()
            #expect(prompt?.contains("s1:\nNews.") == true, "\(kind)")
        }

        // What only the user can do is told with the next notice, and alone
        // starts nothing.
        var notices = TerminalSessionNotices()
        notices.receive(Self.event(.request, "A consent.", request: "a", needsUser: true), from: "s1", headline: "s1:")
        notices.sessionDidClose("s2", headline: "s2:")
        var prompt = notices.beginTelling()
        #expect(prompt == nil)
        notices.receive(Self.event(.turnEnded, "Its turn completed."), from: "s3", headline: "s3:")
        prompt = notices.beginTelling()
        for text in ["s1:\nA consent.", "s2:\n", "s3:\nIts turn completed."] {
            #expect(prompt?.contains(text) == true)
        }
    }

    @Test
    func aNoticeThatIsOverIsNotTold() {
        var notices = TerminalSessionNotices()
        notices.receive(Self.event(.request, "First question.", request: "a"), from: "s1", headline: "s1:")
        notices.receive(Self.event(.request, "Second question.", request: "b"), from: "s1", headline: "s1:")
        notices.receive(Self.event(.requestEnded, "", request: "a"), from: "s1", headline: "s1:")
        notices.receive(Self.event(.turnEnded, "First end."), from: "s1", headline: "s1:")
        notices.receive(Self.event(.turnEnded, "Another session."), from: "s2", headline: "s2:")
        notices.receive(Self.event(.turnEnded, "Last end."), from: "s1", headline: "s1:")
        var prompt = notices.beginTelling() ?? ""
        #expect(!prompt.contains("First"))
        #expect(prompt.contains("Second question.\nLast end.") && prompt.contains("Another session."))

        // The turn fails before the model gets it: only what still is news is
        // told with the next notice.
        notices.receive(Self.event(.requestEnded, "", request: "b"), from: "s1", headline: "s1:")
        notices.receive(Self.event(.turnEnded, "A newer end."), from: "s1", headline: "s1:")
        notices.endTelling(isTold: false)
        prompt = notices.beginTelling() ?? ""
        #expect(!prompt.contains("Second question.") && !prompt.contains("Last end."))
        #expect(prompt.contains("A newer end.") && prompt.contains("Another session."))
        notices.endTelling(isTold: true)
        let next = notices.beginTelling()
        #expect(next == nil)
    }

    @Test
    func theWorkOfTheUserInTheOtherTabIsNoNotice() {
        var notices = TerminalSessionNotices()
        for kind in [SessionLinkEvent.Kind.turnEnded, .message, .request] {
            let event = Self.event(kind, "Of the user.", isWorkOfController: false)
            #expect(!event.isNotice && !event.startsTurn)
            notices.receive(event, from: "s1", headline: "s1:")
        }
        let prompt = notices.beginTelling()
        #expect(prompt == nil)
    }

    private static func event(
        _ kind: SessionLinkEvent.Kind,
        _ text: String,
        request: String? = nil,
        needsUser: Bool = false,
        isWorkOfController: Bool = true
    ) -> SessionLinkEvent {
        SessionLinkEvent(
            kind: kind,
            label: "news",
            text: text,
            request: request,
            needsUser: needsUser,
            isWorkOfController: isWorkOfController
        )
    }
}
