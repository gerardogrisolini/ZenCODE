//
//  RealtimeVoiceLink.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization

/// A provider-neutral audio or control event delivered by a live voice attachment.
public enum RealtimeVoiceEvent: Sendable, Equatable {
    /// The socket is ready for audio, including after a reconnect.
    case ready
    /// A PCM16 chunk to play, from either a text or a voice turn.
    case audio(Data)
    /// The response was interrupted; stop playing its queued audio.
    case interrupted
    /// The response finished normally.
    case turnComplete
    /// The server detected the start of user speech outside a text turn.
    case userSpoke
    /// The final event of the link, after which the stream ends.
    case closed(RealtimeVoiceCloseReason)
}

/// An ordered conversation event for presenting a live voice turn as chat.
public enum RealtimeVoiceConversationEvent: Sendable, Equatable {
    /// The trimmed, nonempty user utterance, before the corresponding response.
    case userTranscript(String)
    /// An incremental transcript of the assistant's speech.
    case assistantTranscript(String)
    /// An incremental summary of the assistant's reasoning, shown as thinking
    /// and never spoken.
    case assistantThought(String)
    case toolStarted(DirectAgentToolCall)
    case toolCompleted(DirectAgentToolCall, DirectAgentToolResult)
    /// A server voice turn ended; pending tools, or a server interaction
    /// still in progress, keep the turn open and may lead to another server
    /// turn.
    case responseEnded(toolsPending: Bool)
}

/// Why a live voice attachment ended.
public enum RealtimeVoiceCloseReason: Sendable, Equatable {
    /// The attachment was closed or replaced without ending the session.
    case detached
    /// The owning session was closed or replaced, or the backend shut down.
    case sessionEnded
    /// The connection could not continue; the message is safe to show.
    case failed(String)
}

/// The local playback of a live voice was cut short.
package struct RealtimeVoicePlaybackCut: Sendable, Equatable {
    /// How much of the audio delivered on the link was heard, in bytes from
    /// its first `.audio` event, whether that audio was played or dropped.
    package let heardAudioBytes: Int
    /// Whether the response in progress is cancelled too (`Esc`), rather
    /// than being stopped by the provider itself (the user spoke).
    package let cancelsResponse: Bool

    package init(heardAudioBytes: Int, cancelsResponse: Bool) {
        self.heardAudioBytes = heardAudioBytes
        self.cancelsResponse = cancelsResponse
    }
}

/// The audio input and event streams of a live voice attachment.
public final class RealtimeVoiceLink: Sendable {
    /// The authorization turn ID used for voice tool calls on this link.
    public let id: UUID
    public let providerDisplayName: String
    public let modelDisplayName: String
    /// How long live voice may stay quiet before it pauses itself; `nil`
    /// never pauses it.
    package let idlePause: Duration?
    package static let defaultIdlePause: Duration = .seconds(300)
    /// The event stream, retaining the newest 512 events when backlogged.
    public let events: AsyncStream<RealtimeVoiceEvent>
    /// The ordered conversation stream. Unlike audio, its events are not dropped.
    public let conversation: AsyncStream<RealtimeVoiceConversationEvent>

    private typealias CloseHandler = @Sendable (RealtimeVoiceCloseReason) -> Void

    private enum State: Sendable {
        case open([CloseHandler])
        case closed(RealtimeVoiceCloseReason)
    }

    private let state = Mutex<State>(.open([]))
    private let continuation: AsyncStream<RealtimeVoiceEvent>.Continuation
    private let conversationContinuation: AsyncStream<RealtimeVoiceConversationEvent>.Continuation
    private let conversationActivity = Mutex<ContinuousClock.Instant?>(nil)
    private let audioHandler: @Sendable (Data) -> Void
    private let endAudioHandler: @Sendable () -> Void
    private let playbackCutHandler: @Sendable (RealtimeVoicePlaybackCut) -> Void

    /// Whether the link is attached, even while the socket is not ready.
    public var isOpen: Bool {
        state.withLock { if case .open = $0 { true } else { false } }
    }

    package init(
        id: UUID = UUID(),
        providerDisplayName: String,
        modelDisplayName: String,
        sendAudio: @escaping @Sendable (Data) -> Void,
        endAudioStream: @escaping @Sendable () -> Void,
        playbackCut: @escaping @Sendable (RealtimeVoicePlaybackCut) -> Void = { _ in },
        idlePause: Duration? = RealtimeVoiceLink.defaultIdlePause
    ) {
        self.id = id
        self.providerDisplayName = providerDisplayName
        self.modelDisplayName = modelDisplayName
        self.idlePause = idlePause
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(512))
        (conversation, conversationContinuation) = AsyncStream.makeStream()
        audioHandler = sendAudio
        endAudioHandler = endAudioStream
        playbackCutHandler = playbackCut
    }

    /// Queues a PCM16 microphone chunk without waiting; drops it if not ready.
    public func sendAudio(_ pcm16: Data) {
        guard isOpen else { return }
        audioHandler(pcm16)
    }

    /// Queues an end marker without waiting, if the ready provider supports it.
    public func endAudioStream() {
        guard isOpen else { return }
        endAudioHandler()
    }

    /// Reports without waiting that the playback was cut short, so that the
    /// provider forgets what was not heard and, for `Esc`, stops answering.
    package func playbackWasCut(_ cut: RealtimeVoicePlaybackCut) {
        guard isOpen else { return }
        playbackCutHandler(cut)
    }

    /// Detaches the link, closes both event streams, and invokes close handlers.
    public func close() async {
        finish(.detached)
    }

    /// Delivers an event only while the link is open.
    package func yield(_ event: RealtimeVoiceEvent) {
        state.withLock { state in
            guard case .open = state else { return }
            continuation.yield(event)
        }
    }

    /// Delivers conversation events without making audio mode a stream consumer.
    package func yieldConversation(_ event: RealtimeVoiceConversationEvent) {
        state.withLock { state in
            guard case .open = state else { return }
            switch event {
            case .userTranscript, .assistantTranscript, .assistantThought, .toolStarted, .toolCompleted:
                conversationActivity.withLock { $0 = .now }
            case .responseEnded:
                break
            }
            conversationContinuation.yield(event)
        }
    }

    /// Used by the audio controller to account for transcript and tool activity.
    var lastConversationActivity: ContinuousClock.Instant? {
        conversationActivity.withLock { $0 }
    }

    /// Marks the link closed synchronously and delivers the final event once.
    package func finish(_ reason: RealtimeVoiceCloseReason) {
        let handlers: [CloseHandler] = state.withLock { state in
            guard case let .open(handlers) = state else { return [] }
            state = .closed(reason)
            continuation.yield(.closed(reason))
            continuation.finish()
            conversationContinuation.finish()
            return handlers
        }
        for handler in handlers { handler(reason) }
    }

    /// Registers a one-shot handler, or calls it immediately if already closed.
    package func onClose(_ handler: @escaping @Sendable (RealtimeVoiceCloseReason) -> Void) {
        let reason: RealtimeVoiceCloseReason? = state.withLock { state in
            switch state {
            case var .open(handlers):
                handlers.append(handler)
                state = .open(handlers)
                return nil
            case let .closed(reason):
                return reason
            }
        }
        if let reason { handler(reason) }
    }
}
