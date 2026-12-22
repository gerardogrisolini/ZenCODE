//
//  DS4GeneratedOutputParser+DisplayHoldback.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension DS4GeneratedOutputParser {
    // MARK: - Display holdback

    /// Moves held bytes of one channel to the ordered runs, keeping (when
    /// asked) the longest suffix that may still become a DSML marker.
    mutating func release(thought isThought: Bool, keepingPossibleMarker: Bool) {
        let held = isThought ? heldThought : heldVisible
        let keep = keepingPossibleMarker && syntax.usesDSML ? Self.possibleMarkerSuffixLength(held) : 0
        let count = held.count - keep
        guard count > 0 else {
            return
        }
        if let last = runs.last, last.thought == isThought {
            runs[runs.count - 1].bytes.append(contentsOf: held.prefix(count))
        } else {
            runs.append(Run(thought: isThought, bytes: Array(held.prefix(count))))
        }
        if isThought {
            heldThought.removeFirst(count)
        } else {
            heldVisible.removeFirst(count)
        }
    }

    private static func possibleMarkerSuffixLength(_ bytes: [UInt8]) -> Int {
        DS4Bytes.longestSuffixStartingAny(bytes, markers: MarkerDetector.markers)
    }

    /// Turns the released runs into deltas. A trailing incomplete UTF-8 scalar
    /// is carried to the next drain of the same channel.
    mutating func drainDeltas(flushingIncompleteUTF8: Bool) -> [DS4ParsedOutputDelta] {
        var deltas: [DS4ParsedOutputDelta] = []
        var pendingRuns = runs
        runs.removeAll()
        if flushingIncompleteUTF8 {
            for (isThought, carry) in [(false, undecodedVisible), (true, undecodedThought)] where !carry.isEmpty {
                if let index = pendingRuns.firstIndex(where: { $0.thought == isThought }) {
                    pendingRuns[index].bytes.insert(contentsOf: carry, at: 0)
                } else {
                    pendingRuns.append(Run(thought: isThought, bytes: carry))
                }
            }
            undecodedVisible.removeAll()
            undecodedThought.removeAll()
        }
        for run in pendingRuns {
            let bytes = (run.thought ? undecodedThought : undecodedVisible) + run.bytes
            let length = flushingIncompleteUTF8 ? bytes.count : DS4Bytes.completeUTF8PrefixLength(bytes)
            let carry = Array(bytes[length...])
            if run.thought {
                undecodedThought = carry
            } else {
                undecodedVisible = carry
            }
            guard length > 0 else {
                continue
            }
            let text = DS4Bytes.string(bytes.prefix(length))
            if run.thought {
                reasoningText += text
                if case let .thought(previous) = deltas.last {
                    deltas[deltas.count - 1] = .thought(previous + text)
                } else {
                    deltas.append(.thought(text))
                }
            } else {
                visibleText += text
                if case let .visible(previous) = deltas.last {
                    deltas[deltas.count - 1] = .visible(previous + text)
                } else {
                    deltas.append(.visible(text))
                }
            }
        }
        return deltas
    }
}
