//
//  RealtimeVoiceLink.swift
//  ZenCODE
//

import Foundation
import Synchronization

/// A provider-neutral event delivered by a live voice attachment.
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
    /// The collected transcripts of a finished or interrupted voice turn.
    case voiceTurn(input: String, output: String)
    /// A local tool started (nil outcome) or finished with a status.
    case tool(name: String, outcome: DirectAgentToolResult.Status?)
    /// The final event of the link, after which the stream ends.
    case closed(RealtimeVoiceCloseReason)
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

/// The audio input and event stream of a live voice attachment.
public final class RealtimeVoiceLink: Sendable {
    /// The authorization turn ID used for voice tool calls on this link.
    public let id: UUID
    public let providerDisplayName: String
    public let modelDisplayName: String
    /// The event stream, retaining the newest 512 events when backlogged.
    public let events: AsyncStream<RealtimeVoiceEvent>

    private typealias CloseHandler = @Sendable (RealtimeVoiceCloseReason) -> Void

    private enum State: Sendable {
        case open([CloseHandler])
        case closed(RealtimeVoiceCloseReason)
    }

    private let state = Mutex<State>(.open([]))
    private let continuation: AsyncStream<RealtimeVoiceEvent>.Continuation
    private let audioHandler: @Sendable (Data) -> Void
    private let endAudioHandler: @Sendable () -> Void

    /// Whether the link is attached, even while the socket is not ready.
    public var isOpen: Bool {
        state.withLock { if case .open = $0 { true } else { false } }
    }

    package init(
        id: UUID = UUID(),
        providerDisplayName: String,
        modelDisplayName: String,
        sendAudio: @escaping @Sendable (Data) -> Void,
        endAudioStream: @escaping @Sendable () -> Void
    ) {
        self.id = id
        self.providerDisplayName = providerDisplayName
        self.modelDisplayName = modelDisplayName
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(512))
        audioHandler = sendAudio
        endAudioHandler = endAudioStream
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

    /// Detaches the link, closes its event stream, and invokes close handlers.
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

    /// Marks the link closed synchronously and delivers the final event once.
    package func finish(_ reason: RealtimeVoiceCloseReason) {
        let handlers: [CloseHandler] = state.withLock { state in
            guard case let .open(handlers) = state else { return [] }
            state = .closed(reason)
            continuation.yield(.closed(reason))
            continuation.finish()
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
