//
//  RealtimeVoiceModeController+Events.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  What the live link and the audio device report while voice mode runs: the
//  playback of the provider's audio, its boundaries, and the end of the
//  connection.
//

import Foundation

extension RealtimeVoiceModeController {
    /// The notice shown once the link is ready and the audio device runs.
    static func listeningMessage(provider: String, model: String, audio: String) -> String {
        "Voice: listening (\(provider) live · \(model), \(audio)). Your voice and the tool results are sent to \(provider). Speak or type; /voice pauses or resumes, /voice off stops.\n"
    }

    // MARK: - Link

    /// Reads the events of the link for the whole life of the controller.
    func startEventTask() {
        guard eventTask == nil else {
            return
        }
        let events = link.events
        eventTask = Task(name: "ZenCODE.realtime-voice-events") { [weak self] in
            for await event in events {
                guard let self else {
                    return
                }
                await self.handle(event)
            }
            // The stream of a closed link is finished: nothing else arrives.
            await self?.streamEnded()
        }
    }

    private func streamEnded() async {
        guard isActive else {
            return
        }
        await stop()
    }

    private func handle(_ event: RealtimeVoiceEvent) async {
        guard isActive else {
            return
        }
        switch event {
        case .ready:
            // The next ones, after a reconnection, say nothing.
            linkBecameReady()
            // The turn of a replaced connection never completes: what is
            // queued of it plays on.
            if isTurnOpen {
                await turnCompleted()
            }
        case let .audio(data):
            await receiveAudio(data)
        case .interrupted:
            await turnInterrupted()
        case .turnComplete:
            await turnCompleted()
        case .userSpoke:
            await userSpoke()
        case let .closed(reason):
            await linkClosed(reason)
        }
    }

    /// The provider answers with audio: it is queued as it arrives.
    private func receiveAudio(_ data: Data) async {
        guard !isPaused, !isTurnDiscarded else {
            playbackPosition.received(data.count, queued: false, at: .now)
            return
        }
        if !isTurnOpen {
            isTurnOpen = true
            // A device without echo cancellation would hear its own playback,
            // and the provider can answer once it knows the microphone stream
            // ended: the microphone is suspended for the turn.
            if !hasEchoCancellation, !isCaptureSuspended {
                isCaptureSuspended = true
                audio.setCaptureEnabled(false)
                link.endAudioStream()
            }
        }
        audio.enqueuePlayback(data)
        playbackPosition.received(data.count, queued: true, at: .now)
        await reportSpeaking(true)
        touch()
    }

    /// The turn of the provider completed: its playback ends once the queue is
    /// empty. The turn `interruptPlayback` discarded ends here too.
    private func turnCompleted() async {
        let wasDiscarded = isTurnDiscarded
        let hadAudio = isTurnOpen
        isTurnOpen = false
        isTurnDiscarded = false
        if hadAudio, !wasDiscarded {
            audio.endPlaybackTurn()
        }
        if wasDiscarded {
            await reportSpeaking(false)
            if !isPaused {
                enableCapture()
            }
        }
        touch()
    }

    /// The provider stopped its answer by itself, e.g. because the user spoke.
    private func turnInterrupted() async {
        isTurnOpen = false
        isTurnDiscarded = false
        playbackPosition.interrupted(at: .now)
        audio.interruptPlayback()
        await reportSpeaking(false)
        if !isPaused {
            enableCapture()
        }
    }

    /// The user spoke. An answer still playing stops at once, also when the
    /// provider already finished sending it, since it sends audio faster than
    /// it plays: talking over an answer interrupts it. While the microphone
    /// is suspended for the reading, what the provider heard is not the user.
    private func userSpoke() async {
        touch()
        guard isSpeaking, !isPaused, !isCaptureSuspended else {
            return
        }
        // The provider stops an answer it is still generating by itself.
        await cutPlayback(cancelsResponse: false)
    }

    /// Drops the playback and the rest of the open turn, and tells the link
    /// how much of the answer was heard.
    func cutPlayback(cancelsResponse: Bool) async {
        let now = ContinuousClock.now
        let heard = playbackPosition.heardThrough(at: now)
        playbackPosition.interrupted(at: now)
        if isTurnOpen {
            isTurnDiscarded = true
        }
        audio.interruptPlayback()
        link.playbackWasCut(RealtimeVoicePlaybackCut(heardAudioBytes: heard, cancelsResponse: cancelsResponse))
        await reportSpeaking(false)
        if !isPaused {
            enableCapture()
        }
    }

    private func linkClosed(_ reason: RealtimeVoiceCloseReason) async {
        switch reason {
        case .detached:
            // The link was replaced or closed: the controller stops quietly.
            await stop()
        case .sessionEnded:
            await fail(Self.sessionEndedMessage)
        case let .failed(message):
            await fail(message)
        }
    }

    // MARK: - Audio device

    func handle(audioEvent event: RealtimeVoiceAudioEvent) async {
        guard isActive else {
            return
        }
        switch event {
        case .playbackDrained:
            // A turn already opened plays on: its capture stays suspended.
            if !isTurnOpen {
                await reportSpeaking(false)
                if !isPaused {
                    enableCapture()
                }
            }
            touch()
        case let .failed(message):
            await fail(message)
        }
    }
}
