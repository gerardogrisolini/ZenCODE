//
//  LocalExecCommandParser+CaseSegments.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension LocalExecCommandParser {
    static func segmentContainsCaseHeader(_ segment: String) -> Bool {
        // An unquoted word keeps every character, so it is a substring of
        // the segment: without `case` in the text there is no `case` word.
        guard segment.contains("case") else { return false }
        let words = shellWords(in: segment)
        guard let caseIndex = words.firstIndex(where: {
            !$0.wasQuoted && $0.value == "case"
        }),
        words[..<caseIndex].allSatisfy({
            !$0.wasQuoted && isControlFlowKeyword($0.value)
        }),
        words[(caseIndex + 1)...].contains(where: {
            !$0.wasQuoted && $0.value == "in"
        }) else {
            return false
        }
        return true
    }

    static func segmentContainsCaseTerminator(_ segment: String) -> Bool {
        // Same prefilter as `segmentContainsCaseHeader(_:)`.
        guard segment.contains("esac") else { return false }
        let words = shellWords(in: segment)
        guard let esacIndex = words.firstIndex(where: {
            !$0.wasQuoted && $0.value == "esac"
        }) else {
            return false
        }
        return words[..<esacIndex].allSatisfy {
            !$0.wasQuoted && caseTerminatorPrefixKeywords.contains($0.value)
        }
    }

    static let caseTerminatorPrefixKeywords: Set<String> = [
        "if", "then", "else", "elif", "while", "until", "do", "!", "{", "}"
    ]
}
