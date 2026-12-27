//
//  ZenAppVoice+Live.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The voice of Live: how it takes the place of the windows' one and gives it
//  back, and how it moves with Live to another model.
//

import Foundation
import ZenCODECore

/// The voice of Live while the app keeps it stopped, about to start it.
struct ZenHeldVoice: Sendable {
    /// What shows meanwhile.
    let state: VoiceModeSessionState
    /// The `/voice` lines given meanwhile, which run once it started.
    var lines: [String] = []

    init(isPaused: Bool) {
        state = VoiceModeSessionState(isOn: true, isPaused: isPaused, isSpeaking: false, isStarting: !isPaused)
    }
}

extension ZenAppVoice {
    /// Live started: its voice runs even if the windows' one was off or paused,
    /// since who starts Live asks to talk.
    func liveDidStart(_ host: ZenWindowVoiceHost) async {
        wasPausedBeforeLive = session.state.isPaused && !session.state.isTextToSpeech
        await session.setHost(nil)
        switchSession(toLive: true)
        held = ZenHeldVoice(isPaused: false)
        await activate(host, followingModel: false)
        await session.handleCommand("\(ZenAppCommands.voice.command) on")
        held = nil
    }

    /// Live stops: live voice follows the model of the first of `fallbacks` as
    /// if Live had not run, so a `/voice off` from before still stands (the Core
    /// remembers it). Neither does it open the microphone against what the
    /// operator chose for Live: a voice paused, before Live or in it, comes back
    /// paused, and one off in Live is off there too or, when no live model is
    /// there, on the model of Live from then on. The local reading of a model
    /// that is not live does not start again.
    func liveWillEnd(_ host: ZenWindowVoiceHost, fallbacks: [ZenWindowVoiceHost]) async {
        guard activeHost === host else { return }
        let voice = held?.state ?? session.state
        held = nil
        await session.stop()
        let fallback = await firstOpen(of: fallbacks)
        // The Core remembers a voice switched off on the model of its host.
        let isLiveThere = await fallback?.voiceModeUsesRealtimeModel() == true
        let mutedHost = isLiveThere ? fallback ?? host : host
        // Nothing suspends from here until `fallback` has the voice, so no
        // state without a window shows.
        await session.setHost(nil)
        switchSession(toLive: false)
        if !voice.isOn {
            await activate(mutedHost, followingModel: false)
            await mutedHost.silently {
                await session.handleCommand("\(ZenAppCommands.voice.command) off")
            }
            await activate(fallback, followingModel: false)
        } else if let fallback, voice.isPaused || wasPausedBeforeLive {
            await fallback.silently {
                await activate(fallback)
            }
        } else {
            await activate(fallback)
        }
    }

    /// Live changes model, which creates its runtime session anew: a voice that
    /// runs stops first, or its end would show as a failure.
    func liveModelWillChange(_ host: ZenWindowVoiceHost) async {
        guard activeHost === host, session.state.isOn else { return }
        held = ZenHeldVoice(isPaused: session.state.isPaused)
        await session.stop()
    }

    /// The voice that stopped for the change starts again, on the model Live
    /// runs now; nothing when Live stopped meanwhile. One that was off follows
    /// the new model by itself (``ZenVoiceRequest/followModel(host:)``).
    func liveModelDidChange(_ host: ZenWindowVoiceHost) async {
        guard activeHost === host, let voice = held else { return }
        if voice.state.isPaused {
            await host.silently {
                await session.followSessionModel()
            }
        } else {
            await session.followSessionModel()
        }
        held = nil
        for line in voice.lines {
            await handle(.command(line, host: host))
        }
    }
}
