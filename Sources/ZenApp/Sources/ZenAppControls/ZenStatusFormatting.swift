//
//  ZenStatusFormatting.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The status-bar text of the app, formatted exactly like the terminal UI's
//  status bar: both compose their fragments with the shared `StatusLine`, and
//  the app only maps its state in, and its color roles to `ZenPalette` colors.
//

import Foundation
import ZenCODECore

/// One styled run of a status-bar fragment.
///
/// The terminal status bar mutes the `c:` / `p:` / `g:` / `d:` / `w:` labels,
/// colors the git counters, and draws the full-access dot red; every other
/// run keeps the bar's neutral foreground. The view maps each `Style` to a
/// `ZenPalette` color, and draws the voice indicator, an SF Symbol, in the
/// color of its style.
public typealias ZenStatusRun = StatusLineRun

/// One fragment of the status line, in the terminal UI's order.
public typealias ZenStatusFragment = StatusLineFragment

extension StatusLineVoiceIndicator {
    /// The SF Symbol.
    public var symbolName: String {
        switch self {
        case .listening: "mic.fill"
        case .paused: "mic.slash"
        case let .textToSpeech(paused): paused ? "speaker.slash" : "speaker.fill"
        case .readingAloud: "waveform"
        case .starting: "mic"
        }
    }

    /// The tooltip, also what VoiceOver reads.
    public var label: String {
        switch self {
        case .listening: "Voice mode: listening"
        case .paused: "Voice mode: paused"
        case let .textToSpeech(paused): paused ? "Text-to-speech: paused" : "Text-to-speech: on"
        case .readingAloud: "Voice mode: reading aloud"
        case .starting: "Voice mode: starting"
        }
    }
}

/// The formatting rules of the terminal UI's status bar, shared by
/// ``ZenStatusBar``. Every function returns the same text as its
/// `TerminalStatusBar` counterpart for the same input, except for the wider
/// ``separator``.
public enum ZenStatusFormatting {
    /// The separator between fragments: the terminal's with one more space on
    /// each side, since a space of the app's proportional font is narrow.
    public static let separator = " \(StatusLine.separator) "

    /// `text` with the terminal's separators inside it, such as the one between
    /// the model and the thinking level, as wide as ``separator``.
    static func spaced(_ text: String) -> String {
        text.replacingOccurrences(of: StatusLine.separator, with: separator)
    }

    // MARK: - Access mode

    /// What VoiceOver reads for the full-access dot.
    public static let fullAccessAccessibilityLabel = "Full access"

    // MARK: - Model

    /// The last path component of a model ID.
    public static func modelDisplayName(_ modelID: String) -> String {
        StatusLine.modelDisplayName(modelID)
    }

    // MARK: - Durations

    /// The whole seconds elapsed from `start` to `now`, truncated like the
    /// terminal's live timer (`Duration.components.seconds`).
    public static func elapsedSeconds(since start: Date, now: Date) -> Double {
        let interval = now.timeIntervalSince(start)
        guard interval.isFinite else {
            return 0
        }
        return interval.rounded(.towardZero)
    }

    // MARK: - Status line

    /// The fragments of the status line in the terminal UI's order
    /// (`StatusLine.fragments(for:)`): the full-access dot, the app's voice
    /// indicator, spinner, agent name and model, context window, elapsed time
    /// or last response duration, token counts, subscription usage, git
    /// summary.
    ///
    /// - Parameter now: The instant the live elapsed time is measured at.
    public static func fragments(
        for state: ZenStatusBarState,
        now: Date = Date()
    ) -> [ZenStatusFragment] {
        StatusLine.fragments(for: StatusLineState(
            localExecAccessMode: state.localExecAccessMode,
            voice: state.voice,
            isProcessing: state.isGenerating,
            elapsedSeconds: state.turnStartedAt.map { elapsedSeconds(since: $0, now: now) },
            modelID: state.modelID,
            thinking: state.thinking,
            agentName: state.agentName,
            metrics: state.metrics,
            contextWindow: state.contextWindow,
            subscriptionUsage: state.subscriptionUsage,
            gitStatus: state.gitStatus
        ))
    }
}
