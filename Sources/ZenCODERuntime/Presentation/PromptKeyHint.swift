//
//  PromptKeyHint.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The key hint under the prompt line, as the terminal UI and the macOS app
//  show it: the keys that do something in the state the prompt is in. What
//  `Esc` does there differs per front end, so each passes its own behavior.
//

/// The keys the prompt line lists under the draft, only those that do
/// something in the current state: the keys of the completion menu while it is
/// on screen, otherwise `Enter`, the full-access and chat-reader shortcuts and
/// the meaning of `Esc`.
public struct PromptKeyHint: Equatable, Sendable {
    /// The whole hint, without its mode (``mode(isProcessing:)``).
    public let full: String
    /// The shorter form for when ``full`` does not fit, with `Esc` ahead of the
    /// shortcuts; `nil` when ``full`` is the only form.
    public let compact: String?

    /// The state of the prompt line the hint describes.
    ///
    /// - Parameters:
    ///   - isProcessing: A turn runs, so `Enter` queues the prompt and `Esc`
    ///     stops the turn; it wins over `isSpeaking`.
    ///   - isSpeaking: Live voice reads an answer aloud, so `Esc` stops the
    ///     reading.
    ///   - hasSuggestions: The completion menu is on screen; its keys are
    ///     listed in place of the others.
    ///   - stopsBeforeDismissing: With the menu on screen during a turn or a
    ///     reading, `Esc` stops it (the terminal) instead of dismissing the
    ///     menu (the app).
    ///   - clearsDraft: With nothing to stop and no menu, `Esc` clears the
    ///     draft and the hint lists it (the terminal); otherwise `Esc` does
    ///     nothing there and the hint omits it (the app).
    public init(
        isProcessing: Bool,
        isSpeaking: Bool,
        hasSuggestions: Bool,
        stopsBeforeDismissing: Bool,
        clearsDraft: Bool
    ) {
        let stop = isProcessing ? "Esc stop" : (isSpeaking ? "Esc stop reading" : nil)
        if hasSuggestions {
            full = "↑/↓ select · Tab complete · Enter choose · "
                + ((stopsBeforeDismissing ? stop : nil) ?? "Esc dismiss")
            compact = nil
            return
        }
        let enter = isProcessing ? "Enter queue" : "Enter send"
        let escape = stop ?? (clearsDraft ? "Esc clear" : nil)
        full = [enter, "Ctrl+G access", "Ctrl+Y chat", escape]
            .compactMap { $0 }
            .joined(separator: " · ")
        compact = escape.map {
            [enter, $0, "Ctrl+G access", "Ctrl+Y chat"].joined(separator: " · ")
        }
    }

    /// The name of the mode the prompt is in: `Next prompt` while a turn runs
    /// and the line is queued, `Prompt` otherwise (reading aloud included).
    public static func mode(isProcessing: Bool) -> String {
        isProcessing ? "Next prompt" : "Prompt"
    }
}
