//
//  MemoryReembeddingProgressPrinter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/10/26.
//

import Foundation
import Synchronization
import ZenCODERuntime

/// Prints the progress of one graph on one line, rewritten in place with `\r`
/// (like `VoiceMessageFilesDownloadPrinter`). The Esc monitor's raw mode changes only
/// input flags, so output processing stays on: `\n` still ends the line and a
/// shorter rewrite is padded with spaces instead of escape sequences.
final class MemoryReembeddingProgressPrinter: Sendable {
    private struct State {
        var name: String?
        var progress = MemoryReembeddingProgress()
        var lineOpen = false
        var lastLength = 0
        var stopping = false
    }

    private let state = Mutex(State())
    private let showsStopHint: Bool

    init(showsStopHint: Bool) {
        self.showsStopHint = showsStopHint
    }

    /// Starts the line of the next graph; nothing is printed until it has
    /// something to embed.
    func begin(name: String) {
        state.withLock { state in
            state.name = name
            state.progress = MemoryReembeddingProgress()
            state.lineOpen = false
            state.lastLength = 0
        }
    }

    // Writes happen under the lock, so a rewrite from the Esc monitor and one
    // from the run can never land out of order.

    func report(_ progress: MemoryReembeddingProgress) {
        state.withLock { state in
            state.progress = progress
            guard progress.total > 0 else { return }
            AgentOutput.standardError.writeString(render(&state, final: false))
        }
    }

    /// Esc was pressed: the open line says the run is stopping.
    func markStopping() {
        state.withLock { state in
            state.stopping = true
            guard state.lineOpen else { return }
            AgentOutput.standardError.writeString(render(&state, final: false))
        }
    }

    /// Rewrites the open line without the hint and ends it.
    func finish() {
        state.withLock { state in
            guard state.lineOpen else { return }
            AgentOutput.standardError.writeString(render(&state, final: true) + "\n")
            state.lineOpen = false
            state.name = nil
        }
    }

    private func render(_ state: inout State, final: Bool) -> String {
        guard let name = state.name else { return "" }
        let hint: String?
        if final {
            hint = nil
        } else if state.stopping {
            hint = "stopping…"
        } else {
            hint = showsStopHint ? "Esc to stop" : nil
        }
        let line = ZenCODESetupRunner.memoryReembeddingProgressLine(
            name: name,
            progress: state.progress,
            hint: hint
        )
        let padding = String(repeating: " ", count: max(state.lastLength - line.count, 0))
        state.lastLength = line.count
        state.lineOpen = true
        return "\r" + line + padding
    }
}
