//
//  TerminalSessionToolsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The `sessions.*` tools of the terminal, with a session at the other end of a
//  real link.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct TerminalSessionToolsTests {
    @Test
    func aCallReachesOnlyASessionThatIsOpen() async throws {
        try await ChatFixture.run { fixture in
            let tools = TerminalSessionTools(workingDirectory: fixture.workspace)
            let received = Mutex<[SessionLinkCall]>([])
            let (peer, client) = try await Self.link { call in
                received.withLock { $0.append(call) }
                return call.tool == .list ? "s1: project “workspace”, idle." : "\(call.session) started on the prompt."
            }
            defer { client.close() }
            _ = await tools.add(
                peer: peer,
                tab: TerminalTab(host: .tmux, id: "@1"),
                project: fixture.workspace,
                among: [fixture.workspace]
            )

            #expect(try await Self.run(.list, in: tools) == """
            Sessions you opened:
            s1: project “workspace”, idle.
            Known projects: “workspace”.
            """)
            let arguments: [String: JSONValue] = ["session": .string("S1"), "text": .string("Fix the build.")]
            #expect(try await Self.run(.send, arguments, in: tools) == "s1 started on the prompt.")
            #expect(received.withLock { $0 } == [
                SessionLinkCall(tool: .list, session: "s1"),
                SessionLinkCall(tool: .send, session: "s1", arguments: .object(arguments))
            ])
            await Self.expectNoSession("s2", in: tools)

            client.close()
            while await !tools.sessions.isEmpty {
                await Task.yield()
            }
            await Self.expectNoSession("s1", in: tools)
            #expect(try await Self.run(.list, in: tools).contains("Closed since the last list: s1, project “workspace”."))
            #expect(try await !Self.run(.list, in: tools).contains("Closed"))
        }
    }

    @Test
    func closingAsksEverySessionToExitAndGivesUpOnOneThatStays() async throws {
        try await ChatFixture.run { fixture in
            let tools = TerminalSessionTools(workingDirectory: fixture.workspace)
            let (exits, exit) = AsyncStream<String>.makeStream()
            let (leavingPeer, leaving) = try await Self.link(onExit: { exit.yield("leaving") }) { _ in "" }
            let (stayingPeer, staying) = try await Self.link(onExit: { exit.yield("staying") }) { _ in "" }
            defer {
                leaving.close()
                staying.close()
            }
            for (peer, project) in [(leavingPeer, "gone"), (stayingPeer, "kept")] {
                _ = await tools.add(
                    peer: peer,
                    tab: TerminalTab(host: .tmux, id: "@1"),
                    project: fixture.workspace.appending(path: project),
                    among: []
                )
            }
            let asked = Task {
                var asked: Set<String> = []
                for await name in exits {
                    asked.insert(name)
                    if name == "leaving" {
                        leaving.close()
                    }
                    if asked.count == 2 { break }
                }
                return asked
            }

            let rows = await tools.closeSessions(within: .seconds(2))
            #expect(rows == ["ZenCODE: [kept] did not close in time: look at its tab."])
            #expect(await tools.sessions.isEmpty)
            #expect(await asked.value == ["leaving", "staying"])
        }
    }

    private static func expectNoSession(_ id: String, in tools: TerminalSessionTools) async {
        let error = await #expect(throws: SessionToolError.self) {
            try await run(.status, ["session": .string(id)], in: tools)
        }
        #expect(error?.errorDescription?.hasPrefix("No open session has the id “\(id)”.") == true)
    }

    @discardableResult
    private static func run(
        _ tool: SessionTool,
        _ arguments: [String: JSONValue] = [:],
        in tools: TerminalSessionTools
    ) async throws -> String {
        let json = JSONValue.object(arguments).compactString()
        return try await tools.run(SessionToolCall(tool: tool, arguments: SessionToolArguments(argumentsJSON: json)))
    }

    private static func link(
        onExit: @escaping @Sendable () -> Void = {},
        _ handler: @escaping SessionLinkClient.Handler
    ) async throws -> (SessionLinkPeer, SessionLinkClient) {
        let invitation = try await SessionLinkInvitation()
        async let peer = invitation.accept(timeout: .seconds(30))
        let client = try await SessionLinkClient.connect(path: invitation.path, handler: handler, onExit: onExit)
        return (try await peer, client)
    }
}
