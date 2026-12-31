//
//  TerminalGuidedRequestTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  A request that only the user decides, on both sides of a link between two
//  terminals: the guided one asks it and takes the user's decision, the one
//  that guides keeps it for Telegram and sends that decision back.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct TerminalGuidedRequestTests {
    @Test
    func theUsersDecisionAnswersAConsentAndClosesTheQuestionOfTheTerminal() async throws {
        try await ChatFixture.run { fixture in
            let invitation = try await SessionLinkInvitation()
            async let accepted = invitation.accept(timeout: .seconds(30))
            let chat = try await Self.chat(in: fixture, linkedTo: invitation.path)
            // The card of the terminal waits for a key until it is cancelled.
            let isCardClosed = Mutex(false)
            await chat.permissionAuthorizer.terminalHost.setConsentReader { _ in
                try? await Task.sleep(for: .seconds(60))
                isCardClosed.withLock { $0 = Task.isCancelled }
                return nil
            }
            // Linked as during the startup: no loop consumes events.
            await chat.connectSessionLinkIfNeeded()
            let peer = try await accepted
            defer { peer.close() }

            let consent = await Self.consent(of: chat.sessionID, in: fixture)
            let isApproved = Task { await chat.permissionAuthorizer.authorize(consent) }
            var asked: SessionToolUserRequest?
            for await event in peer.events {
                asked = event.userRequest
                if asked != nil { break }
            }
            peer.sendDecision(.allowOnce, forRequest: try #require(asked).id)

            #expect(await isApproved.value)
            #expect(isCardClosed.withLock { $0 })
            await chat.sessionLink?.close()
        }
    }

    @Test
    func aRequestOfAGuidedSessionWaitsInTheSlotAndItsAnswerGoesBackOnTheLink() async throws {
        try await ChatFixture.run { fixture in
            let tools = TerminalSessionTools(workingDirectory: fixture.workspace)
            let chat = try await Self.chat(in: fixture, sessionTools: tools)
            let (decisions, decided) = AsyncStream<(UUID, SessionToolUserAnswer)>.makeStream()
            let invitation = try await SessionLinkInvitation()
            async let accepted = invitation.accept(timeout: .seconds(30))
            let client = try await SessionLinkClient.connect(
                path: invitation.path,
                handler: { _ in "" },
                onDecision: { decided.yield(($0, $1)) }
            )
            defer { client.close() }
            _ = try await tools.add(
                peer: accepted,
                tab: TerminalTab(host: .tmux, id: "@1"),
                project: fixture.workspace,
                among: [fixture.workspace]
            )

            // Also without the `sessions` group: the user decides, not the model.
            let request = try #require(SessionToolUserRequest(ChatPendingRequest(
                id: UUID(),
                kind: .toolConsent(Self.consent(of: "guided", in: fixture))
            )))
            let id = request.id.uuidString.lowercased()
            try client.send(SessionToolEvent(
                kind: .request,
                label: "waits for you",
                text: "",
                request: id,
                needsUser: true,
                isWorkOfController: true,
                userRequest: request
            ))
            while await chat.sessionHost.guidedRequests(in: chat.terminalSlotID).isEmpty {
                await Task.yield()
            }
            let guided = await chat.sessionHost.guidedRequests(in: chat.terminalSlotID)[0]
            #expect(guided.request == request)
            await guided.answer(.allowOnce)
            let decision = await decisions.first { _ in true }
            #expect(decision?.0 == request.id)
            #expect(decision?.1 == .allowOnce)

            // Ended in its session: the user is asked no more.
            try client.send(SessionToolEvent(kind: .requestEnded, label: "waits no more", text: "", request: id))
            while await !chat.sessionHost.guidedRequests(in: chat.terminalSlotID).isEmpty {
                await Task.yield()
            }
        }
    }

    private static func consent(of sessionID: String, in fixture: ChatFixture) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: sessionID,
            toolCallID: "call",
            toolName: "local.exec",
            title: "Run",
            kind: "execute",
            command: "ls",
            workingDirectory: fixture.workspace.path
        )
    }

    /// A terminal chat that never reads the real terminal.
    @ChatSessionActor
    private static func chat(
        in fixture: ChatFixture,
        linkedTo sessionLinkPath: String? = nil,
        sessionTools: TerminalSessionTools? = nil
    ) throws -> TerminalChat {
        let link = sessionLinkPath.map { ["--session-link", $0] } ?? []
        let configuration = try AgentConfiguration.withoutPersistedConfiguration(
            arguments: ["zen", "--model", "test-model", "--working-directory", fixture.workspace.path] + link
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
            permissionAuthorizer: LocalExecPermissionAuthorizer(inputOwnership: TerminalConsentInputOwnership()),
            sessionTools: sessionTools
        )
    }
}
