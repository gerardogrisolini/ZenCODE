//
//  TerminalSessionStoreTests+UserMessages.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  Persistence of the ids of the user messages ACP v2 prompts inserted
//  (`TerminalSavedSession.userMessages`).
//

import Foundation
@testable import ZenCODECore
import Testing
import ZenCODERuntime

extension TerminalSessionStoreTests {
    @Test
    func sessionWithoutUserMessageRecordsEncodesAsBeforeTheField() throws {
        let workingDirectory = temporaryDirectory().appendingPathComponent("Project")
        let session = sampleSession(name: "no records", workingDirectory: workingDirectory)

        for records: [TerminalSavedUserMessage]? in [nil, []] {
            let copy = session.replacingUserMessages(records)
            #expect(copy == session)
            #expect(try propertyList(of: copy)["userMessages"] == nil)
        }
        // A file written before the field existed has no key and still reads.
        let encoded = try PropertyListEncoder().encode(session)
        let decoded = try PropertyListDecoder().decode(TerminalSavedSession.self, from: encoded)
        #expect(decoded.userMessages == nil)
        #expect(decoded == session)
    }

    @Test
    func userMessageRecordsRoundTripWithoutChangingTheVersion() throws {
        let supportDirectory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: supportDirectory) }
        let records = [
            TerminalSavedUserMessage(position: 0, messageID: "message-1", idempotencyKey: "key-1"),
            TerminalSavedUserMessage(position: 3, messageID: "message-2"),
        ]
        let session = sampleSession(
            name: "records",
            workingDirectory: supportDirectory.appendingPathComponent("Project")
        ).replacingUserMessages(records)

        let encoded = try propertyList(of: session)
        let entries = try #require(encoded["userMessages"] as? [[String: Any]])
        let fileURL = try TerminalSessionStore.save(session, supportDirectoryURL: supportDirectory)
        let loaded = try TerminalSessionStore.load(from: fileURL)

        #expect(encoded["version"] as? Int == 5)
        #expect(entries.map { Set($0.keys) } == [
            ["position", "messageID", "idempotencyKey"],
            ["position", "messageID"],
        ])
        #expect(loaded.userMessages == records)
        #expect(loaded == session)
    }

    /// The records are not the conversation: a file whose records cannot be read
    /// is a session without them.
    @Test
    func unreadableUserMessageRecordsAreNone() throws {
        let supportDirectory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: supportDirectory) }
        let session = sampleSession(
            name: "unreadable",
            workingDirectory: supportDirectory.appendingPathComponent("Project")
        )
        let fileURL = try TerminalSessionStore.save(session, supportDirectoryURL: supportDirectory)
        for records: Any in [
            "text",
            [["position": 0]],
            [["position": 0, "messageID": "message-1"], ["position": "one", "messageID": "message-2"]],
        ] as [Any] {
            var file = try propertyList(of: session)
            file["userMessages"] = records
            try PropertyListSerialization.data(fromPropertyList: file, format: .binary, options: 0).write(to: fileURL)
            #expect(try TerminalSessionStore.load(from: fileURL) == session)
        }
    }

    private func propertyList(of session: TerminalSavedSession) throws -> [String: Any] {
        try #require(
            try PropertyListSerialization.propertyList(
                from: PropertyListEncoder().encode(session),
                format: nil
            ) as? [String: Any]
        )
    }
}

private extension TerminalSavedSession {
    func replacingUserMessages(_ userMessages: [TerminalSavedUserMessage]?) -> TerminalSavedSession {
        TerminalSavedSession(
            name: name,
            sessionID: sessionID,
            cacheKey: cacheKey,
            workingDirectoryPath: workingDirectoryPath,
            createdAt: createdAt,
            savedAt: savedAt,
            modelID: modelID,
            agentID: agentID,
            agentName: agentName,
            selectedTools: selectedTools,
            selectedSkillNames: selectedSkillNames,
            thinkingSelection: thinkingSelection,
            contextWindow: contextWindow,
            systemPrompt: systemPrompt,
            history: history,
            checkpointTree: checkpointTree,
            userMessages: userMessages
        )
    }
}
