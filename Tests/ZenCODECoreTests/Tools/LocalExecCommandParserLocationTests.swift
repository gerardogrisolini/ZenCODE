//
//  LocalExecCommandParserLocationTests.swift
//  ZenCODE
//
//  The located parser variants: the positions of the executables a
//  `local.exec` consent covers, and the origins of the located segments,
//  words, and substitutions.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct LocalExecCommandParserLocationTests {
    private typealias Parser = LocalExecCommandParser

    /// The located executables as text: runs of contiguous positions.
    private func highlights(in command: String) -> [String] {
        let characters = Array(command)
        var groups: [String] = []
        var previous: Int?
        for position in Parser.executablePositions(in: command) {
            if let previous, position == previous + 1 {
                groups[groups.count - 1].append(characters[position])
            } else {
                groups.append(String(characters[position]))
            }
            previous = position
        }
        return groups
    }

    @Test
    func executablePositionsStopAtTheAnalysisLimits() {
        // Beyond the depth limit nothing is located.
        var nested = "rm -rf /tmp/x"
        for _ in 0..<12 {
            nested = "cat \"$(\(nested))\""
        }
        let nestedHighlights = highlights(in: nested)
        #expect(nestedHighlights == Array(repeating: "cat", count: Parser.maxCandidateDepth))

        // Only the substitutions the analysis inspects are located.
        let substitutions = (1...20).map { "$(tool\($0))" }.joined(separator: " ")
        #expect(highlights(in: "echo \(substitutions)")
            == (1...Parser.maxSubstitutionCount).map { "tool\($0)" })

        // Only the candidates the analysis inventories are located.
        let commands = (1...70).map { "tool\($0)" }.joined(separator: "; ")
        #expect(highlights(in: commands)
            == (1...Parser.maxCandidateCount).map { "tool\($0)" })
    }

    @Test
    func anUnresolvedSegmentLocatesNothing() {
        #expect(Parser.authorizationCandidates(in: "''").map(\.identity) == ["''"])
        #expect(Parser.executablePositions(in: "''").isEmpty)
    }

    @Test
    func aShellDashCPayloadAfterALongOptionPointsAtItsCharacters() {
        let command = "bash --norc -c 'rm -rf x'"
        let payload = Parser.locatedShellDashCPayload(for: command)
        let payloadOrigins: [Int?] = (16...23).map { $0 }
        #expect(payload?.text == "rm -rf x")
        #expect(payload?.origins == payloadOrigins)
        #expect(Parser.executablePositions(in: command) == [16, 17])

        // Through the segment origins, after a preceding command.
        let chained = "cd /x && sh --restricted -c 'rm x'"
        #expect(highlights(in: chained) == ["rm"])
        #expect(Parser.executablePositions(in: chained) == [29, 30])
    }
}
