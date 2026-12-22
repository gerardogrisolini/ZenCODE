//
//  TerminalChatTextFormatting+Dimming.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChatTextFormatting {
    static func dimmedANSISequence(
        _ sequence: String,
        gray: String,
        reset: String
    ) -> String {
        guard sequence.hasPrefix("\u{1B}["),
              sequence.hasSuffix("m") else {
            return sequence
        }

        let rawCodes = sequence
            .dropFirst(2)
            .dropLast()
            .split(separator: ";")
            .compactMap { Int(String($0)) }
        guard !rawCodes.isEmpty else {
            return gray
        }

        if rawCodes.contains(0) {
            return reset + gray
        }

        var preservedCodes: [Int] = []
        var mutedAccent: Int?
        var index = 0
        while index < rawCodes.count {
            let code = rawCodes[index]
            if code == 38,
               index + 2 < rawCodes.count,
               rawCodes[index + 1] == 5 {
                // Map renderer accent colors to a muted palette so headings,
                // inline code, and links stay distinguishable inside the dimmed
                // thinking stream instead of collapsing to flat gray.
                mutedAccent = mutedThoughtAccent(for: rawCodes[index + 2])
                index += 3
                continue
            }
            if code == 39 || (30...37).contains(code) || (90...97).contains(code) {
                index += 1
                continue
            }
            // Mute the foreground independently of the Markdown attributes,
            // including bold on strong spans.
            if [1, 2, 3, 4, 9].contains(code) {
                preservedCodes.append(code)
            }
            index += 1
        }

        if let mutedAccent {
            preservedCodes.append(contentsOf: [38, 5, mutedAccent])
        } else {
            preservedCodes.append(TerminalStyle.Thinking.bodyCode)
        }
        return TerminalStyle.sequence(codes: preservedCodes)
    }

    /// Returns a desaturated 256-color index for a renderer accent so that
    /// emphasis survives the thinking dim pass without overpowering the muted
    /// gray body text. Returns nil for colors that should fall back to gray.
    static func mutedThoughtAccent(for color: Int) -> Int? {
        TerminalStyle.Thinking.mutedAccent(for: color)
    }
}
