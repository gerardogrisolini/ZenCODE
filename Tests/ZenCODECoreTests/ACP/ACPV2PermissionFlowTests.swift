//
//  ACPV2PermissionFlowTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  Permission requests on a live ACP writer: the version is the one of the
//  connection when the request is made, and a request the agent gives up is
//  cancelled in the client and decides nothing.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

private extension ACPWriter {
    /// Gives up the request `asking` waits for and reads an answer to it before
    /// the writer handles the cancellation: both in one turn of the actor.
    func cancel(_ asking: Task<ChatConsentDecision?, Never>, thenRead response: JSONValue) {
        asking.cancel()
        handleResponse(response)
    }
}

private func request(
    session: String = "session",
    agent: AgentToolAuthorizationRequest.DelegatedIdentity? = nil
) -> AgentToolAuthorizationRequest {
    AgentToolAuthorizationRequest(
        sessionID: session,
        toolCallID: "call_1",
        toolName: "local.exec",
        title: "Run git",
        kind: "execute",
        command: "git push",
        workingDirectory: "/work/project",
        delegatedIdentity: agent
    )
}

private func selected(_ id: JSONValue, _ optionID: String) -> JSONValue {
    .object([
        "jsonrpc": .string("2.0"),
        "id": id,
        "result": .object(["outcome": .object([
            "outcome": .string("selected"),
            "optionId": .string(optionID)
        ])])
    ])
}

@Suite(.timeLimit(.minutes(1)))
struct ACPV2PermissionFlowTests {
    private let transport = ACPWireRecordingTransport()

    private func makeWriter(_ version: ACPProtocolVersion = .v2) async -> ACPWriter {
        let writer = ACPWriter(sink: transport.sink)
        await writer.use(version)
        return writer
    }

    /// The message at `index` of the wire, waited for, and decoded as the
    /// bridge decodes what it reads (a numeric id stays a number).
    private func message(_ index: Int) async throws -> [String: JSONValue] {
        await transport.wait { transport.messageCount > index }
        let messages = transport.decodedMessages
        try #require(messages.count > index)
        let data = try JSONSerialization.data(withJSONObject: messages[index])
        return try #require(JSONDecoder().decode(JSONValue.self, from: data).objectValue)
    }

    @Test
    func theRequestFollowsTheVersionOfTheConnectionWhenItIsMade() async throws {
        try await withIsolatedSupportDirectory {
            let writer = ACPWriter(sink: transport.sink)
            // Built before `initialize`, as the one of the bridge is.
            let broker = ACPPermissionBroker(writer: writer)

            for (index, version) in [ACPProtocolVersion.v1, .v2].enumerated() {
                await writer.use(version)
                async let approved = broker.authorize(request())
                let sent = try await message(index)
                let params = try #require(sent["params"]?.objectValue)
                #expect(sent["method"] == .string("session/request_permission"))
                #expect((params["title"] != nil) == (version == .v2))
                #expect((params["subject"] != nil) == (version == .v2))
                #expect((params["toolCall"] != nil) == (version == .v1))
                await broker.handleResponse(selected(try #require(sent["id"]), "allow_once"))
                #expect(await approved)
            }
        }
    }

    /// The client owns the approvals: an "always" it answers is not asked again
    /// in that session, by a sub-agent neither, and leaves no trace outside it.
    @Test
    func anAlwaysHoldsForTheSessionAndIsNotSaved() async throws {
        try await withIsolatedSupportDirectory {
            let broker = ACPPermissionBroker(writer: await makeWriter())
            async let approved = broker.authorize(request())
            await broker.handleResponse(selected(try #require(try await message(0)["id"]), "allow_always"))
            #expect(await approved)

            #expect(await broker.authorize(request()))
            #expect(await broker.authorize(request(
                session: "child", agent: .init(agentID: "agent", rootSessionID: "session")
            )))
            #expect(transport.messageCount == 1)
            #expect(!FileManager.default.fileExists(atPath: AgentPermissionsManifestStore.permissionsURL().path))

            async let other = broker.authorize(request(session: "other"))
            await broker.handleResponse(selected(try #require(try await message(1)["id"]), "reject_once"))
            #expect(await !other)

            await broker.removeCachedDecisions(sessionID: "session")
            async let again = broker.authorize(request())
            await broker.handleResponse(selected(try #require(try await message(2)["id"]), "reject_once"))
            #expect(await !again)
        }
    }

    /// What `permissions.json` approves is for the channels of ZenCODE: the
    /// client is asked all the same, and its refusal counts. While another
    /// channel (Telegram) drives the session, the file counts again.
    @Test
    func theClientIsAskedWhateverIsSaved() async throws {
        try await withIsolatedSupportDirectory {
            try LocalExecPermissionPolicy.saveAlwaysAllowed(request())
            let saved = try AgentPermissionsManifestStore.loadRequired()
            let broker = ACPPermissionBroker(writer: await makeWriter())
            #expect(await !broker.consentAuthorizer.isAlreadyAuthorized(request()))

            async let approved = broker.authorize(request())
            await broker.handleResponse(selected(try #require(try await message(0)["id"]), "reject_once"))
            #expect(await !approved)

            let chat = AnsweringConsentHost(.denyOnce)
            broker.consentAuthorizer.setConsentHostResolver { _ in chat }
            #expect(await broker.authorize(request()))
            #expect(chat.requests.isEmpty && transport.messageCount == 1)
            #expect(try AgentPermissionsManifestStore.loadRequired() == saved)
        }
    }

    /// The client is told once, its late answer changes nothing, and the same
    /// request is asked again.
    @Test
    func aPermissionTheAgentCancelsDecidesNothing() async throws {
        try await withIsolatedSupportDirectory {
            let broker = ACPPermissionBroker(writer: await makeWriter())
            let asking = Task { await broker.authorize(request()) }
            let sent = try await message(0)
            let id = try #require(sent["id"])

            asking.cancel()
            #expect(await asking.value == false)
            let cancellation = try await message(1)
            #expect(cancellation["method"] == .string("$/cancel_request"))
            #expect(cancellation["params"] == .object(["requestId": id]))
            await broker.handleResponse(selected(id, "allow_always"))

            let again = Task { await broker.authorize(request()) }
            let second = try await message(2)
            #expect(second["method"] == .string("session/request_permission"))
            await broker.handleResponse(selected(try #require(second["id"]), "reject_once"))
            #expect(await again.value == false)
            #expect(!LocalExecPermissionPolicy.isAlwaysAllowed(request()))
        }
    }

    /// An answer that was already on its way when the request was given up.
    @Test
    func anAnswerReadAfterTheCancellationDecidesNothing() async throws {
        let writer = await makeWriter()
        let settled = Mutex<[ChatConsentDecision?]>([])
        let host = ACPConsentHost(writer: writer, presentation: ACPPermissionPresentation(
            announce: { _ in },
            knowsToolCall: { _ in true },
            settle: { _, decision in settled.withLock { $0.append(decision) } }
        ))
        let asking = Task { await host.requestToolConsent(request()) }
        let sent = try await message(0)

        await writer.cancel(asking, thenRead: selected(try #require(sent["id"]), "allow_always"))

        #expect(await asking.value == nil)
        #expect(settled.withLock { $0 } == [nil])
    }

    /// Neither a `cancelled` outcome nor an error approves, and neither is
    /// remembered.
    @Test(arguments: [true, false])
    func aRequestWithoutAChoiceApprovesNothing(isError: Bool) async throws {
        try await withIsolatedSupportDirectory {
            let broker = ACPPermissionBroker(writer: await makeWriter())
            for index in 0 ..< 2 {
                async let approved = broker.authorize(request())
                let sent = try await message(index)
                var response: [String: JSONValue] = ["jsonrpc": .string("2.0"), "id": try #require(sent["id"])]
                if isError {
                    response["error"] = .object(["code": .number(-32603), "message": .string("No prompt.")])
                } else {
                    response["result"] = .object(["outcome": .object(["outcome": .string("cancelled")])])
                }
                await broker.handleResponse(.object(response))
                #expect(await !approved)
            }
        }
    }

    /// The elicitation keeps its shape, and the agent cancels it in the client
    /// when it gives the offer up.
    @Test
    func theGraphOfferTheAgentGivesUpIsCancelledInTheClient() async throws {
        let host = ACPResumableTaskGraphChoiceHost(
            writer: await makeWriter(),
            sessionID: "session",
            supportsForm: true
        )
        let items = [ChatChoiceItem(id: "graph", title: "Plan")]
        let choosing = Task { await host.chooseOne(title: "Resume?", items: items, selectedID: nil) }
        let sent = try await message(0)
        #expect(sent["method"] == .string("elicitation/create"))
        #expect(sent["params"] == ACPResumableTaskGraphChoiceHost.elicitationParams(
            sessionID: "session",
            title: "Resume?",
            items: items
        ))

        choosing.cancel()
        #expect(await choosing.value == nil)
        let cancellation = try await message(1)
        #expect(cancellation["method"] == .string("$/cancel_request"))
        #expect(cancellation["params"] == .object(["requestId": try #require(sent["id"])]))
    }
}
