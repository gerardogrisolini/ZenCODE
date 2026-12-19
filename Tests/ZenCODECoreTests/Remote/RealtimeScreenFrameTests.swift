//
//  RealtimeScreenFrameTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

// MARK: - Fixtures

private let firstJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])
private let secondJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x02, 0xFF, 0xD9])
private let thirdJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x03, 0xFF, 0xD9])

/// The deadline of every wait: it only bounds a failure.
private let waitDeadline: Duration = .seconds(30)

private struct WaitTimedOut: Error {}

/// Polls `condition` until it holds, failing after ``waitDeadline``.
private func waitUntil(
    _ description: String,
    _ condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + waitDeadline
    while !(await condition()) {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting until \(description)")
            throw WaitTimedOut()
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private func frameEvent(sequence: UInt64, jpeg: Data, capturedAt: Date = Date()) -> FeaturePersistentProcessEvent {
    .event(FeaturePersistentEvent(
        event: SwiftFeatureScreenShare.frameEventName,
        attributes: [
            "sequence": String(sequence),
            "width": "768",
            "height": "432",
            "capturedAt": capturedAt.formatted(.iso8601),
            "contentType": SwiftFeatureScreenShare.jpegContentType
        ],
        data: jpeg
    ))
}

private func decoded(_ text: String) -> [String: Any] {
    (try? RealtimeWireJSON.decodeObject(text)) ?? [:]
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("RealtimeScreenFrameTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

// MARK: - Matches

private func geminiMatch() throws -> RealtimeModelMatch {
    try #require(RealtimeModelRegistry.match(
        provider: AgentRemoteProvider(
            name: "Gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            modelID: "gemini-live-2.5-flash-preview",
            providerProfileID: .googleGemini
        ),
        modelID: nil,
        apiKey: "test-key"
    ))
}

private func openAIMatch() throws -> RealtimeModelMatch {
    try #require(RealtimeModelRegistry.match(
        provider: AgentRemoteProvider(
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            modelID: "gpt-realtime",
            providerProfileID: .openAI
        ),
        modelID: nil,
        apiKey: "test-key"
    ))
}

private func xAIMatch() throws -> RealtimeModelMatch {
    try #require(RealtimeModelRegistry.match(
        provider: AgentRemoteProvider(
            name: "xAI",
            baseURL: "https://api.x.ai/v1",
            modelID: "grok-voice-latest",
            providerProfileID: .xAI
        ),
        modelID: nil,
        apiKey: "test-key"
    ))
}

private func customMatch() throws -> RealtimeModelMatch {
    try #require(RealtimeModelRegistry.match(
        provider: AgentRemoteProvider(
            name: "LiteLLM",
            baseURL: "http://localhost:4000/v1",
            modelID: "my-realtime-model",
            providerProfileID: .custom
        ),
        modelID: nil,
        apiKey: "test-key"
    ))
}

// MARK: - Fake socket

/// One scripted WebSocket: it records what the client sends, hands every
/// message to the server script, and delivers what the script posts. Writes
/// can be held to fill the outgoing queue of the connection.
private final class FakeRealtimeSocket: RealtimeSocket {
    private struct State {
        var sent: [String] = []
        var inbox: [String] = []
        var closed = false
        var reader: CheckedContinuation<String?, Never>?
        var holdsWrites = false
        var heldWriters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())
    private let script: @Sendable (String, FakeRealtimeSocket) -> Void

    init(script: @escaping @Sendable (String, FakeRealtimeSocket) -> Void) {
        self.script = script
    }

    var sent: [String] {
        state.withLock { $0.sent }
    }

    func send(_ text: String) async throws {
        await withCheckedContinuation { continuation in
            let held = state.withLock { state in
                guard state.holdsWrites else { return false }
                state.heldWriters.append(continuation)
                return true
            }
            if !held {
                continuation.resume()
            }
        }
        let closed = state.withLock { state in
            if !state.closed {
                state.sent.append(text)
            }
            return state.closed
        }
        if closed {
            throw RealtimeFailure(.disconnected)
        }
        script(text, self)
    }

    func receive() async throws -> String? {
        await withCheckedContinuation { continuation in
            let next: String?? = state.withLock { state in
                if !state.inbox.isEmpty {
                    return .some(state.inbox.removeFirst())
                }
                if state.closed {
                    return .some(nil)
                }
                state.reader = continuation
                return .none
            }
            if let next {
                continuation.resume(returning: next)
            }
        }
    }

    func close() async {
        serverClose()
    }

    /// Delivers a server message to the client.
    func post(_ text: String) {
        let reader = state.withLock { state -> CheckedContinuation<String?, Never>? in
            guard !state.closed else { return nil }
            if let reader = state.reader {
                state.reader = nil
                return reader
            }
            state.inbox.append(text)
            return nil
        }
        reader?.resume(returning: text)
    }

    /// Ends the socket: the client reads a clean close, and held writes go on.
    func serverClose() {
        let (reader, writers) = state.withLock { state in
            state.closed = true
            let reader = state.reader
            state.reader = nil
            let writers = state.heldWriters
            state.heldWriters = []
            state.holdsWrites = false
            return (reader, writers)
        }
        reader?.resume(returning: nil)
        writers.forEach { $0.resume() }
    }

    func holdWrites() {
        state.withLock { $0.holdsWrites = true }
    }

    func releaseWrites() {
        let writers = state.withLock { state in
            state.holdsWrites = false
            let writers = state.heldWriters
            state.heldWriters = []
            return writers
        }
        writers.forEach { $0.resume() }
    }
}

// MARK: - Fake server

/// A scripted live provider: it completes the handshake, answers every
/// prompt with "ok" (or holds the answers until released), and can refuse
/// screen images like a model that takes none.
private final class FakeRealtimeServer: Sendable {
    enum Kind {
        case gemini
        case openAI
    }

    private struct State {
        var sockets: [FakeRealtimeSocket] = []
        var holdsAnswers = false
        var holdsInitialSetup = false
        var heldAnswers: [FakeRealtimeSocket] = []
        var rejectsImages = false
    }

    let kind: Kind
    private let state = Mutex(State())

    init(kind: Kind) {
        self.kind = kind
    }

    var factory: RealtimeSocketFactory {
        { [weak self] in
            guard let self else { throw RealtimeFailure(.disconnected) }
            let socket = FakeRealtimeSocket { [weak self] text, socket in
                self?.answer(text, on: socket)
            }
            state.withLock { $0.sockets.append(socket) }
            if kind == .openAI {
                socket.post(#"{"type":"session.created"}"#)
            }
            return socket
        }
    }

    var sockets: [FakeRealtimeSocket] {
        state.withLock { $0.sockets }
    }

    /// The messages the client sent on the socket at `index`, decoded.
    func sent(on index: Int) -> [[String: Any]] {
        let sockets = sockets
        guard sockets.indices.contains(index) else { return [] }
        return sockets[index].sent.map(decoded)
    }

    func holdInitialSetup() {
        state.withLock { $0.holdsInitialSetup = true }
    }

    func setHoldsAnswers(_ holds: Bool) {
        state.withLock { $0.holdsAnswers = holds }
    }

    func setRejectsImages(_ rejects: Bool) {
        state.withLock { $0.rejectsImages = rejects }
    }

    func releaseAnswers() {
        let sockets = state.withLock { state in
            state.holdsAnswers = false
            let sockets = state.heldAnswers
            state.heldAnswers = []
            return sockets
        }
        sockets.forEach(answerPrompt)
    }

    private func answer(_ text: String, on socket: FakeRealtimeSocket) {
        let message = decoded(text)
        switch kind {
        case .gemini:
            if message["setup"] != nil {
                if state.withLock({ $0.holdsInitialSetup && $0.sockets.first === socket }) { return }
                socket.post(#"{"setupComplete":{}}"#)
            } else if let input = message["realtimeInput"] as? [String: Any], input["text"] != nil {
                prompted(on: socket)
            }
        case .openAI:
            switch message["type"] as? String {
            case "session.update":
                socket.post(#"{"type":"session.updated"}"#)
            case "response.create":
                prompted(on: socket)
            case "conversation.item.create"
                where message["event_id"] as? String == "zencode_screen_frame"
                && state.withLock({ $0.rejectsImages }):
                socket.post(
                    #"{"type":"error","error":{"type":"invalid_request_error","code":"invalid_value","event_id":"zencode_screen_frame"}}"#
                )
            default:
                break
            }
        }
    }

    private func prompted(on socket: FakeRealtimeSocket) {
        let held = state.withLock { state in
            guard state.holdsAnswers else { return false }
            state.heldAnswers.append(socket)
            return true
        }
        if !held {
            answerPrompt(on: socket)
        }
    }

    private func answerPrompt(on socket: FakeRealtimeSocket) {
        switch kind {
        case .gemini:
            socket.post(#"{"serverContent":{"outputTranscription":{"text":"ok"}}}"#)
            socket.post(#"{"serverContent":{"turnComplete":true}}"#)
        case .openAI:
            socket.post(#"{"type":"response.created"}"#)
            socket.post(#"{"type":"response.output_audio_transcript.delta","delta":"ok"}"#)
            socket.post(#"{"type":"response.done","response":{"status":"completed"}}"#)
        }
    }
}

// MARK: - Sent messages

/// A flag set from another task.
private final class Flag: Sendable {
    private let value = Mutex(false)

    var isSet: Bool {
        value.withLock { $0 }
    }

    func set() {
        value.withLock { $0 = true }
    }
}

/// The JPEG of a Gemini `realtimeInput.video` message.
private func geminiVideo(_ message: [String: Any]) -> Data? {
    guard let input = message["realtimeInput"] as? [String: Any],
          let video = input["video"] as? [String: Any],
          let data = video["data"] as? String else { return nil }
    return Data(base64Encoded: data)
}

private func isGeminiText(_ message: [String: Any]) -> Bool {
    (message["realtimeInput"] as? [String: Any])?["text"] != nil
}

private func isGeminiAudioEnd(_ message: [String: Any]) -> Bool {
    (message["realtimeInput"] as? [String: Any])?["audioStreamEnd"] != nil
}

/// The item ID and the JPEG of an OpenAI screen image item.
private func openAIImage(_ message: [String: Any]) -> (id: String, jpeg: Data)? {
    guard message["type"] as? String == "conversation.item.create",
          message["event_id"] as? String == "zencode_screen_frame",
          let item = message["item"] as? [String: Any],
          let id = item["id"] as? String,
          let content = item["content"] as? [[String: Any]],
          let url = content.first?["image_url"] as? String,
          url.hasPrefix("data:image/jpeg;base64,") else { return nil }
    return (id, Data(base64Encoded: String(url.dropFirst("data:image/jpeg;base64,".count))) ?? Data())
}

/// The item ID an OpenAI screen image removal names.
private func openAIRemoval(_ message: [String: Any]) -> String? {
    guard message["type"] as? String == "conversation.item.delete",
          message["event_id"] as? String == "zencode_screen_frame_delete" else { return nil }
    return message["item_id"] as? String
}

private func isOpenAIText(_ message: [String: Any]) -> Bool {
    guard message["type"] as? String == "conversation.item.create",
          let content = (message["item"] as? [String: Any])?["content"] as? [[String: Any]] else { return false }
    return content.first?["type"] as? String == "input_text"
}

/// Polls until the host asked the feature of `runtime` to stop the capture: the
/// request is made by a task the release of the share spawns.
private func waitForStopRequest(of runtime: SwiftFeatureRuntime) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while runtime.screenCaptureStopRequestCount < 1 {
        guard ContinuousClock.now < deadline else {
            return false
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    return true
}

// MARK: - Client

private func makeClient(
    match: RealtimeModelMatch,
    server: FakeRealtimeServer,
    runtime: SwiftFeatureRuntime,
    directory: URL
) -> RealtimeGenerationClient {
    RealtimeGenerationClient(
        configuration: AgentRuntimeConfiguration(
            modelID: nil,
            workingDirectory: directory,
            maxToolRounds: 1,
            toolAuthorizationHandler: nil
        ),
        match: match,
        swiftFeatureRuntime: runtime,
        socketFactory: server.factory,
        timing: RealtimeClientTiming(screenFrameInterval: .milliseconds(20))
    )
}

private func hasLiveConnection(_ client: isolated RealtimeGenerationClient, sessionID: String) -> Bool {
    client.liveConnections[sessionID] != nil
}

/// Lets the screen frame timer run `count` more times.
private func waitForTicks(_ count: Int, of client: RealtimeGenerationClient) async throws {
    let start = await client.screenFrameTicks
    try await waitUntil("the timer ran \(count) more times") {
        await client.screenFrameTicks >= start + count
    }
}

/// A client with a session without tools and a share open for it.
private struct Harness {
    let directory: URL
    let server: FakeRealtimeServer
    let client: RealtimeGenerationClient
    let share: SwiftFeatureScreenShare
    let owner: SwiftFeatureScreenShare.Owner
    let sessionID: String

    init(match: RealtimeModelMatch, kind: FakeRealtimeServer.Kind) async throws {
        directory = try makeTemporaryDirectory()
        server = FakeRealtimeServer(kind: kind)
        let runtime = SwiftFeatureRuntime(features: [])
        client = makeClient(match: match, server: server, runtime: runtime, directory: directory)
        share = runtime.screenShare
        sessionID = "session-\(UUID().uuidString)"
        let executor = await client.toolExecutor
        owner = SwiftFeatureScreenShare.Owner(executorID: executor.screenShareOwnerID, sessionID: sessionID)
        await client.createSession(id: sessionID, cwd: directory.path, allowedToolNames: [])
        #expect(share.begin(owner: owner) != nil)
    }

    func prompt(_ text: String = "What is on the screen?") async throws -> String {
        try await client.sendPrompt(sessionID: sessionID, prompt: text, attachments: [], onEvent: { _ in }).text
    }

    func finish() async {
        await client.shutdown()
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Tests

@Suite
struct RealtimeScreenFrameTests {
    // MARK: Delivery

    @Test
    func providerEntriesDeclareHowTheyTakeFrames() throws {
        #expect(try geminiMatch().entry.screenFrameDelivery == .videoStream)
        #expect(try openAIMatch().entry.screenFrameDelivery == .imageItems)
        #expect(try xAIMatch().entry.screenFrameDelivery == .unsupported)
        #expect(try customMatch().entry.screenFrameDelivery == .unsupported)

        let overridden = try geminiMatch().applying(AgentGenerationParameterOverrides(realtimeVoice: "Puck"))
        #expect(overridden.entry.voice == "Puck")
        #expect(overridden.entry.screenFrameDelivery == .videoStream)
    }

    @Test
    func clientDeclaresItsDeliveryAndForgetsItAtShutdown() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for (match, delivery) in [
            (try geminiMatch(), SwiftFeatureScreenShare.Delivery.videoStream),
            (try openAIMatch(), .imageItems),
            (try xAIMatch(), .unsupported)
        ] {
            let runtime = SwiftFeatureRuntime(features: [])
            let server = FakeRealtimeServer(kind: .gemini)
            let client = makeClient(match: match, server: server, runtime: runtime, directory: directory)
            let executorID = await client.toolExecutor.screenShareOwnerID
            #expect(runtime.screenShare.delivery(executorID: executorID) == delivery)

            let owner = SwiftFeatureScreenShare.Owner(executorID: executorID, sessionID: "session")
            #expect(runtime.screenShare.begin(owner: owner) != nil)
            #expect(runtime.screenCaptureStopRequestCount == 0)
            await client.shutdown()
            #expect(runtime.screenShare.delivery(executorID: executorID) == .unsupported)
            #expect(runtime.screenShare.activeOwner() == nil)
            // The share was still open when the executor shut down, so the host
            // asked the feature to stop capturing the screen.
            let stopRequested = try await waitForStopRequest(of: runtime)
            #expect(stopRequested)
        }
    }

    // MARK: Messages

    @Test
    func geminiFrameIsOneRealtimeVideoInput() throws {
        let dialect = GeminiLiveDialect()
        let messages = dialect.screenFrameMessages(jpeg: firstJPEG, itemID: "zscr_a", replacing: "zscr_b")
        #expect(messages.count == 1)
        let message = try #require(messages.first)
        #expect(Set(message.keys) == ["realtimeInput"])
        let input = try #require(message["realtimeInput"] as? [String: Any])
        #expect(Set(input.keys) == ["video"])
        let video = try #require(input["video"] as? [String: Any])
        #expect(video["mimeType"] as? String == "image/jpeg")
        #expect(video["data"] as? String == firstJPEG.base64EncodedString())
        #expect(geminiVideo(decoded(try RealtimeWireJSON.encode(message))) == firstJPEG)

        #expect(dialect.screenFrameRemoval(itemID: "zscr_a") == nil)
        #expect(dialect.screenFrameMessages(jpeg: Data(), itemID: "zscr_a", replacing: nil).isEmpty)
    }

    @Test
    func openAIFrameIsAnImageItemThatRemovesThePreviousOne() throws {
        let dialect = OpenAIRealtimeDialect(style: .openAI)

        let first = dialect.screenFrameMessages(jpeg: firstJPEG, itemID: "zscr_first", replacing: nil)
        #expect(first.count == 1)
        let create = try #require(first.first)
        #expect(create["type"] as? String == "conversation.item.create")
        #expect(create["event_id"] as? String == "zencode_screen_frame")
        let item = try #require(create["item"] as? [String: Any])
        #expect(item["id"] as? String == "zscr_first")
        #expect(item["type"] as? String == "message")
        #expect(item["role"] as? String == "user")
        let content = try #require(item["content"] as? [[String: Any]])
        #expect(content.count == 2)
        #expect(content.first?["type"] as? String == "input_image")
        #expect(content.last?["type"] as? String == "input_text")
        #expect(content.last?["text"] as? String == RemoteGenerationClient.screenGuidance)
        #expect(content.first?["image_url"] as? String == "data:image/jpeg;base64," + firstJPEG.base64EncodedString())

        let second = dialect.screenFrameMessages(jpeg: secondJPEG, itemID: "zscr_second", replacing: "zscr_first")
        let encoded = try second.map { decoded(try RealtimeWireJSON.encode($0)) }
        #expect(encoded.count == 2)
        #expect(openAIImage(encoded[0])?.id == "zscr_second")
        #expect(openAIImage(encoded[0])?.jpeg == secondJPEG)
        #expect(openAIRemoval(encoded[1]) == "zscr_first")
        // A frame never asks for a response.
        #expect(!encoded.contains { $0["type"] as? String == "response.create" })

        let removal = try #require(dialect.screenFrameRemoval(itemID: "zscr_second"))
        #expect(removal["type"] as? String == "conversation.item.delete")
        #expect(removal["event_id"] as? String == "zencode_screen_frame_delete")
        #expect(removal["item_id"] as? String == "zscr_second")
    }

    @Test
    func xAITakesNoFrames() {
        let dialect = OpenAIRealtimeDialect(style: .xAI)
        #expect(dialect.screenFrameMessages(jpeg: firstJPEG, itemID: "zscr_a", replacing: "zscr_b").isEmpty)
        #expect(dialect.screenFrameRemoval(itemID: "zscr_a") == nil)
    }

    @Test
    func screenFrameItemIDsFitTheProviderLimit() {
        let ids = (0..<200).map { _ in RealtimeScreenFrameItemID.make() }
        #expect(Set(ids).count == ids.count)
        for id in ids {
            #expect(id.hasPrefix("zscr_"))
            #expect(id.count == 29)
            #expect(id.count <= RealtimeScreenFrameItemID.maximumLength)
            let digits = id.dropFirst("zscr_".count)
            #expect(digits.count == 24)
            #expect(digits.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        }
    }

    // MARK: Parser

    @Test
    func openAIParserMapsScreenFrameErrors() throws {
        var parser = OpenAIRealtimeDialect(style: .openAI).makeParser()
        let rejected = #"{"type":"error","error":{"type":"invalid_request_error","code":"invalid_value","event_id":"zencode_screen_frame"}}"#
        #expect(try parser.parse(rejected) == [.screenFrameRejected])
        let removal = #"{"type":"error","error":{"type":"invalid_request_error","code":"item_not_found","event_id":"zencode_screen_frame_delete"}}"#
        #expect(try parser.parse(removal) == [.ignored])
        let truncation = #"{"type":"error","error":{"type":"invalid_request_error","event_id":"zencode_truncate"}}"#
        #expect(try parser.parse(truncation) == [.ignored])
        let other = #"{"type":"error","error":{"type":"invalid_request_error","code":"server_error","event_id":"other"}}"#
        #expect(try parser.parse(other) == [.failure(RealtimeFailure(.serverError, providerStatus: "server_error"))])
    }

    // MARK: Connection

    @Test
    func connectionDropsScreenFramesWhenTheQueueIsFull() async throws {
        let server = FakeRealtimeServer(kind: .gemini)
        let dialect = GeminiLiveDialect()
        // Audio and frames may use half of the capacity: 4 messages.
        let connection = RealtimeConnection(dialect: dialect, socketFactory: server.factory, outgoingCapacity: 8)
        let frame = dialect.screenFrameMessages(jpeg: firstJPEG, itemID: "zscr_a", replacing: nil)
        #expect(await connection.sendScreenFrame(frame) == false)

        try await connection.open(configuration: RealtimeSessionConfiguration(modelID: "gemini-live", instructions: ""))
        let socket = try #require(server.sockets.first)
        socket.holdWrites()
        for _ in 0..<3 {
            try await connection.send(["realtimeInput": ["text": "hold"]])
        }
        // Three messages wait: a pair of messages does not fit, one does.
        #expect(await connection.sendScreenFrame([["a": 1], ["b": 2]]) == false)
        #expect(await connection.sendScreenFrame(dialect.screenFrameMessages(
            jpeg: firstJPEG, itemID: "zscr_a", replacing: nil
        )))
        // Now the queue is full for frames: they are dropped, without an error
        // and without closing the connection.
        #expect(await connection.sendScreenFrame(dialect.screenFrameMessages(
            jpeg: secondJPEG, itemID: "zscr_b", replacing: nil
        )) == false)
        #expect(await connection.isReady)
        #expect(!(await connection.isClosed))

        socket.releaseWrites()
        try await waitUntil("a frame fits again") {
            await connection.sendScreenFrame(dialect.screenFrameMessages(
                jpeg: thirdJPEG, itemID: "zscr_c", replacing: nil
            ))
        }
        try await waitUntil("the frames are written") {
            socket.sent.map(decoded).compactMap(geminiVideo).count == 2
        }
        #expect(socket.sent.map(decoded).compactMap(geminiVideo) == [firstJPEG, thirdJPEG])
        #expect(await connection.isReady)
        await connection.close()
    }

    // MARK: Gemini Live

    @Test
    func geminiSendsOnlyNewFramesWhileTheConnectionIsInUse() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        let server = harness.server
        let client = harness.client

        harness.share.receiveForCapture(frameEvent(sequence: 1, jpeg: firstJPEG))
        server.setHoldsAnswers(true)
        let prompt = Task { try await harness.prompt() }
        try await waitUntil("the prompt is sent") {
            server.sent(on: 0).contains(where: isGeminiText)
        }
        // The frame goes right before the prompt.
        let opening = server.sent(on: 0)
        let videoIndex = try #require(opening.firstIndex { geminiVideo($0) != nil })
        let textIndex = try #require(opening.firstIndex(where: isGeminiText))
        #expect(videoIndex < textIndex)
        #expect(geminiVideo(opening[videoIndex]) == firstJPEG)

        // During the turn the timer sends each new frame once.
        harness.share.receiveForCapture(frameEvent(sequence: 2, jpeg: secondJPEG))
        try await waitUntil("the second frame is sent") {
            server.sent(on: 0).compactMap(geminiVideo).contains(secondJPEG)
        }
        try await waitForTicks(4, of: client)
        #expect(server.sent(on: 0).compactMap(geminiVideo) == [firstJPEG, secondJPEG])

        server.releaseAnswers()
        #expect(try await prompt.value == "ok")

        // An idle connection gets no frame.
        harness.share.receiveForCapture(frameEvent(sequence: 3, jpeg: thirdJPEG))
        try await waitForTicks(4, of: client)
        #expect(server.sent(on: 0).compactMap(geminiVideo) == [firstJPEG, secondJPEG])

        // The next prompt brings it.
        #expect(try await harness.prompt() == "ok")
        let messages = server.sent(on: 0)
        #expect(messages.compactMap(geminiVideo) == [firstJPEG, secondJPEG, thirdJPEG])
        let thirdIndex = try #require(messages.firstIndex { geminiVideo($0) == thirdJPEG })
        let secondTextIndex = try #require(messages.lastIndex(where: isGeminiText))
        #expect(thirdIndex < secondTextIndex)
        #expect(server.sockets.count == 1)
        await harness.finish()
    }

    /// Simulate the tool result on a connection that was already open when
    /// the feature started. Exercise the same send path as text and voice.
    private func sendStartReply(_ client: isolated RealtimeGenerationClient, sessionID: String) async throws {
        let live = try #require(client.liveConnections[sessionID])
        let call = RealtimeToolCall(id: UUID().uuidString, wireName: "macos.screen", argumentsJSON: #"{"action":"start"}"#)
        let result = DirectAgentToolResult(output: #"{"ok":true,"streaming":true}"#, summary: "Started")
        try await client.sendExecutedToolResult(call, local: call.directToolCall, result: result, sessionID: sessionID, live: live)
    }

    @Test
    func geminiGuidanceIsScopedToTheConfirmedCapture() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        let server = harness.server
        harness.share.end(owner: harness.owner)
        _ = try await harness.prompt("Hello")
        let socket = try #require(server.sockets.first)
        #expect(!socket.sent.contains { $0.contains("Visual assistance") })

        let capture = try #require(harness.share.begin(owner: harness.owner, awaitingStart: true))
        try await sendStartReply(harness.client, sessionID: harness.sessionID)
        try #require(harness.share.confirmStart(capture))
        try await sendStartReply(harness.client, sessionID: harness.sessionID)
        try await sendStartReply(harness.client, sessionID: harness.sessionID)
        try await waitUntil("the three tool responses arrive") {
            server.sent(on: 0).filter { $0["toolResponse"] != nil }.count == 3
        }
        let replies = socket.sent.filter { $0.contains("toolResponse") }
        try #require(replies.count == 3)
        #expect(!replies[0].contains("Visual assistance"))
        #expect(replies[1].contains("Visual assistance"))
        #expect(!replies[2].contains("Visual assistance"))
        #expect(server.sent(on: 0).filter(isGeminiText).count == 1)
        _ = try await harness.prompt()
        #expect(server.sockets.count == 1)

        // The next prompt must not reuse the socket, even before a timer tick.
        await harness.client.stopScreenFrames()
        harness.share.end(owner: harness.owner)
        _ = try await harness.prompt("Done")
        try #require(server.sockets.count == 2)
        #expect(!server.sockets[1].sent.contains { $0.contains("Visual assistance") })
        await harness.finish()
    }

    @Test
    func geminiNeverSendsAPromptToASetupWhoseCaptureEnded() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        let server = harness.server
        server.holdInitialSetup()
        let prompt = Task { try await harness.prompt() }
        try await waitUntil("the initial setup is in flight") {
            server.sockets.first?.sent.contains { $0.contains("Visual assistance") } == true
        }
        harness.share.end(owner: harness.owner)
        let stale = try #require(server.sockets.first)
        stale.post(#"{"setupComplete":{}}"#)
        #expect(try await prompt.value == "ok")
        #expect(!server.sent(on: 0).contains(where: isGeminiText))
        try #require(server.sockets.count == 2)
        #expect(!server.sockets[1].sent.contains { $0.contains("Visual assistance") })
        #expect(server.sent(on: 1).filter(isGeminiText).count == 1)
        await harness.finish()
    }

    @Test
    func geminiVoiceDropsGuidanceAndResumptionOnExpiry() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        let server = harness.server
        let link = try await harness.client.attachVoice(sessionID: harness.sessionID, authorizationTurnID: UUID())
        try await waitUntil("voice setup with screen guidance") {
            server.sockets.first?.sent.contains { $0.contains("Visual assistance") } == true
        }
        let socket = try #require(server.sockets.first)
        socket.post(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"active-handle"}}"#)
        try await waitUntil("the live session can resume") {
            await harness.client.resumptionHandles[harness.sessionID]?.handle == "active-handle"
        }
        harness.share.receiveForCapture(.event(FeaturePersistentEvent(
            event: SwiftFeatureScreenShare.endedEventName, attributes: ["reason": "expired"]
        )))
        try await waitUntil("voice reconnects without the expired capture") {
            server.sent(on: 1).contains { $0["setup"] != nil }
        }
        let fresh = server.sockets[1].sent
        #expect(!fresh.contains { $0.contains("Visual assistance") || $0.contains("active-handle") })
        #expect(!server.sent(on: 1).contains(where: isGeminiText))
        await link.close()
        await harness.finish()
    }

    @Test
    func geminiSendsTheLatestFrameOnceOnANewConnection() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        let server = harness.server

        harness.share.receiveForCapture(frameEvent(sequence: 1, jpeg: firstJPEG))
        #expect(try await harness.prompt() == "ok")
        #expect(server.sent(on: 0).compactMap(geminiVideo) == [firstJPEG])

        // The provider drops the socket; the next prompt opens another one.
        try #require(server.sockets.first).serverClose()
        try await waitUntil("the client retires the connection") {
            await !hasLiveConnection(harness.client, sessionID: harness.sessionID)
        }
        #expect(try await harness.prompt() == "ok")
        #expect(server.sockets.count == 2)
        #expect(server.sockets[1].sent.contains { $0.contains("Visual assistance") })
        let messages = server.sent(on: 1)
        #expect(messages.compactMap(geminiVideo) == [firstJPEG])
        let videoIndex = try #require(messages.firstIndex { geminiVideo($0) != nil })
        let textIndex = try #require(messages.firstIndex(where: isGeminiText))
        #expect(videoIndex < textIndex)
        await harness.finish()
    }

    @Test
    func geminiVoiceGetsFramesOnlyWhileTheMicrophoneStreams() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        let server = harness.server
        let client = harness.client
        harness.share.receiveForCapture(frameEvent(sequence: 1, jpeg: firstJPEG))

        let link = try await client.attachVoice(sessionID: harness.sessionID, authorizationTurnID: UUID())
        let ready = Flag()
        let events = Task {
            for await event in link.events where event == .ready {
                ready.set()
            }
        }
        try await waitUntil("the voice is ready") { ready.isSet }
        // Ready but silent: no frame yet.
        try await waitForTicks(3, of: client)
        #expect(server.sent(on: 0).compactMap(geminiVideo).isEmpty)

        let chunk = Data(repeating: 0, count: 960)
        link.sendAudio(chunk)
        try await waitUntil("the first frame is sent") {
            server.sent(on: 0).compactMap(geminiVideo) == [firstJPEG]
        }

        // A paused microphone ends its stream: no frame keeps the connection alive.
        link.endAudioStream()
        try await waitUntil("the audio stream ends") {
            server.sent(on: 0).contains(where: isGeminiAudioEnd)
        }
        harness.share.receiveForCapture(frameEvent(sequence: 2, jpeg: secondJPEG))
        try await waitForTicks(4, of: client)
        #expect(server.sent(on: 0).compactMap(geminiVideo) == [firstJPEG])

        link.sendAudio(chunk)
        try await waitUntil("the second frame is sent") {
            server.sent(on: 0).compactMap(geminiVideo) == [firstJPEG, secondJPEG]
        }
        await link.close()
        await events.value
        await harness.finish()
    }

    // MARK: OpenAI Realtime

    @Test
    func openAIKeepsAtMostOneScreenImage() async throws {
        let harness = try await Harness(match: try openAIMatch(), kind: .openAI)
        let server = harness.server
        let client = harness.client

        harness.share.receiveForCapture(frameEvent(sequence: 1, jpeg: firstJPEG))
        #expect(try await harness.prompt() == "ok")
        var messages = server.sent(on: 0)
        let first = try #require(messages.compactMap(openAIImage).first)
        #expect(first.jpeg == firstJPEG)
        #expect(first.id.count <= 32)
        #expect(messages.compactMap(openAIRemoval).isEmpty)
        let imageIndex = try #require(messages.firstIndex { openAIImage($0) != nil })
        let textIndex = try #require(messages.firstIndex(where: isOpenAIText))
        #expect(imageIndex < textIndex)

        // The next frame replaces the image: create, then delete the previous one.
        harness.share.receiveForCapture(frameEvent(sequence: 2, jpeg: secondJPEG))
        #expect(try await harness.prompt() == "ok")
        messages = server.sent(on: 0)
        let images = messages.compactMap(openAIImage)
        #expect(images.map(\.jpeg) == [firstJPEG, secondJPEG])
        let second = try #require(images.last)
        #expect(second.id != first.id)
        #expect(messages.compactMap(openAIRemoval) == [first.id])
        let secondImageIndex = try #require(messages.firstIndex { openAIImage($0)?.id == second.id })
        let removalIndex = try #require(messages.firstIndex { openAIRemoval($0) == first.id })
        #expect(secondImageIndex < removalIndex)
        // One response per prompt: a frame never asks for one.
        #expect(messages.filter { $0["type"] as? String == "response.create" }.count == 2)

        // The end of the share removes the last image, also on an idle connection.
        harness.share.end(owner: harness.owner)
        try await waitUntil("the last image is removed") {
            server.sent(on: 0).compactMap(openAIRemoval) == [first.id, second.id]
        }
        try await waitForTicks(3, of: client)
        #expect(server.sent(on: 0).compactMap(openAIRemoval) == [first.id, second.id])
        #expect(server.sent(on: 0).compactMap(openAIImage).count == 2)
        await harness.finish()
    }

    /// Keep the timer out of the test: the continuation of the tool round
    /// itself must remove the image, in both the text and voice consumers.
    @Test(arguments: [false, true])
    func openAIRemovesTheStoppedShareBeforeContinuingAToolRound(voice: Bool) async throws {
        let harness = try await Harness(match: try openAIMatch(), kind: .openAI)
        let server = harness.server
        harness.share.receiveForCapture(frameEvent(sequence: 1, jpeg: firstJPEG))
        server.setHoldsAnswers(true)
        let prompt = Task { try await harness.prompt() }
        try await waitUntil("the first response is requested") {
            server.sent(on: 0).contains { $0["type"] as? String == "response.create" }
        }
        let image = try #require(server.sent(on: 0).compactMap(openAIImage).first)
        let socket = try #require(server.sockets.first)
        if voice {
            server.releaseAnswers()
            _ = try await prompt.value
            _ = try await harness.client.attachVoice(sessionID: harness.sessionID, authorizationTurnID: UUID())
        } else {
            server.setHoldsAnswers(false)
        }
        await harness.client.stopScreenFrames()
        socket.post(#"{"type":"response.created"}"#)
        socket.post(#"{"type":"response.function_call_arguments.done","call_id":"stop","name":"macos.screen","arguments":"{\"action\":\"stop\"}"}"#)
        // Simulate the feature's end notification without capturing a real display.
        harness.share.end(owner: harness.owner)
        socket.post(#"{"type":"response.done","response":{"status":"completed"}}"#)
        try await waitUntil("the response after the tool is requested") {
            server.sent(on: 0).filter { $0["type"] as? String == "response.create" }.count == 2
        }
        let messages = server.sent(on: 0)
        let continuation = try #require(messages.lastIndex { $0["type"] as? String == "response.create" })
        #expect(messages[..<continuation].compactMap(openAIRemoval) == [image.id])
        if !voice { _ = try await prompt.value }
        await harness.finish()
    }

    @Test
    func openAIRefusalMarksImagesUnsupportedAndKeepsTheSession() async throws {
        let harness = try await Harness(match: try openAIMatch(), kind: .openAI)
        let server = harness.server
        server.setRejectsImages(true)

        harness.share.receiveForCapture(frameEvent(sequence: 1, jpeg: firstJPEG))
        #expect(try await harness.prompt() == "ok")
        try await waitUntil("the refusal is recorded") {
            harness.share.imagesUnsupported(harness.owner)
        }

        harness.share.receiveForCapture(frameEvent(sequence: 2, jpeg: secondJPEG))
        #expect(try await harness.prompt() == "ok")
        let messages = server.sent(on: 0)
        #expect(messages.compactMap(openAIImage).map(\.jpeg) == [firstJPEG])
        #expect(messages.filter(isOpenAIText).count == 2)
        // Nothing is removed when the share ends: the refused image never was added.
        harness.share.end(owner: harness.owner)
        try await waitForTicks(3, of: harness.client)
        #expect(server.sent(on: 0).compactMap(openAIRemoval).isEmpty)
        #expect(server.sockets.count == 1)
        await harness.finish()
    }
}
