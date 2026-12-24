//
//  ScreenFrameInjectionTests+EndToEnd.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

extension ScreenFrameInjectionTests {
    // MARK: - RemoteGenerationClient end to end

    @Test
    func chatCompletionsTurnCarriesTheFrameOnlyInTheRequestSent() async throws {
        try await withRemoteClients(responder: RecordingHTTPServer.textResponder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let shared = fixture.makeClient()
            let plain = fixture.makeClient()
            let owner = try await fixture.openShare(on: shared, sessionID: sessionID)
            fixture.runtime(of: shared).screenShare.receiveForCapture(SampleScreen.event(sequence: 5))

            let sharedResponse = try await fixture.turn(shared, sessionID: sessionID, prompt: "Cosa vedi?")
            let afterShared = fixture.server.requests
            let plainResponse = try await fixture.turn(plain, sessionID: sessionID, prompt: "Cosa vedi?")
            #expect(sharedResponse.text == "Hello world")
            #expect(plainResponse.text == "Hello world")

            let requests = fixture.server.requests
            try #require(requests.count == 2 && afterShared.count == 1)
            let framedBody = try jsonObject(requests[0].body)
            let plainBody = try jsonObject(requests[1].body)

            // The frame is the only difference: the request without it is the
            // request of a client that never shared, byte for byte, once the
            // frame is added the same way.
            let frame = try #require(fixture.runtime(of: shared).screenShare.latestFrame(for: owner))
            #expect(frame.sequence == 5)
            let plainMessages = try #require(plainBody["messages"] as? [[String: Any]])
            #expect(try canonicalJSON(try #require(framedBody["messages"]))
                == canonicalJSON(RemoteGenerationClient.chatCompletionsMessages(
                    plainMessages,
                    appendingScreenAttachment: .frame(frame, SampleScreen.source)
                )))
            var withoutFrame = framedBody
            withoutFrame["messages"] = plainMessages
            #expect(try canonicalJSON(withoutFrame) == canonicalJSON(plainBody))

            // The history never holds it.
            let sharedSnapshot = try #require(await shared.snapshotSession(id: sessionID))
            let plainSnapshot = try #require(await plain.snapshotSession(id: sessionID))
            #expect(sharedSnapshot.history.map(\.content) == plainSnapshot.history.map(\.content))
            #expect(sharedSnapshot.history.allSatisfy { $0.attachments.isEmpty })
            #expect(!sharedSnapshot.history.contains { $0.content.contains("Shared screen") })
            #expect(!sharedSnapshot.history.contains { $0.content.contains("Visual assistance") })
            #expect(text(requests[0].body).contains("Visual assistance"))
            #expect(!text(requests[1].body).contains("Visual assistance"))

            fixture.runtime(of: shared).screenShare.end(owner: owner)
            _ = try await fixture.turn(shared, sessionID: sessionID, prompt: "E ora?")
            let stopped = try #require(fixture.server.requests.last)
            #expect(!text(stopped.body).contains("Visual assistance"))
        }
    }

    @Test
    func requestsWithoutAnActiveShareAreUnchanged() async throws {
        try await withRemoteClients(responder: RecordingHTTPServer.textResponder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let ended = fixture.makeClient()
            let otherOwner = fixture.makeClient()
            let plain = fixture.makeClient()

            // A share that ended, and a live share of another owner.
            let owner = try await fixture.openShare(on: ended, sessionID: sessionID)
            fixture.runtime(of: ended).screenShare.receiveForCapture(SampleScreen.event(sequence: 1))
            fixture.runtime(of: ended).screenShare.end(owner: owner)
            let stranger = Owner(executorID: UUID(), sessionID: sessionID)
            fixture.runtime(of: otherOwner).screenShare.declare(.imagePerRequest, executorID: stranger.executorID)
            #expect(fixture.runtime(of: otherOwner).screenShare.begin(owner: stranger) != nil)
            fixture.runtime(of: otherOwner).screenShare.receiveForCapture(SampleScreen.event(sequence: 1))

            for client in [ended, otherOwner, plain] {
                _ = try await fixture.turn(client, sessionID: sessionID, prompt: "Ciao")
            }
            let bodies = fixture.server.requests.map(\.body)
            try #require(bodies.count == 3)
            #expect(bodies[0] == bodies[2])
            #expect(bodies[1] == bodies[2])
            #expect(!text(bodies[2]).contains("image_url"))
        }
    }

    @Test
    func everyToolRoundCarriesTheLatestFrame() async throws {
        let shareBox = Mutex<SwiftFeatureScreenShare?>(nil)
        let responder: @Sendable (RecordingHTTPServer.Request, Int) -> RecordingHTTPServer.Response = { _, index in
            guard index == 0 else {
                return RecordingHTTPServer.textResponder(.init(path: "", body: Data(), index: index), index)
            }
            // A newer frame arrives while the first round is answered.
            shareBox.withLock { $0 }?.receiveForCapture(SampleScreen.event(sequence: 2))
            return .sse(
                "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\","
                    + "\"function\":{\"name\":\"local_read\",\"arguments\":\"{}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n"
                    + "data: [DONE]\n\n"
            )
        }
        try await withRemoteClients(responder: responder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client = fixture.makeClient()
            _ = try await fixture.openShare(on: client, sessionID: sessionID)
            let share = fixture.runtime(of: client).screenShare
            shareBox.withLock { $0 = share }
            share.receiveForCapture(SampleScreen.event(sequence: 1))

            let response = try await fixture.turn(client, sessionID: sessionID, prompt: "Apri il file")
            #expect(response.text == "Hello world")
            let requests = fixture.server.requests
            try #require(requests.count == 2)

            let first = try #require(try jsonObject(requests[0].body)["messages"] as? [[String: Any]])
            let second = try #require(try jsonObject(requests[1].body)["messages"] as? [[String: Any]])
            #expect(text(try canonicalJSON(first)).contains("frame 1 captured"))
            // The second round carries the newer frame once, as a user message
            // after the tool result; the prompt is back to plain text.
            let secondText = text(try canonicalJSON(second))
            #expect(secondText.contains("frame 2 captured"))
            #expect(!secondText.contains("frame 1 captured"))
            #expect(secondText.components(separatedBy: "data:image/jpeg;base64").count == 2)
            #expect(second.last?["role"] as? String == "user")
            #expect(second.dropLast().last?["role"] as? String == "tool")
            #expect(second.contains { $0["role"] as? String == "user" && $0["content"] as? String == "Apri il file" })
        }
    }

    @Test
    func aRefusedFrameIsRetriedOnceWithoutItAndThenOnlyNoted() async throws {
        let responder: @Sendable (RecordingHTTPServer.Request, Int) -> RecordingHTTPServer.Response = { request, index in
            if text(request.body).contains("image_url") {
                return .error(400, "{\"error\":{\"message\":\"unknown variant `image_url`, expected `text`\"}}")
            }
            return RecordingHTTPServer.textResponder(request, index)
        }
        try await withRemoteClients(responder: responder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client = fixture.makeClient()
            let owner = try await fixture.openShare(on: client, sessionID: sessionID)
            let share = fixture.runtime(of: client).screenShare
            share.receiveForCapture(SampleScreen.event(sequence: 1))

            let events = EventLog()
            let first = try await fixture.turn(client, sessionID: sessionID, prompt: "Cosa vedi?", events: events)
            #expect(first.text == "Hello world")
            var requests = fixture.server.requests
            try #require(requests.count == 2)
            #expect(text(requests[0].body).contains("image_url"))
            #expect(!text(requests[1].body).contains("image_url"))
            #expect(text(requests[1].body).contains("does not accept images"))
            #expect(!text(requests[1].body).contains("Visual assistance"))
            #expect(share.imagesUnsupported(owner))
            #expect(events.diagnostics.filter { $0.contains("rejected the shared screen frame") }.count == 1)

            // The next turn sends the note only, in one request.
            share.receiveForCapture(SampleScreen.event(sequence: 2))
            _ = try await fixture.turn(client, sessionID: sessionID, prompt: "E ora?")
            requests = fixture.server.requests
            try #require(requests.count == 3)
            #expect(!text(requests[2].body).contains("image_url"))
            #expect(text(requests[2].body).contains("does not accept images"))

            // The note never enters the history either.
            let snapshot = try #require(await client.snapshotSession(id: sessionID))
            #expect(!snapshot.history.contains { $0.content.contains("does not accept images") })
        }
    }

    @Test
    func anUnrelatedRefusalIsNotRetried() async throws {
        let responder: @Sendable (RecordingHTTPServer.Request, Int) -> RecordingHTTPServer.Response = { _, _ in
            .error(401, "{\"error\":{\"message\":\"Invalid API key\"}}")
        }
        try await withRemoteClients(responder: responder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client = fixture.makeClient()
            let owner = try await fixture.openShare(on: client, sessionID: sessionID)
            fixture.runtime(of: client).screenShare.receiveForCapture(SampleScreen.event(sequence: 1))

            await #expect(throws: (any Error).self) {
                try await fixture.turn(client, sessionID: sessionID, prompt: "Ciao")
            }
            #expect(fixture.server.requests.count == 1)
            #expect(!fixture.runtime(of: client).screenShare.imagesUnsupported(owner))
        }
    }

    @Test(arguments: [RemoteEndpointKind.responses, .anthropicMessages])
    func otherFormatsAddTheFrameLast(_ kind: RemoteEndpointKind) async throws {
        try await withRemoteClients(kind: kind, responder: RecordingHTTPServer.textResponder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let shared = fixture.makeClient()
            let plain = fixture.makeClient()
            let owner = try await fixture.openShare(on: shared, sessionID: sessionID)
            fixture.runtime(of: shared).screenShare.receiveForCapture(SampleScreen.event(sequence: 9))
            _ = try await fixture.turn(shared, sessionID: sessionID, prompt: "Cosa vedi?")
            _ = try await fixture.turn(plain, sessionID: sessionID, prompt: "Cosa vedi?")

            let requests = fixture.server.requests
            try #require(requests.count == 2)
            let framed = try jsonObject(requests[0].body)
            let baseline = try jsonObject(requests[1].body)
            let frame = try #require(fixture.runtime(of: shared).screenShare.latestFrame(for: owner))
            let key = kind == .responses ? "input" : "messages"
            #expect(text(requests[0].body).contains("Visual assistance"))
            #expect(!text(requests[1].body).contains("Visual assistance"))
            let expected: Any = kind == .responses
                ? RemoteGenerationClient.responsesInput(
                    try #require(baseline[key] as? [Any]),
                    appendingScreenAttachment: .frame(frame, SampleScreen.source)
                )
                : RemoteGenerationClient.anthropicMessages(
                    try #require(baseline[key] as? [[String: Any]]),
                    appendingScreenAttachment: .frame(frame, SampleScreen.source)
                )
            #expect(try canonicalJSON(try #require(framed[key])) == canonicalJSON(expected))
            var withoutFrame = framed
            withoutFrame[key] = baseline[key]
            #expect(try canonicalJSON(withoutFrame) == canonicalJSON(baseline))
        }
    }

    @Test(arguments: [false, true])
    func aRequestAfterAFrameChangingCallSaysWhetherItsFrameIsNewer(anthropicSubscription: Bool) async throws {
        try await withRemoteClients(
            kind: anthropicSubscription ? .anthropicMessages : .chatCompletions,
            responder: RecordingHTTPServer.textResponder
        ) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client: any ScreenShareBackend = anthropicSubscription
                ? try await fixture.makeAnthropicSubscriptionClient()
                : fixture.makeClient()
            let owner = try await fixture.openShare(on: client, sessionID: sessionID)
            let share = fixture.runtime(of: client).screenShare
            share.receiveForCapture(SampleScreen.event(sequence: 1))
            // An action that ended a minute ago with no frame since: the
            // request does not wait, and says that its frame is older.
            #expect(share.markFrameChangingCall(for: owner, at: ContinuousClock.now.advanced(by: .seconds(-60))))
            _ = try await fixture.turn(client, sessionID: sessionID, prompt: "Chiusa?")
            share.receiveForCapture(SampleScreen.event(sequence: 2))
            _ = try await fixture.turn(client, sessionID: sessionID, prompt: "E ora?")

            let requests = fixture.server.requests
            try #require(requests.count == 2)
            let older = text(requests[0].body)
            let newer = text(requests[1].body)
            #expect(older.contains("frame 1 captured"))
            #expect(older.contains(RemoteGenerationClient.screenFrameOlderThanActionNote(
                toolName: "sample.control", hint: "Look again with sample.control."
            )))
            #expect(newer.contains("frame 2 captured"))
            #expect(newer.contains(RemoteGenerationClient.screenFrameNewerThanActionNote(
                toolName: "sample.control"
            )))
            #expect(!newer.contains(RemoteGenerationClient.screenFrameOlderThanActionNote(
                toolName: "sample.control", hint: "Look again with sample.control."
            )))

            // Only the requests carry it, never the history.
            let history: [String]
            switch client {
            case let client as RemoteGenerationClient:
                history = try #require(await client.snapshotSession(id: sessionID)).history.map(\.content)
            case let client as AnthropicSubscriptionGenerationClient:
                history = try #require(await client.snapshotSession(id: sessionID)).history.map(\.content)
            default:
                history = []
            }
            #expect(!history.isEmpty)
            #expect(!history.contains { $0.contains("sample.control action ended") })
        }
    }

    // MARK: - Anthropic Subscription end to end

    @Test
    func anthropicSubscriptionSendsTheFrameAfterTheCacheBreakpoint() async throws {
        try await withRemoteClients(kind: .anthropicMessages, responder: RecordingHTTPServer.textResponder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let shared = try await fixture.makeAnthropicSubscriptionClient()
            let plain = try await fixture.makeAnthropicSubscriptionClient()
            let owner = try await fixture.openShare(on: shared, sessionID: sessionID)
            fixture.runtime(of: shared).screenShare.receiveForCapture(SampleScreen.event(sequence: 4))

            _ = try await fixture.turn(shared, sessionID: sessionID, prompt: "Cosa vedi?")
            _ = try await fixture.turn(plain, sessionID: sessionID, prompt: "Cosa vedi?")
            let requests = fixture.server.requests
            try #require(requests.count == 2)
            let framed = try jsonObject(requests[0].body)
            let baseline = try jsonObject(requests[1].body)
            let frame = try #require(fixture.runtime(of: shared).screenShare.latestFrame(for: owner))

            let messages = try #require(framed["messages"] as? [[String: Any]])
            let blocks = try #require(messages.last?["content"] as? [[String: Any]])
            try #require(blocks.count == 3)
            #expect(blocks[0]["text"] as? String == "Cosa vedi?")
            #expect(blocks[0]["cache_control"] != nil)
            #expect(blocks[1]["cache_control"] == nil)
            #expect((blocks[1]["text"] as? String)?.contains(SampleScreen.guidance) == true)
            #expect(blocks[2]["type"] as? String == "image")
            #expect(blocks[2]["cache_control"] == nil)
            #expect(try canonicalJSON(messages) == canonicalJSON(RemoteGenerationClient.anthropicMessages(
                try #require(baseline["messages"] as? [[String: Any]]),
                appendingScreenAttachment: .frame(frame, SampleScreen.source)
            )))
            var withoutFrame = framed
            withoutFrame["messages"] = baseline["messages"]
            #expect(try canonicalJSON(withoutFrame) == canonicalJSON(baseline))

            let snapshot = try #require(await shared.snapshotSession(id: sessionID))
            #expect(snapshot.history.allSatisfy { $0.attachments.isEmpty })
            #expect(!snapshot.history.contains { $0.content.contains("Shared screen") })
        }
    }

    @Test
    func anthropicSubscriptionRetriesARefusedFrameOnce() async throws {
        let responder: @Sendable (RecordingHTTPServer.Request, Int) -> RecordingHTTPServer.Response = { request, index in
            if text(request.body).contains("\"type\":\"image\"") {
                return .error(
                    400,
                    "{\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\","
                        + "\"message\":\"This model does not support image input.\"}}"
                )
            }
            return RecordingHTTPServer.textResponder(request, index)
        }
        try await withRemoteClients(kind: .anthropicMessages, responder: responder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client = try await fixture.makeAnthropicSubscriptionClient()
            let owner = try await fixture.openShare(on: client, sessionID: sessionID)
            fixture.runtime(of: client).screenShare.receiveForCapture(SampleScreen.event(sequence: 1))

            let response = try await fixture.turn(client, sessionID: sessionID, prompt: "Cosa vedi?")
            #expect(response.text == "Hello world")
            let requests = fixture.server.requests
            try #require(requests.count == 2)
            #expect(text(requests[1].body).contains("does not accept images"))
            #expect(!text(requests[1].body).contains("\"type\":\"image\""))
            #expect(fixture.runtime(of: client).screenShare.imagesUnsupported(owner))
        }
    }

    // MARK: - Lifecycle

    @Test
    func aRequestIsolatedForTheMemoryNeverCarriesTheScreen() async throws {
        try await withRemoteClients(responder: RecordingHTTPServer.textResponder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client = fixture.makeClient()
            _ = try await fixture.openShare(on: client, sessionID: sessionID)
            fixture.runtime(of: client).screenShare.receiveForCapture(SampleScreen.event(sequence: 1))
            let executor = await client.screenShareExecutor

            #expect(RemoteGenerationClient.screenAttachment(toolExecutor: executor, sessionID: sessionID)?.isFrame == true)
            MemoryConsolidationContext.$isIsolated.withValue(true) {
                #expect(RemoteGenerationClient.screenAttachment(toolExecutor: executor, sessionID: sessionID) == nil)
            }
        }
    }

    @Test
    func shuttingABackendDownStopsTheCaptureOfItsShare() async throws {
        // A change of model or of agent replaces the backend and shuts the old
        // one down: the share it owns must reach the executor still open, so
        // the host asks the feature to stop capturing. The ChatGPT Subscription
        // client is left out for the reason given below; its shutdown has the
        // same shape and reaches the same executor.
        try await withRemoteClients(responder: RecordingHTTPServer.textResponder) { fixture in
            let sessionID = "session-\(UUID().uuidString)"
            let client = fixture.makeClient()
            let subscription = try await fixture.makeAnthropicSubscriptionClient()
            let bystander = fixture.makeClient()
            let backends: [any ScreenShareBackend] = [client, subscription]
            for backend in backends {
                let owner = try await fixture.openShare(on: backend, sessionID: sessionID)
                let runtime = fixture.runtime(of: backend)
                #expect(runtime.screenCaptureStopRequestCount == 0)
                #expect(runtime.screenShare.activeCapture()?.owner == owner)

                await backend.shutdown()

                #expect(runtime.screenShare.activeCapture()?.owner == nil)
                let stopRequested = try await waitForStopRequest(of: runtime)
                #expect(stopRequested)
            }
            // A backend with no share asks for nothing when it shuts down.
            await bystander.shutdown()
            #expect(fixture.runtime(of: bystander).screenCaptureStopRequestCount == 0)
        }
    }

    @Test
    func clientsDeclareTheirDeliveryAndForgetItWhenShutDown() async throws {
        // The ChatGPT Subscription client is left out: its initializer reads and
        // may rewrite the real `UserDefaults` (prompt-cache keys). It declares
        // the same delivery with the same helper.
        try await withRemoteClients(responder: RecordingHTTPServer.textResponder) { fixture in
            let client = fixture.makeClient()
            let subscription = try await fixture.makeAnthropicSubscriptionClient()
            let backends: [any ScreenShareBackend] = [client, subscription]
            var owners: [(SwiftFeatureScreenShare, UUID)] = []
            for backend in backends {
                let executor = await backend.screenShareExecutor
                let share = await executor.swiftFeatureRuntime.screenShare
                #expect(share.delivery(executorID: executor.screenShareOwnerID) == .imagePerRequest)
                owners.append((share, executor.screenShareOwnerID))
            }
            for backend in backends {
                await backend.shutdown()
            }
            for (share, executorID) in owners {
                #expect(share.delivery(executorID: executorID) == .unsupported)
            }
        }
    }
}
