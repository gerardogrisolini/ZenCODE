//
//  TerminalSynchronizedOutput.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ZenCODERuntime

/// Presents each physical TUI write as one atomic frame through Synchronized
/// Output (DECSET 2026): the terminal buffers everything between the begin and
/// end markers and paints it at once, so a redraw of the reserved queue or of
/// transcript text cannot tear or flicker. Terminals without the mode ignore
/// both markers.
///
/// Overlay writes keep their exact bytes, and `TerminalPrimaryScreen` itself
/// never emits the markers, which keeps its output characterization byte-stable.
enum TerminalSynchronizedOutput {
    static let begin = "\u{1B}[?2026h"
    static let end = "\u{1B}[?2026l"

    /// `text` enclosed in a single begin/end pair, to be written in one call.
    static func frame(_ text: String) -> String {
        begin + text + end
    }

    /// Writes `text` through the process-wide output serialization.
    ///
    /// The frame goes to `output` as a single write, and a terminating signal
    /// arriving meanwhile resets the mode. An empty `text` writes nothing,
    /// markers included.
    static func write(_ text: String, output: FileHandle?) {
        guard let output, !text.isEmpty else { return }
        TerminalSignalRestoration.shared.withSynchronizedFrame {
            TerminalOutputSynchronization.writeOverlay(frame(text), to: output)
        }
    }
}
