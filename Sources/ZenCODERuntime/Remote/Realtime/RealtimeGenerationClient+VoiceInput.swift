//
//  RealtimeGenerationClient+VoiceInput.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization

/// Bounded microphone backlog. End markers and playback cuts share the FIFO
/// but do not use its audio budget, and no input is accepted without a ready
/// socket generation.
final class VoiceInput: Sendable {
    enum Payload: Sendable {
        case audio(Data)
        case end
        case playbackCut(RealtimeVoicePlaybackCut)
    }

    struct Message: Sendable {
        let generation: UInt64
        let payload: Payload
    }

    let messages: AsyncStream<Message>
    private let continuation: AsyncStream<Message>.Continuation
    private let state = Mutex((generation: UInt64?.none, pendingAudio: 0))

    init() {
        (messages, continuation) = AsyncStream.makeStream()
    }

    func setReadyGeneration(_ generation: UInt64?) {
        state.withLock { $0.generation = generation }
    }

    func enqueue(_ payload: Payload) {
        state.withLock { state in
            guard let generation = state.generation else { return }
            if case .audio = payload {
                guard state.pendingAudio < 64 else { return }
                state.pendingAudio += 1
            }
            continuation.yield(Message(generation: generation, payload: payload))
        }
    }

    func didTake(_ message: Message) {
        if case .audio = message.payload { state.withLock { $0.pendingAudio -= 1 } }
    }

    func finish() {
        setReadyGeneration(nil)
        continuation.finish()
    }
}
