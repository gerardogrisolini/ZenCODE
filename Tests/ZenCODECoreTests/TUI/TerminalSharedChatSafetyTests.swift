//
//  TerminalSharedChatSafetyTests.swift
//  ZenCODE
//

import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct TerminalSharedChatSafetyTests {
    @Test
    func sharedChatReaderSanitizesControlsBidiAndUnicodeSeparators() {
        let hostile = "text\u{001B}[31m\u{202E}\u{061C}\u{200D}\u{2028}row\u{2029}paragraph\u{0085}"
        let sanitized = TerminalChat.sharedChatTerminalSafeText(hostile)

        #expect(sanitized.contains("␛[31m"))
        #expect(sanitized.contains("<U+202E>"))
        #expect(sanitized.contains("<U+061C>"))
        #expect(sanitized.contains("<U+200D>"))
        #expect(sanitized.contains("<LS>"))
        #expect(sanitized.contains("<PS>"))
        #expect(sanitized.contains("<C1-85>"))
        #expect(!sanitized.unicodeScalars.contains { scalar in
            scalar.value == 0x1B
                || scalar.value == 0x2028
                || scalar.value == 0x2029
                || scalar.properties.isBidiControl
                || scalar.properties.isJoinControl
                || scalar.properties.generalCategory == .format
        })
    }

    @Test
    func reservedBroadcastHandlesAreNeverSuggestedAsDirectAgentMentions() async {
        let catalog = SharedChatMentionCatalog()
        let participants = [
            AgentSharedChat.Participant(id: "all-id", name: "all", kind: .agent),
            AgentSharedChat.Participant(id: "coord-id", name: "Coordinator", kind: .agent),
            AgentSharedChat.Participant(id: "inactive-id", name: "Inactive", kind: .agent, isActive: false),
        ]
        let handleMap = await catalog.handleMap(for: participants)
        let suggestions = TerminalChat.sharedChatMentionSuggestions(
            for: participants,
            handleMap: handleMap
        )
        let commands = suggestions.map(\.command)

        // Exactly the two reserved mentions (once each) plus the two colliding
        // agents under -2 handles; the inactive agent is not suggested at all.
        #expect(commands.count == 4)
        #expect(Array(commands.prefix(2)) == ["@coordinator ", "@all "])
        #expect(commands.contains("@all-2 "))
        #expect(commands.contains("@coordinator-2 "))
        #expect(commands.filter { $0 == "@all " }.count == 1)
        #expect(commands.filter { $0 == "@coordinator " }.count == 1)
        #expect(!commands.contains("@inactive "))
    }
}
