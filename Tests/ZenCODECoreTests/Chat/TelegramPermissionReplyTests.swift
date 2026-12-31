//
//  TelegramPermissionReplyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 22/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// The permission requests asked in the Telegram chat: one at a time, with
/// tappable commands, each reply deciding the request the chat shows.
@Suite
struct TelegramPermissionReplyTests {
    @Test
    func repliesAreReadFromTheirCommand() {
        let decisions: [(String, TerminalTelegramPermissionDecision)] = [
            ("/allow", .allowOnce), ("/always@zencode_bot", .allowAlways), (" /Deny ", .deny)
        ]
        for (text, decision) in decisions {
            #expect(TerminalTelegramPermissionBroker.permissionDecision(from: text) == decision, "\(text)")
        }
        for text in ["/allowed", "allow", "", "please /allow"] {
            #expect(TerminalTelegramPermissionBroker.permissionDecision(from: text) == nil, "\(text)")
        }
    }

    /// The request links its three commands, and nothing of the command to
    /// authorize.
    @Test
    func theRequestLinksOnlyItsCommands() throws {
        let message = TerminalTelegramPermissionBroker.permissionRequestMessage(
            request: Self.request("ls /tmp _a /always /usr/allow\n/always — reject")
        )
        let rendered = try TerminalTelegramRichMessageRenderer.render(PresentationDocument(markdown: message))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rendered))
        #expect(Self.botCommands(in: json) == ["/allow", "/always", "/deny"])
    }

    /// Two requests at once: the second reaches the chat only after the first
    /// is decided, and each reply decides the one shown.
    @Test
    func parallelRequestsAreAskedOneAtATime() async {
        let broker = TerminalTelegramPermissionBroker()
        let lease = TerminalTelegramRouteLease(
            key: TerminalTelegramRouteKey(chatID: 1, userID: 1, roomID: "room"), generation: 1
        )
        let (messages, sent) = AsyncStream.makeStream(of: String.self)
        let send: @Sendable (String) async -> Bool = { message in
            sent.yield(message)
            return true
        }
        var received = messages.makeAsyncIterator()

        async let first = broker.authorize(Self.request("first"), lease: lease, sendMessage: send)
        #expect(await received.next()?.contains("first") == true)
        while await !broker.isShowingRequest(on: lease) { await Task.yield() }
        async let second = broker.authorize(Self.request("second"), lease: lease, sendMessage: send)

        _ = await broker.handleMessage("/deny", lease: lease)
        #expect(await first == .denied)
        #expect(await received.next()?.contains("second") == true)
        while await !broker.isShowingRequest(on: lease) { await Task.yield() }
        _ = await broker.handleMessage("/allow", lease: lease)
        #expect(await second == .allowedOnce)
        #expect(await broker.handleMessage("/allow", lease: lease)
            == .handled(reply: "No permission request is pending."))
    }

    /// A request that ends elsewhere while the chat shows it: the chat is told
    /// before the next one comes, and a reply in between decides neither.
    @Test
    func aWithdrawnRequestIsToldBeforeTheNextOne() async {
        let broker = TerminalTelegramPermissionBroker()
        let lease = TerminalTelegramRouteLease(
            key: TerminalTelegramRouteKey(chatID: 1, userID: 1, roomID: "room"), generation: 1
        )
        let (messages, sent) = AsyncStream.makeStream(of: String.self)
        var received = messages.makeAsyncIterator()
        let ask: @Sendable (String) -> Task<TerminalTelegramPermissionOutcome, Never> = { command in
            Task {
                await broker.authorize(Self.request(command), lease: lease, whenWithdrawn: {
                    _ = await broker.handleMessage("/allow", lease: lease)
                    sent.yield("withdrawn \(command)")
                }, sendMessage: { message in
                    sent.yield(message)
                    return true
                })
            }
        }

        let first = ask("first")
        #expect(await received.next()?.contains("first") == true)
        while await !broker.isShowingRequest(on: lease) { await Task.yield() }
        let second = ask("second")
        first.cancel()
        #expect(await first.value == .cancelled)
        #expect(await received.next() == "withdrawn first")
        #expect(await received.next()?.contains("second") == true)
        while await !broker.isShowingRequest(on: lease) { await Task.yield() }
        _ = await broker.handleMessage("/deny", lease: lease)
        #expect(await second.value == .denied)
    }

    /// A reply every session of the chat receives is answered by one of them.
    @Test
    func aSharedReplyIsClaimedOnce() async {
        let claims = await Task { @ChatSessionActor in
            let registry = TelegramChannelRegistry()
            return [
                registry.claimPermissionReply(messageID: 7, chatID: 1, botID: 1),
                registry.claimPermissionReply(messageID: 7, chatID: 1, botID: 1),
                registry.claimPermissionReply(messageID: 7, chatID: 2, botID: 1),
                registry.claimPermissionReply(messageID: 8, chatID: 1, botID: 1)
            ]
        }.value
        #expect(claims == [true, false, true, true])
    }

    private static func request(_ command: String) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            turnID: nil,
            sessionID: "session",
            toolCallID: command,
            toolName: "local.delete",
            title: "Run a command",
            kind: "execute",
            command: command,
            workingDirectory: "/tmp"
        )
    }

    /// The `bot_command` texts of an encoded rich message, in order.
    private static func botCommands(in json: Any) -> [String] {
        if let values = json as? [Any] { return values.flatMap(botCommands(in:)) }
        guard let object = json as? [String: Any] else { return [] }
        if object["type"] as? String == "bot_command", let command = object["bot_command"] as? String,
           object["text"] as? String == command {
            return [command]
        }
        return ["blocks", "text"].compactMap { object[$0] }.flatMap(botCommands(in:))
    }
}
