//
//  TerminalANSIText+EscapeSequences.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/05/26.
//

import Foundation

extension TerminalANSIText {
    /// Returns the index just past the end of the escape sequence that starts
    /// at `start`. Handles CSI (`ESC [ … letter`) and OSC (`ESC ] … BEL`/`ESC \`)
    /// sequences; falls back to consuming the single ESC for anything else.
    static func endOfEscapeSequence(
        in scalars: [Unicode.Scalar],
        from start: Int
    ) -> Int {
        guard start + 1 < scalars.count else {
            return start + 1
        }
        let marker = scalars[start + 1]
        if marker == "[" {
            var index = start + 2
            while index < scalars.count {
                let scalar = scalars[index]
                if (scalar.value >= 0x40 && scalar.value <= 0x7E) {
                    return index + 1
                }
                index += 1
            }
            return index
        }
        if marker == "]" {
            var index = start + 2
            while index < scalars.count {
                let scalar = scalars[index]
                if scalar == "\u{07}" {
                    return index + 1
                }
                if scalar == "\u{1B}",
                   index + 1 < scalars.count,
                   scalars[index + 1] == "\\" {
                    return index + 2
                }
                index += 1
            }
            return index
        }
        return start + 2
    }
}
