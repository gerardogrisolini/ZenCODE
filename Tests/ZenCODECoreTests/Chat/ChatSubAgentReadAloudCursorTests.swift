//
//  ChatSubAgentReadAloudCursorTests.swift
//  ZenCODECoreTests
//
//  What a sub-agent detail reads aloud: the assistant blocks each read of the
//  agent's transcript adds, after a silent baseline, once and in order.
//

import Testing
@testable import ZenCODERuntime

@Suite
struct ChatSubAgentReadAloudCursorTests {
    private static func transcript(
        _ kinds: [ChatTurnEntry.Kind],
        agentID: String = "agent-1",
        toolDurations: [String: Duration] = [:]
    ) -> ChatSubAgentTranscript {
        ChatSubAgentTranscript(agentID: agentID, kinds: kinds, toolDurations: toolDurations)
    }

    private static func call(_ id: String, title: String? = nil) -> DirectAgentToolCall {
        DirectAgentToolCall(
            id: id,
            name: "local.read",
            argumentsObject: ["path": "Package.swift"],
            argumentsJSON: "",
            descriptorTitle: title
        )
    }

    private static let prompt = ChatTurnEntry.Kind.userPrompt(
        text: "Controlla il progetto",
        attachments: [],
        origin: .unknown
    )

    @Test("The first read is a silent baseline; later reads return only the new blocks, in order and once")
    func baselineAndNewBlocks() {
        var cursor = ChatSubAgentReadAloudCursor()
        let before: [ChatTurnEntry.Kind] = [Self.prompt, .thought("Penso"), .assistantText("Già scritto.")]
        #expect(cursor.newAssistantTexts(in: Self.transcript(before)).isEmpty)

        let call = Self.call("call-1")
        let after = before + [
            .toolCallStarted(call),
            .toolCallCompleted(call, result: DirectAgentToolResult(output: "contenuto del file", summary: "letto")),
            .thought("Ragionamento privato"),
            .assistantText("Controllo i file."),
            .assistantText(" \n"),
            .userPrompt(text: "Continua", attachments: [], origin: .unknown),
            .assistantText("Fatto."),
        ]
        #expect(cursor.newAssistantTexts(in: Self.transcript(after)) == ["Controllo i file.", "Fatto."])
        #expect(cursor.newAssistantTexts(in: Self.transcript(after)).isEmpty)
    }

    @Test("Equal texts at another position are read; tool details, durations and IDs repeat nothing")
    func equalTextsAndToolUpdates() {
        var cursor = ChatSubAgentReadAloudCursor()
        let first = Self.call("restored-tool-1-0")
        #expect(cursor.newAssistantTexts(in: Self.transcript([
            Self.prompt, .assistantText("Fatto."), .toolCallStarted(first),
        ])).isEmpty)

        // The same call, rebuilt with another ID and presented by its descriptor.
        let presented = Self.call("restored-tool-4-0", title: "Read file")
        let completed: [ChatTurnEntry.Kind] = [
            Self.prompt, .assistantText("Fatto."), .toolCallStarted(presented),
            .toolCallCompleted(presented, result: DirectAgentToolResult(output: "", summary: "")),
        ]
        #expect(cursor.newAssistantTexts(in: Self.transcript(
            completed, toolDurations: ["restored-tool-4-0": .milliseconds(120)]
        )).isEmpty)
        #expect(cursor.newAssistantTexts(in: Self.transcript(completed + [.assistantText("Fatto.")])) == ["Fatto."])
    }

    @Test("A compaction or another agent is a new baseline; an empty baseline reads what follows")
    func discontinuities() {
        var cursor = ChatSubAgentReadAloudCursor()
        _ = cursor.newAssistantTexts(in: Self.transcript([.assistantText("Uno"), .assistantText("Due")]))
        // The oldest messages are gone: the read is a new baseline, so nothing
        // is read again, not even its new block.
        #expect(cursor.newAssistantTexts(in: Self.transcript([.assistantText("Due"), .assistantText("Tre")])).isEmpty)
        #expect(cursor.newAssistantTexts(in: Self.transcript([
            .assistantText("Due"), .assistantText("Tre"), .assistantText("Quattro"),
        ])) == ["Quattro"])
        #expect(cursor.newAssistantTexts(in: Self.transcript([.assistantText("Altro")], agentID: "agent-2")).isEmpty)

        var empty = ChatSubAgentReadAloudCursor()
        #expect(empty.newAssistantTexts(in: Self.transcript([])).isEmpty)
        #expect(empty.newAssistantTexts(in: Self.transcript([Self.prompt, .assistantText("Ciao")])) == ["Ciao"])
    }
}
