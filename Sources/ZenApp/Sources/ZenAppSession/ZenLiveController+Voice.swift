//
//  ZenLiveController+Voice.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  What the interface shows of Live's voice.
//

import Foundation
import ZenCODECore

extension ZenLiveController {
    /// What the Live row shows.
    public enum VoiceStatus: Equatable, Sendable {
        /// Live is off.
        case off
        case starting
        case listening
        case paused
        case speaking
        /// Live runs with its voice off, after `/voice off` or a failure.
        case muted
    }

    /// Live's ``state`` and, while the app's voice follows Live, that voice.
    public var voiceStatus: VoiceStatus {
        switch state {
        case .off, .stopping: return .off
        case .starting: return .starting
        case .running: break
        }
        guard let runtime, let session, runtime.activeVoiceWindowID == session.id else { return .starting }
        let voice = runtime.voiceState
        guard voice.isOn else { return .muted }
        if voice.isPaused { return .paused }
        if voice.isSpeaking { return .speaking }
        return voice.isStarting ? .starting : .listening
    }
}
