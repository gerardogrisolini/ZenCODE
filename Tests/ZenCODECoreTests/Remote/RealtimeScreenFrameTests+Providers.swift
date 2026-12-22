//
//  RealtimeScreenFrameTests+Providers.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

extension RealtimeScreenFrameTests {
    // MARK: Gemini Live

    @Test
    func geminiSendsOnlyNewFramesWhileTheConnectionIsInUse() async throws {
        let harness = try await Harness(match: try geminiMatch(), kind: .gemini)
        let server = harness.server
        let client = harness.client

        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 1, jpeg: firstJPEG))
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
        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 2, jpeg: secondJPEG))
        try await waitUntil("the second frame is sent") {
            server.sent(on: 0).compactMap(geminiVideo).contains(secondJPEG)
        }
        try await waitForTicks(4, of: client)
        #expect(server.sent(on: 0).compactMap(geminiVideo) == [firstJPEG, secondJPEG])

        server.releaseAnswers()
        #expect(try await prompt.value == "ok")

        // An idle connection gets no frame.
        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 3, jpeg: thirdJPEG))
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

        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 1, jpeg: firstJPEG))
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
        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 1, jpeg: firstJPEG))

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
        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 2, jpeg: secondJPEG))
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

        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 1, jpeg: firstJPEG))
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
        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 2, jpeg: secondJPEG))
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
        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 1, jpeg: firstJPEG))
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

        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 1, jpeg: firstJPEG))
        #expect(try await harness.prompt() == "ok")
        try await waitUntil("the refusal is recorded") {
            harness.share.imagesUnsupported(harness.owner)
        }

        harness.share.receiveForCapture(realtimeFrameEvent(sequence: 2, jpeg: secondJPEG))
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
