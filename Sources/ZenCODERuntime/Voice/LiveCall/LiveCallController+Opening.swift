//
//  LiveCallController+Opening.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  How a GPT-Live call is opened: the offer, the call, then its media and its
//  control channel together. Nothing here holds the controller, so an opening
//  ends with it.
//

import Foundation

extension LiveCallController {
    /// What an opening needs of the controller, as it was when it started.
    struct OpeningRequest: Sendable {
        let services: Services
        let instructions: String
        let spokenTurns: [SpokenTurn]
        let offersVideo: Bool
        let videoSupport: LiveCallVideoSupport
        let limit: Duration
    }

    /// A call that is connected, with its microphone open.
    struct Connection: Sendable {
        let channel: any LiveCallControlChannel
        let mediaEvents: AsyncStream<LiveCallMediaEvent>
        let sendsVideo: Bool
    }

    /// Why the session cannot have a call, as a message to the user.
    struct Obstacle: Error {
        let message: String
    }

    /// Opens a call. When it throws, the microphone is released and nothing is
    /// left open.
    static func connect(_ request: OpeningRequest) async throws -> Connection {
        let services = request.services
        do {
            _ = try await availableSession(services)
            let offer = try await offer(video: request.offersVideo && !request.videoSupport.isRefused, services)
            // The time starts here: until now the user may have been answering
            // the permission request. Meanwhile the session may have changed.
            let deadline = ContinuousClock.now + request.limit
            let session = try await availableSession(services)
            let configuration = LiveCallSessionConfiguration(
                instructions: request.instructions,
                initialItems: initialItems(transcript: session.transcript, spokenTurns: request.spokenTurns)
            )
            let (call, accepted) = try await RemoteTransportCore.withTimeout(request.limit) {
                try await createCall(for: offer, configuration: configuration, request: request)
            }
            let channel = services.makeChannel(call)
            do {
                let takesVideo = try await RemoteTransportCore.withTimeout(ContinuousClock.now.duration(to: deadline)) {
                    try await connect(channel, to: call, media: services.media)
                }
                return Connection(
                    channel: channel,
                    mediaEvents: accepted.events,
                    sendsVideo: accepted.hasVideo && takesVideo
                )
            } catch {
                await channel.close()
                throw error
            }
        } catch {
            await services.media.close()
            throw error
        }
    }

    // MARK: - Steps

    private struct Offer: Sendable {
        let sdp: String
        let events: AsyncStream<LiveCallMediaEvent>
        let hasVideo: Bool
    }

    /// The session, when it can have a call.
    static func availableSession(_ services: Services) async throws(Obstacle) -> LiveCallSessionReading {
        guard let session = await services.readSession() else {
            throw Obstacle(message: sessionEndedMessage)
        }
        guard !session.isDrivenByTelegram else {
            throw Obstacle(message: telegramMessage)
        }
        return session
    }

    private static func offer(video: Bool, _ services: Services) async throws -> Offer {
        try Task.checkCancellation()
        // Each offer has a stream of its own: what happens to one does not reach
        // the next. The events are few, and none may be lost.
        let (events, continuation) = AsyncStream.makeStream(of: LiveCallMediaEvent.self)
        let sdp = try await services.media.offer(video: video) { continuation.yield($0) }
        return Offer(sdp: sdp, events: events, hasVideo: video)
    }

    /// Creates the call, and returns the offer that the server accepted: one
    /// without video, when it refuses the video.
    private static func createCall(
        for offer: Offer,
        configuration: LiveCallSessionConfiguration,
        request: OpeningRequest
    ) async throws -> (LiveCall, Offer) {
        let calls = request.services.calls
        do {
            return (try await calls.createCall(sdpOffer: offer.sdp, session: configuration), offer)
        } catch let error as LiveCallError where offer.hasVideo && error.refusesOffer {
            let offer = try await self.offer(video: false, request.services)
            let call = try await calls.createCall(sdpOffer: offer.sdp, session: configuration)
            // It was the video. Otherwise this call would have been refused too.
            request.videoSupport.refuse()
            return (call, offer)
        }
    }

    /// Connects the media and the control channel of `call` together, and
    /// returns whether the provider takes the video.
    private static func connect(
        _ channel: any LiveCallControlChannel,
        to call: LiveCall,
        media: any LiveCallMedia
    ) async throws -> Bool {
        try await withThrowingTaskGroup(of: Bool?.self) { group in
            group.addTask(name: "Live call media") { try await media.answer(call.sdpAnswer) }
            group.addTask(name: "Live call control channel") {
                try await channel.open()
                return nil
            }
            var takesVideo = false
            for try await case let answer? in group {
                takesVideo = answer
            }
            return takesVideo
        }
    }

    // MARK: - Failures

    /// Whether trying again may help after `error`: not when the user has to do
    /// something first.
    static func mayRecover(from error: any Error) -> Bool {
        switch error as? LiveCallError {
        case .signInExpired, .signInUnavailable, .accessDenied, .limitReached:
            false
        default:
            true
        }
    }

    static func description(of error: any Error) -> String {
        error is RemoteTransportError
            ? LiveCallError.timeout.localizedDescription
            : error.localizedDescription
    }
}
