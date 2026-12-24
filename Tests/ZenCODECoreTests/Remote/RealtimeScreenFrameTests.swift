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

let firstJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])
let secondJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x02, 0xFF, 0xD9])
let thirdJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x03, 0xFF, 0xD9])

/// The deadline of every wait: it only bounds a failure.
private let waitDeadline: Duration = .seconds(30)

private struct WaitTimedOut: Error {}

/// Polls `condition` until it holds, failing after ``waitDeadline``.
func waitUntil(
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

func realtimeFrameEvent(sequence: UInt64, jpeg: Data, capturedAt: Date = Date()) -> FeaturePersistentProcessEvent {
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

func decoded(_ text: String) -> [String: Any] {
    (try? RealtimeWireJSON.decodeObject(text)) ?? [:]
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("RealtimeScreenFrameTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

// MARK: - Matches

func geminiMatch() throws -> RealtimeModelMatch {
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

func openAIMatch() throws -> RealtimeModelMatch {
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

// MARK: - Sent messages

/// A flag set from another task.
final class Flag: Sendable {
    private let value = Mutex(false)

    var isSet: Bool {
        value.withLock { $0 }
    }

    func set() {
        value.withLock { $0 = true }
    }
}

/// The JPEG of a Gemini `realtimeInput.video` message.
func geminiVideo(_ message: [String: Any]) -> Data? {
    guard let input = message["realtimeInput"] as? [String: Any],
          let video = input["video"] as? [String: Any],
          let data = video["data"] as? String else { return nil }
    return Data(base64Encoded: data)
}

func isGeminiText(_ message: [String: Any]) -> Bool {
    (message["realtimeInput"] as? [String: Any])?["text"] != nil
}

func isGeminiAudioEnd(_ message: [String: Any]) -> Bool {
    (message["realtimeInput"] as? [String: Any])?["audioStreamEnd"] != nil
}

/// The item ID and the JPEG of an OpenAI screen image item.
func openAIImage(_ message: [String: Any]) -> (id: String, jpeg: Data)? {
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
func openAIRemoval(_ message: [String: Any]) -> String? {
    guard message["type"] as? String == "conversation.item.delete",
          message["event_id"] as? String == "zencode_screen_frame_delete" else { return nil }
    return message["item_id"] as? String
}

func isOpenAIText(_ message: [String: Any]) -> Bool {
    guard message["type"] as? String == "conversation.item.create",
          let content = (message["item"] as? [String: Any])?["content"] as? [[String: Any]] else { return false }
    return content.first?["type"] as? String == "input_text"
}

// MARK: - Client

func makeClient(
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

func hasLiveConnection(_ client: isolated RealtimeGenerationClient, sessionID: String) -> Bool {
    client.liveConnections[sessionID] != nil
}

/// Lets the screen frame timer run `count` more times.
func waitForTicks(_ count: Int, of client: RealtimeGenerationClient) async throws {
    let start = await client.screenFrameTicks
    try await waitUntil("the timer ran \(count) more times") {
        await client.screenFrameTicks >= start + count
    }
}

/// A client with a session without tools and a share open for it.
struct Harness {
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
            #expect(runtime.screenShare.activeCapture()?.owner == nil)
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
        let messages = dialect.screenFrameMessages(jpeg: firstJPEG, guidance: SampleScreen.guidance, itemID: "zscr_a", replacing: "zscr_b")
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
        #expect(dialect.screenFrameMessages(jpeg: Data(), guidance: SampleScreen.guidance, itemID: "zscr_a", replacing: nil).isEmpty)
    }

    @Test
    func openAIFrameIsAnImageItemThatRemovesThePreviousOne() throws {
        let dialect = OpenAIRealtimeDialect(style: .openAI)

        let first = dialect.screenFrameMessages(jpeg: firstJPEG, guidance: SampleScreen.guidance, itemID: "zscr_first", replacing: nil)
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
        #expect(content.last?["text"] as? String == SampleScreen.guidance)
        #expect(content.first?["image_url"] as? String == "data:image/jpeg;base64," + firstJPEG.base64EncodedString())

        let second = dialect.screenFrameMessages(jpeg: secondJPEG, guidance: SampleScreen.guidance, itemID: "zscr_second", replacing: "zscr_first")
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
        #expect(dialect.screenFrameMessages(jpeg: firstJPEG, guidance: SampleScreen.guidance, itemID: "zscr_a", replacing: "zscr_b").isEmpty)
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
        let frame = dialect.screenFrameMessages(jpeg: firstJPEG, guidance: SampleScreen.guidance, itemID: "zscr_a", replacing: nil)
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
            jpeg: firstJPEG, guidance: SampleScreen.guidance, itemID: "zscr_a", replacing: nil
        )))
        // Now the queue is full for frames: they are dropped, without an error
        // and without closing the connection.
        #expect(await connection.sendScreenFrame(dialect.screenFrameMessages(
            jpeg: secondJPEG, guidance: SampleScreen.guidance, itemID: "zscr_b", replacing: nil
        )) == false)
        #expect(await connection.isReady)
        #expect(!(await connection.isClosed))

        socket.releaseWrites()
        try await waitUntil("a frame fits again") {
            await connection.sendScreenFrame(dialect.screenFrameMessages(
                jpeg: thirdJPEG, guidance: SampleScreen.guidance, itemID: "zscr_c", replacing: nil
            ))
        }
        try await waitUntil("the frames are written") {
            socket.sent.map(decoded).compactMap(geminiVideo).count == 2
        }
        #expect(socket.sent.map(decoded).compactMap(geminiVideo) == [firstJPEG, thirdJPEG])
        #expect(await connection.isReady)
        await connection.close()
    }
}
