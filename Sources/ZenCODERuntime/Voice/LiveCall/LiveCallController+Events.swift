//
//  LiveCallController+Events.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  What happens during a GPT-Live call: what is said, what the user
//  interrupts, and what the session shares.
//

import Foundation

extension LiveCallController {
    // MARK: - Media

    func handle(_ event: LiveCallMediaEvent, in id: UUID) async {
        guard let call, call.id == id else {
            return
        }
        switch event {
        case let .speaking(isVoiceHeard):
            self.isVoiceHeard = isVoiceHeard
            touch()
            await reportSpeaking()
        case .connectionLost:
            await callDropped(id, reason: "The connection was lost.")
        case .deviceChanged:
            await callDropped(id, reason: "The microphone or the speaker changed.")
        case .processEnded:
            await callDropped(
                id,
                reason: LiveCallMediaError.unavailable.localizedDescription,
                withoutVideo: call.screen != nil
            )
        }
    }

    // MARK: - Control channel

    func handle(_ event: LiveCallSidebandEvent, in id: UUID) async {
        guard let call, call.id == id else {
            return
        }
        switch event {
        case let .sessionStarted(model):
            self.call?.model = model
            await announce(in: id)
            if self.call?.id == id {
                await becomeReady()
            }
        case let .sessionUpdated(model):
            self.call?.model = model ?? call.model
        case let .transcriptAdded(speaker, text):
            touch()
            if speaker == .assistant {
                isAnswering = true
                lastAnswerText = .now
            } else {
                self.call?.unfinishedWords += text
            }
        case let .turnDone(speaker, transcript):
            touch()
            let turn = SpokenTurn(speaker: speaker, text: transcript)
            remember(turn)
            addToExchange(turn)
            if speaker == .assistant {
                isAnswering = false
                await endSilence()
            }
        case let .delegationCreated(delegationID, text):
            touch()
            await delegate(text, id: delegationID, in: id)
        case let .error(message, code):
            guard let problem = message ?? code, self.call?.shownProblems.insert(problem).inserted == true else {
                return
            }
            await callbacks.systemMessage(Self.problemMessage(problem))
        case .reconnecting:
            // The end of the answer may be lost.
            isAnswering = false
            self.call?.reach = .reconnecting
        case .reconnected:
            await becomeReady()
        case .ended(.closed), .ended(.callEnded):
            await callDropped(id, reason: "GPT-Live closed the call.")
        case let .ended(.failed(error)):
            // An expired sign-in too: a new call renews it.
            await callDropped(id, reason: error.localizedDescription)
        }
    }

    /// Tells the user that the call is open, and again when GPT-Live starts or
    /// stops seeing the screen.
    private func announce(in id: UUID) async {
        guard let call, call.id == id, announcedVideo != call.sendsVideo else {
            return
        }
        announcedVideo = call.sendsVideo
        await callbacks.systemMessage(Self.listeningMessage(model: call.model, seesScreen: call.sendsVideo))
    }

    // MARK: - Interruption

    /// Silences the rest of the answer and asks the model to stop. The next
    /// answer is heard again.
    package func interruptPlayback() async {
        guard let call, !isSilenced, isSpeaking || isAnswering else {
            return
        }
        isSilenced = true
        lastAnswerText = .now
        // The end of the answer may never be told, such as when the control
        // channel was connecting again.
        silenceTask = Task(name: "Live call silence") { [weak self] in
            while let remaining = await self?.remainingSilence, remaining > .zero {
                guard (try? await Task.sleep(for: remaining)) != nil else {
                    return
                }
            }
            await self?.silenceElapsed()
        }
        await applyPlayback()
        await reportSpeaking()
        try? await call.channel.append(Self.interruptionNote, channel: .commentary, delegationID: nil)
    }

    private var remainingSilence: Duration {
        timing.silence - lastAnswerText.duration(to: .now)
    }

    private func silenceElapsed() async {
        // A later interruption has a wait of its own.
        guard remainingSilence <= .zero else {
            return
        }
        await endSilence()
    }

    private func endSilence() async {
        guard isSilenced else {
            return
        }
        isSilenced = false
        isAnswering = false
        silenceTask?.cancel()
        silenceTask = nil
        await applyPlayback()
        await reportSpeaking()
        // What arrived in the meantime can be heard now.
        await sendTexts()
    }

    // MARK: - Session

    /// Brings to the call what changed in the session.
    func readSession(in id: UUID) async {
        let session: LiveCallSessionReading
        do {
            session = try await Self.availableSession(services)
        } catch {
            if call?.id == id {
                await fail(error.message)
            }
            return
        }
        // The server may not have named its model yet.
        await announce(in: id)
        guard let call, call.id == id else {
            return
        }
        if call.reach == .starting {
            await becomeReady()
        } else {
            await sendTexts()
        }
        await share(session.screen, in: id)
        if self.call?.id == id {
            await pauseIfIdle()
        }
    }

    /// Shows a new image of the screen, and tells the model when the sharing
    /// starts and ends.
    private func share(_ screen: LiveCallScreen?, in id: UUID) async {
        guard let call, call.id == id else {
            return
        }
        if call.sendsVideo, call.screen != screen {
            self.call?.screen = screen
            do {
                try await services.media.show(screen?.jpeg)
            } catch where screen != nil {
                // An image that cannot be shown is skipped.
                return
            } catch {
                // The last image may still be on show: only the end of the call
                // is sure to remove it.
                await callDropped(id, reason: error.localizedDescription)
                return
            }
            guard self.call?.id == id else {
                return
            }
            self.call?.isScreenShown = screen != nil
        }
        await announceSharing(isShared: screen != nil, in: id)
    }

    private func announceSharing(isShared: Bool, in id: UUID) async {
        guard let call, call.id == id, call.isSharingAnnounced != isShared,
              call.isScreenShown || !call.sendsVideo || !isShared else {
            return
        }
        let note = switch (isShared, call.sendsVideo) {
        case (true, true): Self.sharingStartedNote
        case (true, false): Self.unseenSharingNote
        case (false, _): Self.sharingEndedNote
        }
        // A note that does not fit in the queue is sent at the next reading.
        guard (try? await call.channel.append(note, channel: .commentary, delegationID: nil)) != nil,
              self.call?.id == id else {
            return
        }
        self.call?.isSharingAnnounced = isShared
    }
}
