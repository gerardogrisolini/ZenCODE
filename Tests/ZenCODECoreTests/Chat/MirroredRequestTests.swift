//
//  MirroredRequestTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  A request of a slot that mirrors its requests is open on the terminal and in
//  the snapshot at once: one of the two answers it, and a `sessions.*` call
//  never gives what is the user's to give.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct MirroredRequestTests {
    @Test
    func oneSideAnswersAndTheOtherCloses() async throws {
        try await ChatFixture.run { fixture in
            let terminal = MenuHost()
            let session = try await Self.session(in: fixture, asking: terminal)

            // The call answers: the menu of the terminal closes, and its key is
            // no answer any more.
            var menu = Self.chooseModel(in: session, allowsSessionTools: true)
            var request = try await Self.request(in: session)
            #expect(await session.requests.resolve(request.id, forSessionTool: .choice("b")))
            #expect(await menu.value == "b")
            #expect(await !terminal.press("a"))

            // The user answers: the request leaves the snapshot, and the call
            // comes too late.
            menu = Self.chooseModel(in: session, allowsSessionTools: true)
            request = try await Self.request(in: session)
            #expect(await terminal.press("a"))
            #expect(await menu.value == "a")
            #expect(await session.reducer.snapshot.pendingRequests.isEmpty)
            #expect(await !session.requests.resolve(request.id, forSessionTool: .choice("b")))
            #expect(await terminal.openedCount == 2)
        }
    }

    @Test
    func aCallNeverAnswersForTheUser() async throws {
        try await ChatFixture.run { fixture in
            let terminal = MenuHost()
            let session = try await Self.session(in: fixture, asking: terminal)
            let consent = AgentToolAuthorizationRequest(
                sessionID: "session",
                toolCallID: "call",
                toolName: "local.exec",
                title: "Run",
                kind: "execute",
                command: "ls",
                workingDirectory: fixture.workspace.path
            )

            // A consent, also when a turn that a call started asks it.
            let decision = Task {
                await ChatRequestOrigin.$allowsSessionTools.withValue(true) {
                    await session.host.requestToolConsent(consent)
                }
            }
            var request = try await Self.request(in: session)
            #expect(await session.requests.userOnlyRequestIDs == [request.id])
            #expect(await !session.requests.resolve(request.id, forSessionTool: .consent(.allowOnce)))
            #expect(await !session.requests.resolve(request.id, forSessionTool: nil))
            #expect(await terminal.press("deny"))
            #expect(await decision.value == .denyOnce)

            // The menu of a command the user typed.
            let menu = Self.chooseModel(in: session, allowsSessionTools: false)
            request = try await Self.request(in: session)
            #expect(await session.requests.userOnlyRequestIDs == [request.id])
            #expect(await !session.requests.resolve(request.id, forSessionTool: .choice("b")))
            #expect(await terminal.press("a"))
            #expect(await menu.value == "a")
        }
    }

    // MARK: - Session

    private struct Session {
        let terminal: MenuHost
        /// The host the controller asks, that of the slot.
        let host: any ChatInteractionHost
        let requests: ChatPendingRequestHost
        let reducer: ChatSessionStateReducer
        /// Kept: the slots go with it.
        let sessionHost: ChatSessionHost
    }

    @ChatSessionActor
    private static func session(in fixture: ChatFixture, asking terminal: MenuHost) throws -> Session {
        let controller = try fixture.makeController()
        let sessionHost = ChatSessionHost(
            runner: ChatSessionRuntimeFactory.makeSessionRunner(toolAuthorizationHandler: nil),
            environment: controller.environment
        )
        var descriptor = ChatSlotDescriptor(
            identity: .terminal,
            workingDirectory: fixture.workspace,
            presenter: HeadlessSilentPresenter(),
            interaction: .host(terminal),
            authorizer: ChatToolConsentAuthorizer(host: terminal)
        )
        descriptor.mirrorsRequests = true
        let incarnation = try sessionHost.openSlot(descriptor, sessionID: "session")
        return Session(
            terminal: terminal,
            host: incarnation.controller.host,
            requests: try #require(incarnation.pendingRequestHost),
            reducer: try #require(incarnation.reducer),
            sessionHost: sessionHost
        )
    }

    private static func chooseModel(in session: Session, allowsSessionTools: Bool) -> Task<String?, Never> {
        Task {
            await ChatRequestOrigin.$allowsSessionTools.withValue(allowsSessionTools) {
                await session.host.chooseOne(
                    title: "Model",
                    items: [ChatChoiceItem(id: "a", title: "Alpha"), ChatChoiceItem(id: "b", title: "Beta")],
                    selectedID: nil
                )
            }
        }
    }

    /// The request that waits, once the terminal shows it too.
    private static func request(in session: Session) async throws -> ChatPendingRequest {
        for await snapshot in await session.reducer.snapshots() {
            if let request = snapshot.pendingRequests.first {
                await session.terminal.waitUntilOpen()
                return request
            }
        }
        throw CancellationError()
    }
}

/// A terminal whose menu and consent card wait for a key, which is the answer;
/// a cancellation closes them.
private actor MenuHost: ChatInteractionHost {
    nonisolated let capabilities: ChatChannelCapabilities = [.toolConsent, .singleChoice]
    private(set) var openedCount = 0
    private var keys: AsyncStream<String>.Continuation?
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    /// `false` when nothing is open.
    func press(_ key: String) -> Bool {
        keys?.yield(key) != nil
    }

    func waitUntilOpen() async {
        guard keys == nil else { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }

    func chooseOne(title: String, items: [ChatChoiceItem], selectedID: String?) async -> String? {
        await readKey()
    }

    func requestToolConsent(_ request: AgentToolAuthorizationRequest) async -> ChatConsentDecision? {
        await readKey().map { $0 == "allow" ? .allowOnce : .denyOnce }
    }

    private func readKey() async -> String? {
        let (stream, continuation) = AsyncStream<String>.makeStream()
        keys = continuation
        openedCount += 1
        for waiter in openWaiters {
            waiter.resume()
        }
        openWaiters = []
        defer { keys = nil }
        return await stream.first { _ in true }
    }
}
