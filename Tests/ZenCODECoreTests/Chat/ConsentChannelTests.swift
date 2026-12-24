//
//  ConsentChannelTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  A request exists only because a gate found that a call needs the user's
//  consent, so every channel asks it, whatever tool it names. The tool here is
//  one the core has never heard of: an approval by name would let it through.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ConsentChannelTests {
    /// Runs the gated tool of the fixture with `handler` as the only consent and
    /// says whether the feature ran it. `delegated` makes the caller a sub-agent
    /// of that root session.
    private static func runsGatedTool(
        _ fixture: ConsentGateFixture,
        delegatedBy rootSessionID: String? = nil,
        handler: @escaping AgentToolAuthorizationHandler
    ) async -> Bool {
        let executor = DirectToolExecutor(
            authorizationHandler: handler,
            swiftFeatureRuntime: fixture.runtime,
            sharedChatSenderID: rootSessionID == nil ? nil : "agent-1",
            sharedChatRootSessionID: rootSessionID,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
        let before = fixture.invocations().count
        let result = await executor.execute(
            sessionID: "session", toolCall: ConsentGateFixture.toolCall("fixture.gated"), workingDirectory: fixture.root
        )
        let ran = fixture.invocations().count == before + 1
        #expect(result.status == (ran ? .completed : .permissionDenied))
        return ran
    }

    @Test
    func theTerminalAsks() async throws {
        try await ConsentGateFixture.run { fixture in
            for (key, runs) in [("c", false), ("r", true)] {
                let prompts = Mutex<[String]>([])
                let authorizer = LocalExecPermissionAuthorizer()
                await authorizer.setConsentReader { prompt in
                    prompts.withLock { $0.append(prompt) }
                    return key
                }
                #expect(await Self.runsGatedTool(fixture) { await authorizer.authorize($0) } == runs)
                #expect(prompts.withLock { $0.count } == 1)
                #expect(prompts.withLock { $0.first?.contains("fixture gated") } == true)
            }
        }
    }

    // MARK: - A long command

    /// The end of a long command reaches the operator on every channel, or what is
    /// missing says so: a request is never shown as if its beginning were all.
    @Test
    func everyChannelShowsTheEndOfALongCommand() throws {
        func request(length: Int) -> AgentToolAuthorizationRequest {
            DirectToolExecutor.genericAuthorizationRequest(
                sessionID: "session",
                toolCall: ConsentGateFixture.toolCall(
                    "sample.push", ["value": String(repeating: "word ", count: length / 5) + "the-end"]
                ),
                workingDirectory: FileManager.default.temporaryDirectory
            )
        }
        let long = request(length: 50_000)

        // The terminal card, whole and on a screen it does not fit, and the text
        // the sheet of the app scrolls.
        let card = LocalExecPermissionAuthorizer.terminalPrompt(for: long)
        #expect(card.contains("the-end"))
        #expect(card.count > long.command.count)
        let rows = TerminalDialogPresentation(prompt: card).visibleLines(columns: 200, capacity: 12)
        #expect(rows.count == 12 && rows[1] == "…")
        #expect(rows.contains { $0.contains("the-end") })
        #expect(ChatConsentCommandLine(request: long).text == long.command)

        // The ACP client, with the call it knows and with one it does not.
        for clientKnowsCall in [true, false] {
            let params = try JSONEncoder().encode(JSONValue.acpValue(
                from: ACPConsentHost.permissionParams(for: long, clientKnowsCall: clientKnowsCall)
            ))
            #expect(String(decoding: params, as: UTF8.self).contains("the-end"))
        }

        // Telegram, in a turn: as many rich messages as it needs up to a number,
        // and beyond it a notice.
        func richText(_ request: AgentToolAuthorizationRequest) -> [String] {
            PresentationDocument(markdown: TerminalTelegramPermissionBroker.permissionRequestMessage(request: request))
                .pages(within: TerminalTelegramRichMessageRenderer.messageBudget).map(\.plainText)
        }
        let pages = richText(long)
        #expect(pages.count > 1)
        #expect(pages.joined().contains("the-end") && pages.joined().contains("/deny"))
        #expect(richText(request(length: 200_000)).last?.hasSuffix("Response truncated.") == true)
        // And outside a turn: plain messages, all of them within the limit.
        let pieces = TerminalTelegramAPIClient.messageTextPieces(
            TerminalTelegramPermissionBroker.permissionRequestMessage(request: long)
        )
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { TerminalTelegramAPIClient.boundedMessageText($0) == $0 })
        #expect(pieces.last?.contains("the-end") == true && pieces.last?.contains("/deny") == true)
    }

    // MARK: - Without an operator

    /// Every "Always" is saved, so every operation can be approved in advance.
    @Test
    func theDiagnosticAdvisesToPreApprove() {
        for (toolName, covered) in [
            ("local.exec", "every executable identity in this request"), ("sample.push", "this exact request")
        ] {
            let message = LocalExecPermissionPolicy.nonInteractiveConsentMessage(for: AgentToolAuthorizationRequest(
                sessionID: "session", toolCallID: "1", toolName: toolName, title: "T", kind: "execute",
                command: "the command", workingDirectory: "/tmp"
            ))
            #expect(message.contains("the command"))
            #expect(message.hasSuffix("To pre-approve it, run in an interactive session and choose [A]lways. "
                + "Always: remember \(covered) across sessions."))
        }
    }

    /// No operator: refused, and still refused when asked again.
    @Test
    func withoutAnOperatorTheCallIsRefused() async throws {
        try await ConsentGateFixture.run { fixture in
            let authorizer = LocalExecPermissionAuthorizer()
            #expect(await !Self.runsGatedTool(fixture) { await authorizer.authorizeNonInteractively($0) })

            let host = ChatRefusingInteractionHost()
            let consent = ChatToolConsentAuthorizer(host: host)
            #expect(await !Self.runsGatedTool(fixture) { await consent.authorize($0) })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theACPClientIsAsked() async throws {
        try await ConsentGateFixture.run { fixture in
            let (messages, sent) = AsyncStream.makeStream(of: Data.self)
            let broker = ACPPermissionBroker(writer: ACPWriter { sent.yield($0) })
            var received = messages.makeAsyncIterator()
            for (option, runs) in [("reject_once", false), ("allow_once", true)] {
                async let ran = Self.runsGatedTool(fixture) { await broker.authorize($0) }
                let message = try #require(await received.next())
                let request = try JSONDecoder().decode(JSONValue.self, from: message)
                #expect(request.objectValue?["method"] == .string("session/request_permission"))
                #expect(String(decoding: message, as: UTF8.self).contains("fixture gated"))
                await broker.handleResponse(.object([
                    "id": try #require(request.objectValue?["id"]),
                    "result": .object(["outcome": .object([
                        "outcome": .string("selected"), "optionId": .string(option)
                    ])])
                ]))
                #expect(await ran == runs)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theTelegramChatIsAsked() async throws {
        try await ConsentGateFixture.run { fixture in
            let chat = TelegramChat()
            for (reply, outcome) in [("/deny", TerminalTelegramPermissionOutcome.denied), ("/allow", .allowedOnce)] {
                async let ran = Self.runsGatedTool(fixture) { request in
                    let answer = await chat.ask(request)
                    #expect(answer == outcome)
                    return answer == .allowedOnce
                }
                #expect(await chat.nextMessage()?.contains("fixture gated") == true)
                await chat.reply(reply)
                #expect(await ran == (outcome == .allowedOnce))
            }
        }
    }

    /// A sub-agent asks the operator of the session that started it, and nobody
    /// when that session is unknown. Full access asks for no tool, this one
    /// included.
    @Test
    func aSubAgentAsksTheOperatorOfItsRootSession() async throws {
        try await ConsentGateFixture.run { fixture in
            let host = AnsweringConsentHost(.denyOnce)
            let consent = ChatToolConsentAuthorizer(host: host)
            let runner = AgentCoreSessionRunner(
                defaultToolAuthorizationHandler: { await consent.authorize($0) },
                backendFactory: { _, _ in TurnLifecycleBackend(log: TestLog()) },
                taskGraphStore: nil,
                sessionTurnLease: AgentSessionTurnLease(),
                memoryGraphStoreRegistry: MemoryGraphStoreRegistry()
            )
            try await runner.createSession(configuration: AgentCoreSessionConfiguration(
                sessionID: "root", modelID: "model", workingDirectory: fixture.root, systemPrompt: nil,
                cacheKey: nil, history: [], allowedToolNames: nil
            ))
            let authorize: AgentToolAuthorizationHandler = { await runner.authorizeTool($0) }

            #expect(await !Self.runsGatedTool(fixture, delegatedBy: "root", handler: authorize))
            #expect(host.requests.map(\.title) == ["[agent agent-1] Fixture"])
            #expect(await !Self.runsGatedTool(fixture, delegatedBy: "elsewhere", handler: authorize))
            #expect(await !Self.runsGatedTool(fixture, handler: authorize))
            #expect(host.requests.count == 1)

            await runner.setLocalExecAccessMode(.fullAccess)
            #expect(await Self.runsGatedTool(fixture, delegatedBy: "root", handler: authorize))
            await runner.setLocalExecAccessMode(.standard)
            #expect(await !Self.runsGatedTool(fixture, delegatedBy: "root", handler: authorize))
            #expect(host.requests.count == 2)
            await runner.shutdown()
        }
    }

    /// "Always" is saved and covers the exact request from then on: in every
    /// session, folder, and agent, after a restart, and without an operator.
    /// Removing it from the file withdraws it at once.
    @Test
    func alwaysIsSavedAndCoversTheExactRequestEverywhere() async throws {
        try await withIsolatedSupportDirectory {
            func request(
                _ command: String, tool: String = "sample.push", session: String = "session",
                directory: String = "/tmp", agent: AgentToolAuthorizationRequest.DelegatedIdentity? = nil
            ) -> AgentToolAuthorizationRequest {
                AgentToolAuthorizationRequest(
                    sessionID: session, toolCallID: UUID().uuidString, toolName: tool, title: "Push",
                    kind: "destructive", command: command, workingDirectory: directory, delegatedIdentity: agent
                )
            }
            let host = AnsweringConsentHost(.allowAlways)
            let first = ChatToolConsentAuthorizer(host: host)
            #expect(await !first.isAlreadyAuthorized(request("push main")))
            #expect(await first.authorizationOutcome(for: request("push main")) == .allowedAlways)
            #expect(try AgentPermissionsManifestStore.loadRequired().allowedOperations
                == [.init(tool: "sample.push", command: "push main")])

            await first.removeAllCachedDecisions()
            let refusing = AnsweringConsentHost(.denyOnce)
            for authorizer in [first, ChatToolConsentAuthorizer(host: refusing)] {
                #expect(await authorizer.isAlreadyAuthorized(request("push main", session: "other")))
                #expect(await authorizer.isAlreadyAuthorized(request("push main", directory: "/elsewhere")))
                #expect(await authorizer.isAlreadyAuthorized(
                    request("push main", agent: .init(agentID: "agent", rootSessionID: "root"))
                ))
                #expect(await authorizer.nonInteractiveOutcome(for: request("push main")) == .allowedAlways)
                #expect(await !authorizer.isAlreadyAuthorized(request("push other")))
                #expect(await !authorizer.isAlreadyAuthorized(request("push main", tool: "other.push")))
                #expect(await !authorizer.isAlreadyAuthorized(request("push main", tool: "local.exec")))
            }
            #expect(host.requests.count == 1 && refusing.requests.isEmpty)

            // An executable approved later leaves the operation in the file.
            #expect(await first.authorizationOutcome(for: request("ls -l", tool: "local.exec")) == .allowedAlways)
            let saved = try AgentPermissionsManifestStore.loadRequired()
            #expect(saved.localExecAllowedCommands == ["ls"] && saved.allowedOperations.count == 1)

            try FileManager.default.removeItem(at: AgentPermissionsManifestStore.permissionsURL())
            #expect(await !first.isAlreadyAuthorized(request("push main")))
        }
    }

    /// A shell command whose executables cannot all be told is saved whole: it
    /// approves neither a part of it nor another command.
    @Test
    func alwaysSavesACommandThatCannotBeAnalyzedWhole() async throws {
        try await withIsolatedSupportDirectory {
            func request(_ command: String) -> AgentToolAuthorizationRequest {
                AgentToolAuthorizationRequest(
                    sessionID: "session", toolCallID: UUID().uuidString, toolName: "local.exec", title: "Run",
                    kind: "execute", command: command, workingDirectory: "/tmp"
                )
            }
            let nested = (0 ..< 40).reduce("rm x") { inner, _ in "$(\(inner))" }
            let command = "ls \(nested)"
            #expect(LocalExecPermissionPolicy.alwaysGrant(for: request(command))
                == .operation(.init(tool: "local.exec", command: command)))
            let consent = ChatToolConsentAuthorizer(host: AnsweringConsentHost(.allowAlways))
            #expect(await consent.authorizationOutcome(for: request(command)) == .allowedAlways)
            let saved = try AgentPermissionsManifestStore.loadRequired()
            #expect(saved.localExecAllowedCommands.isEmpty && saved.allowedOperations.map(\.command) == [command])
            #expect(await consent.isAlreadyAuthorized(request(command)))
            #expect(await !consent.isAlreadyAuthorized(request("ls")))
            #expect(await !consent.isAlreadyAuthorized(request(command + "; rm y")))
        }
    }

    /// An approval that cannot be saved still holds until the process ends, and
    /// the unreadable file is left alone.
    @Test
    func anApprovalThatCannotBeSavedLastsForTheProcess() async throws {
        try await withIsolatedSupportDirectory {
            let url = AgentPermissionsManifestStore.permissionsURL()
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("not json".utf8).write(to: url)
            func request(_ session: String) -> AgentToolAuthorizationRequest {
                AgentToolAuthorizationRequest(
                    sessionID: session, toolCallID: UUID().uuidString, toolName: "sample.push", title: "Push",
                    kind: "destructive", command: "push", workingDirectory: "/tmp"
                )
            }
            let consent = ChatToolConsentAuthorizer(host: AnsweringConsentHost(.allowAlways))
            #expect(await consent.authorizationOutcome(for: request("one")) == .allowedAlways)
            await consent.removeCachedDecisions(sessionID: "one")
            #expect(await consent.isAlreadyAuthorized(request("two")))
            #expect(try Data(contentsOf: url) == Data("not json".utf8))
            #expect(await !ChatToolConsentAuthorizer(host: AnsweringConsentHost(.denyOnce))
                .isAlreadyAuthorized(request("one")))
        }
    }

    // MARK: - Workspace access in the chat

    /// The access to the workspace folder is a question of the chat like any
    /// other: it is asked, answered yes or no, and withdrawn.
    @Test(.timeLimit(.minutes(1)))
    func theChatIsAskedForTheWorkspaceFolder() async {
        let chat = TelegramChat()
        let request = TelegramChannel.workspaceAccessAuthorization(
            ChatWorkspaceAccessRequest(workspaceURL: URL(fileURLWithPath: "/tmp/project"), toolTitles: ["Files", "Search"]),
            sessionID: "session"
        )

        async let refused = chat.ask(request)
        let question = await chat.nextMessage() ?? ""
        #expect(question.contains("Allow the session's tools to use /tmp/project (Files, Search)"))
        for command in ["/allow", "/always", "/deny"] {
            #expect(question.contains(command))
        }
        await chat.reply("/deny")
        #expect(await refused == .denied)

        let withdrawn = Task { await chat.ask(request) }
        #expect(await chat.nextMessage() != nil)
        withdrawn.cancel()
        #expect(await withdrawn.value == .cancelled)
        #expect(LocalExecPermissionPolicy.alwaysGrant(for: request)
            == .operation(.init(tool: "workspace.access", command: "/tmp/project")))

        async let allowed = chat.ask(request)
        #expect(await chat.nextMessage() != nil)
        await chat.reply("/always")
        #expect(await allowed == .allowedAlways)
    }

    /// A refused folder takes the tools that need it out of the selection and
    /// nothing else: the session goes on.
    @Test
    func aRefusedWorkspaceFolderLeavesTheSessionUsable() async throws {
        try await ChatFixture.run { fixture in
            let host = FolderRefusingHost()
            let controller = try fixture.makeController(host: host)
            let items = await controller.toolSelectionItems()
            let needsFolder = Set(items.filter(\.requiresWorkspaceAccess).map(\.key))
            #expect(!needsFolder.isEmpty)

            _ = await controller.selectTools(keys: Set(items.map(\.key)))
            #expect(host.asked.withLock { $0 } == 1)
            let selected = await controller.selection.toolKeys
            #expect(selected.isDisjoint(with: needsFolder))
            #expect(!selected.isEmpty)
            // The next turn is composed as usual, without those tools.
            let names = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil).allowedToolNames
            #expect(names?.isEmpty == false)
            #expect(names?.contains("local.write") == false)
        }
    }
}

/// The linked chat of a Telegram route: what it receives, and its replies to the
/// permission broker.
private actor TelegramChat {
    private let broker = TerminalTelegramPermissionBroker()
    private let lease = TerminalTelegramRouteLease(
        key: TerminalTelegramRouteKey(chatID: 1, userID: 1, roomID: "room"), generation: 1
    )
    private let messages = Mutex<[String]>([])

    nonisolated func ask(_ request: AgentToolAuthorizationRequest) async -> TerminalTelegramPermissionOutcome {
        await broker.authorize(request, lease: lease) { message in
            self.messages.withLock { $0.append(message) }
            return true
        }
    }

    /// The next message, once the broker waits for its reply; `nil` when none
    /// comes in time.
    func nextMessage() async -> String? {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline {
            if await broker.isShowingRequest(on: lease),
               let message = messages.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                return message
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    func reply(_ text: String) async {
        _ = await broker.handleMessage(text, lease: lease)
    }
}

private final class FolderRefusingHost: ChatInteractionHost {
    let asked = Mutex(0)

    var capabilities: ChatChannelCapabilities { [] }

    func requestToolConsent(_: AgentToolAuthorizationRequest) async -> ChatConsentDecision? { nil }

    func requestWorkspaceAccess(_: ChatWorkspaceAccessRequest) async -> Bool {
        asked.withLock { $0 += 1 }
        return false
    }
}
