//
//  SessionLinkTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The local channel between two `zen`: calls and their results, the events,
//  the private folder of an invitation, and the end of the connection.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct SessionLinkTests {
    @Test
    func callsGetTheirOwnResultsAndTheErrorsOfThePeer() async throws {
        let (firstStarted, start) = AsyncStream<Void>.makeStream()
        let (secondAnswered, answer) = AsyncStream<Void>.makeStream()
        let (peer, client) = try await Self.link { call in
            switch call.tool {
            case .list:
                // Answers after the second call: the results come back in the
                // other order.
                start.yield()
                for await _ in secondAnswered {}
                return "first"
            case .status:
                return "\(call.session) \(call.arguments.compactString())"
            default:
                throw SessionToolError("No such session.")
            }
        }
        defer {
            client.close()
            peer.close()
        }

        async let first = peer.call(SessionLinkCall(tool: .list, session: "s1"))
        for await _ in firstStarted { break }
        let second = try await peer.call(
            SessionLinkCall(tool: .status, session: "s2", arguments: .object(["page": .number(2)]))
        )
        answer.finish()
        #expect(second == #"s2 {"page":2}"#)
        #expect(try await first == "first")

        let error = await #expect(throws: SessionToolError.self) {
            try await peer.call(SessionLinkCall(tool: .stop, session: "s1"))
        }
        #expect(error?.errorDescription == "No such session.")
    }

    @Test
    func theFolderOfAnInvitationIsGoneOnceAPeerConnectsOrItIsCancelled() async throws {
        let invitation = try await SessionLinkInvitation()
        #expect(FileManager.default.fileExists(atPath: invitation.path))
        #expect(invitation.path.hasPrefix(AppStorageDirectory.appSupportDirectoryURL().path + "/"))
        async let accepted = invitation.accept(timeout: .seconds(30))
        let client = try await SessionLinkClient.connect(path: invitation.path) { _ in "" }
        let peer = try await accepted
        defer {
            client.close()
            peer.close()
        }
        #expect(!FileManager.default.fileExists(atPath: Self.folder(of: invitation.path)))

        let cancelled = try await SessionLinkInvitation()
        cancelled.cancel()
        #expect(!FileManager.default.fileExists(atPath: Self.folder(of: cancelled.path)))
    }

    @Test
    func thePeerRefusesAFolderThatOthersCanOpen() async throws {
        let invitation = try await SessionLinkInvitation()
        defer { invitation.cancel() }
        let folder = Self.folder(of: invitation.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: folder)

        await #expect(throws: SessionLinkError.unsafeFolder(folder)) {
            try await SessionLinkClient.connect(path: invitation.path) { _ in "" }
        }
    }

    @Test
    func eachSideLearnsThatTheOtherClosedAndTheCallInProgressFails() async throws {
        let first = try await Self.linkWithACallInProgress()
        first.client.close()
        await first.peer.waitUntilClosed()
        await #expect(throws: SessionLinkError.connectionLost) {
            try await first.answer.value
        }
        for await _ in first.callCancelled { break }

        let second = try await Self.linkWithACallInProgress()
        second.peer.close()
        await second.client.waitUntilClosed()
        await #expect(throws: SessionLinkError.connectionLost) {
            try await second.answer.value
        }
        for await _ in second.callCancelled { break }
    }

    @Test
    func anEventWaitsForTheControllerToReadAndTheEventsEndWithTheLink() async throws {
        let (peer, client) = try await Self.link { _ in "" }
        defer { peer.close() }
        let event = SessionToolEvent(
            kind: .request,
            title: "Fix the build",
            label: "it waits for the user",
            text: "It waits for the user.",
            request: "0a1b2c3d",
            needsUser: true,
            isWorkOfController: true
        )
        try client.send(event)
        // A message of a shared chat travels whole, with its label.
        let message = AgentSharedChat.Message(
            roomID: "room",
            sender: AgentSharedChat.Participant(id: "a1", name: "Worker", kind: .agent),
            recipientIDs: [AgentSharedChat.coordinatorID(for: "room")],
            text: "First line.\nSecond line."
        )
        let chat = SessionToolEvent(
            kind: .chat,
            label: "has a chat message",
            text: "A chat message.",
            isWorkOfController: true,
            chat: SessionToolChatMessage(message: message, route: "Worker [18:05:09] → Coordinator")
        )
        try client.send(chat)
        client.close()
        await peer.waitUntilClosed()

        var events: [SessionToolEvent] = []
        for await received in peer.events {
            events.append(received)
        }
        #expect(events == [event, chat])
    }

    @Test
    func theRequestToExitReachesThePeer() async throws {
        let (exits, exit) = AsyncStream<Void>.makeStream()
        let invitation = try await SessionLinkInvitation()
        async let accepted = invitation.accept(timeout: .seconds(30))
        let client = try await SessionLinkClient.connect(path: invitation.path, handler: { _ in "" }) {
            exit.yield()
        }
        let peer = try await accepted
        defer {
            client.close()
            peer.close()
        }

        peer.requestExit()
        // The time limit of the suite fails a request that never arrives.
        for await _ in exits { break }
    }

    /// What the user decides in the chat of the controller about a request of the
    /// peer: both travel whole, and the answer is the one of that request.
    @Test
    func aRequestAndTheDecisionOfTheUserTravelTheLink() async throws {
        let (decisions, decide) = AsyncStream<(UUID, SessionToolUserAnswer)>.makeStream()
        let invitation = try await SessionLinkInvitation()
        async let accepted = invitation.accept(timeout: .seconds(30))
        let client = try await SessionLinkClient.connect(
            path: invitation.path,
            handler: { _ in "" },
            onDecision: { decide.yield(($0, $1)) }
        )
        let peer = try await accepted
        defer {
            client.close()
            peer.close()
        }

        let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let item = ChatChoiceItem(id: "a", title: "Alpha", detail: "first", group: "Resume", isCurrent: true)
        let consent = AgentToolAuthorizationRequest(
            sessionID: "session", toolCallID: "call", toolName: "local.exec", title: "Run", kind: "execute",
            command: "ls -l\n/tmp", workingDirectory: "/tmp"
        )
        let cases: [(ChatPendingRequest.Kind, SessionToolUserAnswer, ChatPendingRequest.Answer?)] = [
            (.toolConsent(consent), .allowOnce, .consent(.allowOnce)),
            (.toolConsent(consent), .allowAlways, .consent(.allowAlways)),
            (.toolConsent(consent), .deny, .consent(.denyOnce)),
            (
                .workspaceAccess(ChatWorkspaceAccessRequest(workspaceURL: folder, toolTitles: ["Files"])),
                .workspaceAccess(granted: false),
                .workspaceAccess(granted: false)
            ),
            (.chooseOne(title: "Tasks", items: [item], selectedID: "a"), .choice(id: "a"), .choice("a")),
            (.chooseOne(title: "Tasks", items: [item], selectedID: nil), .cancelled, nil),
            (.chooseMany(title: "Delete", items: [item], selectedIDs: ["a"]), .choices(ids: ["a"]), .choices(["a"]))
        ]
        var events = peer.events.makeAsyncIterator()
        var received = decisions.makeAsyncIterator()
        for (kind, decision, answer) in cases {
            let request = try #require(SessionToolUserRequest(ChatPendingRequest(kind: kind)))
            let event = SessionToolEvent(kind: .request, label: "", text: "", needsUser: true, userRequest: request)
            try client.send(event)
            #expect(await events.next() == event)

            peer.sendDecision(decision, forRequest: request.id)
            let taken = await received.next()
            #expect(taken?.0 == request.id)
            #expect(taken?.1 == decision)
            #expect(taken?.1.requestAnswer == answer)
            #expect(answer.map(kind.accepts) ?? true)
        }
    }

    private static func folder(of path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    private static func link(
        _ handler: @escaping SessionLinkClient.Handler
    ) async throws -> (SessionLinkPeer, SessionLinkClient) {
        let invitation = try await SessionLinkInvitation()
        async let peer = invitation.accept(timeout: .seconds(30))
        let client = try await SessionLinkClient.connect(path: invitation.path, handler: handler)
        return (try await peer, client)
    }

    /// A link with a call that runs until it is cancelled.
    private static func linkWithACallInProgress() async throws -> (
        peer: SessionLinkPeer,
        client: SessionLinkClient,
        answer: Task<String, any Error>,
        callCancelled: AsyncStream<Void>
    ) {
        let (started, start) = AsyncStream<Void>.makeStream()
        let (callCancelled, cancelled) = AsyncStream<Void>.makeStream()
        let (peer, client) = try await link { _ in
            let (never, end) = AsyncStream<Void>.makeStream()
            start.yield()
            for await _ in never {}
            end.finish()
            cancelled.yield()
            return ""
        }
        let answer = Task { try await peer.call(SessionLinkCall(tool: .read, session: "s1")) }
        for await _ in started { break }
        return (peer, client, answer, callCancelled)
    }
}
