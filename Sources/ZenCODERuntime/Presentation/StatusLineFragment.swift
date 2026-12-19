//
//  StatusLineFragment.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The semantic pieces of the status line that the terminal UI and the macOS
//  app show under the composer: styled runs of text, grouped in fragments.
//  Each front-end maps the color roles to its own palette.
//

/// One styled run of a status-line fragment.
///
/// The status line mutes the `c:` / `p:` / `g:` / `d:` / `w:` labels, colors
/// the git counters, and draws the full-access dot red; every other run keeps
/// the line's neutral foreground. The terminal maps each ``Style`` to an ANSI
/// color, the app to its palette.
public struct StatusLineRun: Equatable, Sendable {
    /// The color role of a run.
    public enum Style: Equatable, Sendable {
        /// The line's neutral foreground.
        case plain
        /// A muted label.
        case label
        /// The changed-file count.
        case fileCount
        /// The added-line count.
        case fileAddition
        /// The deleted-line count.
        case fileDeletion
        /// The full-access dot.
        case fullAccess
        /// The voice indicator while voice mode listens or reads aloud.
        case voiceActive
        /// The voice indicator while voice mode is paused or starting.
        case voicePaused
    }

    public let text: String
    public let style: Style

    package init(_ text: String, style: Style = .plain) {
        self.text = text
        self.style = style
    }
}

/// What the voice fragment shows: the state of voice mode, which the terminal
/// draws as a glyph and the app as an SF Symbol.
public enum StatusLineVoiceIndicator: Equatable, Sendable {
    /// Voice mode is on and listens.
    case listening
    /// Voice mode is on but neither listens nor plays an answer.
    case paused
    /// Local speech is enabled but not currently playing an answer.
    case textToSpeech(paused: Bool)
    /// Voice mode plays a spoken answer.
    case readingAloud
    /// Voice mode is on but does not hear the microphone yet: its live
    /// controller is still starting.
    case starting

    /// The indicator of `state`; `nil` while voice mode is off. Reading
    /// aloud wins over the other states, the pause over the start.
    init?(_ state: VoiceModeSessionState) {
        guard state.isOn else { return nil }
        if state.isSpeaking {
            self = .readingAloud
        } else if state.isTextToSpeech {
            self = .textToSpeech(paused: state.isPaused)
        } else if state.isPaused {
            self = .paused
        } else if state.isStarting {
            self = .starting
        } else {
            self = .listening
        }
    }

    /// The color role of the indicator: the active status while voice mode
    /// works, the inactive one while it is paused or starting.
    public var style: StatusLineRun.Style {
        switch self {
        case let .textToSpeech(paused): paused ? .voicePaused : .voiceActive
        case .listening, .readingAloud: .voiceActive
        case .paused, .starting: .voicePaused
        }
    }
}

/// One fragment of the status line.
public struct StatusLineFragment: Equatable, Sendable, Identifiable {
    /// What the fragment shows; also its identity, since each kind appears at
    /// most once.
    public enum Kind: Hashable, Sendable {
        /// The dot shown in full access.
        case accessMode
        /// The state of voice mode (``StatusLineVoiceIndicator``).
        case voice
        /// The activity spinner shown while a prompt is generating.
        case activity
        /// The selected agent's name, right before the model.
        case agent
        /// Model display name and thinking selection.
        case model
        /// Context window `used/max`.
        case contextWindow
        /// Live elapsed time, or the duration of the last response.
        case duration
        /// Cached / prompt / generated token counts.
        case tokenCounts
        /// Prefill and generation throughput.
        case throughput
        /// Subscription usage percentages.
        case subscriptionUsage
        /// Git working-tree summary.
        case gitStatus
    }

    public let kind: Kind
    /// The styled text; empty for ``Kind/activity``, which each front-end
    /// draws as its own spinner, and for ``Kind/voice``, which it draws from
    /// ``voiceIndicator``.
    public let runs: [StatusLineRun]
    /// Fill fraction (0...1) of the context window, for a front-end that
    /// draws a gauge; `nil` when the window size is unknown or for other
    /// kinds.
    public let gaugeFraction: Double?
    /// What the voice fragment shows; `nil` for other kinds.
    public let voiceIndicator: StatusLineVoiceIndicator?

    public var id: Kind { kind }

    init(
        kind: Kind,
        runs: [StatusLineRun],
        gaugeFraction: Double? = nil,
        voiceIndicator: StatusLineVoiceIndicator? = nil
    ) {
        self.kind = kind
        self.runs = runs
        self.gaugeFraction = gaugeFraction
        self.voiceIndicator = voiceIndicator
    }
}
