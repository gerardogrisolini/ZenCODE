//
//  TurnFileChangeTracker+FallbackDiff.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension TurnFileChangeTracker {
    func fallbackDiffStats(
        before: Data?,
        after: Data?,
        status: TurnFileChangeSummary.Entry.Status
    ) -> DiffStats? {
        let beforeData = before ?? Data()
        let afterData = after ?? Data()
        if beforeData == afterData {
            return nil
        }

        if containsLikelyBinaryData(beforeData) || containsLikelyBinaryData(afterData) {
            return DiffStats(additions: 0, deletions: 0, isBinary: true)
        }

        let beforeLines = lineFragments(from: beforeData)
        let afterLines = lineFragments(from: afterData)

        switch status {
        case .added:
            return DiffStats(additions: afterLines.count, deletions: 0, isBinary: false)
        case .deleted:
            return DiffStats(additions: 0, deletions: beforeLines.count, isBinary: false)
        case .modified:
            let difference = afterLines.difference(from: beforeLines)
            var additions = 0
            var deletions = 0

            for change in difference {
                switch change {
                case .insert:
                    additions += 1
                case .remove:
                    deletions += 1
                }
            }

            return DiffStats(additions: additions, deletions: deletions, isBinary: false)
        }
    }

    func containsLikelyBinaryData(_ data: Data) -> Bool {
        data.contains(0)
    }

    func lineFragments(from data: Data) -> [String] {
        guard !data.isEmpty else {
            return []
        }

        let text = String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else {
            return []
        }

        let nsText = text as NSString
        var lines: [String] = []
        nsText.enumerateSubstrings(
            in: NSRange(location: 0, length: nsText.length),
            options: [.byLines, .substringNotRequired]
        ) { _, range, _, _ in
            lines.append(nsText.substring(with: range))
        }
        return lines
    }
}
