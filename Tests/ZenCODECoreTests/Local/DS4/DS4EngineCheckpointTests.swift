//
//  DS4EngineCheckpointTests.swift
//  ZenCODE
//
//  Explicit DS4 KV checkpoints at the client level (mock engine, no library,
//  no model): the checkpoint is written only by `saveEngineCheckpoint`,
//  restored only by `restoreEngineCheckpoint`, skips images and sessions
//  without live state, and the trailer makes the restored prompt render the
//  text that is in the KV.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// `.ds4kv` files (and their temporary files) below `directory`.
func ds4CheckpointFiles(in directory: URL) -> [String] {
    guard let enumerator = FileManager.default.enumerator(atPath: directory.path) else {
        return []
    }
    return enumerator.compactMap { $0 as? String }.filter { $0.contains(".ds4kv") }.sorted()
}

extension MockDS4Engine {
    var checkpointCalls: [Call] {
        calls.filter { call in
            switch call {
            case .saveCheckpoint, .loadCheckpoint: true
            default: false
            }
        }
    }

    /// The trailer stored in a checkpoint file written by the mock.
    static func checkpointTrailer(at url: URL) throws -> DS4CheckpointTrailer {
        let data = try Data(contentsOf: url)
        let trailer = Data(data.dropFirst(checkpointMagic.count))
        return try #require(DS4CheckpointTrailer.decode(trailer))
    }
}

// DS4 turns share the process support directory used for image staging.
@Suite("DS4 engine checkpoint", .serialized)
struct DS4EngineCheckpointTests {
    private static let level75 = DS4EngineABI.ThinkMode.levelBase + 75
    private static let rawAnswer = "Reasoning</think>Answer."

    private func checkpointURL(_ harness: DS4ClientHarness, _ name: String = "session") -> URL {
        harness.base.appendingPathComponent("\(name).ds4kv")
    }

    /// One turn with a memory block on a client with effort-level thinking.
    private func firstTurn(_ client: RemoteGenerationClient) async throws {
        _ = try await MemoryTurnContext.$currentTurnMemoryBlock.withValue("MEMORY BLOCK") {
            try await client.sendPrompt(sessionID: "session", prompt: "first", attachments: [], onEvent: { _ in })
        }
    }

    // MARK: - Save

    @Test
    func saveWritesTheLiveStateWithTheMessageKeysInTheTrailer() async throws {
        let harness = try DS4ClientHarness()
        harness.mock.enqueueGeneration(["Reasoning", "</think>", "Answer."])
        let client = try await harness.makeClient(thinkingSelection: nil)
        try await firstTurn(client)
        let url = checkpointURL(harness)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        let outcome = try await client.saveEngineCheckpoint(sessionID: "session", to: url)

        #expect(outcome == .saved)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(harness.mock.checkpointCalls == [.saveCheckpoint(sessionID: "session", url: url)])
        let trailer = try MockDS4Engine.checkpointTrailer(at: url)
        #expect(trailer.format == DS4CheckpointTrailer.formatName)
        #expect(trailer.version == 1)
        // System prompt (0) has no private keys; user (1) and assistant (2) do.
        #expect(trailer.messages.map(\.index) == [1, 2])
        #expect(trailer.messages.map(\.role) == ["user", "assistant"])
        #expect(trailer.messages[0].ds4.userContent == "first\n\nMEMORY BLOCK")
        #expect(trailer.messages[1].ds4.rawAssistant == Self.rawAnswer)
        // The exact ids the engine committed travel with the model that produced them.
        let generated = try #require(harness.engine.results.first).tokens
        #expect(!generated.isEmpty)
        #expect(trailer.messages[1].ds4.rawTokens == generated)
        #expect(trailer.messages[1].ds4.rawTokensModel == harness.engine.info.tokenIdentity)
        #expect(trailer.messages[0].ds4.rawTokens == nil)
        #expect(trailer.messages[1].ds4.thinkMode == Int(Self.level75))
        await client.shutdown()
    }

    // MARK: - Restore

    @Test
    func restoreRendersTheSavedPromptAndReusesTheSavedPrefix() async throws {
        let harness = try DS4ClientHarness()
        harness.mock.enqueueGeneration(["Reasoning", "</think>", "Answer."])
        harness.mock.enqueueGeneration(["Second answer."])
        let client = try await harness.makeClient(thinkingSelection: nil)
        try await firstTurn(client)
        let url = checkpointURL(harness)
        #expect(try await client.saveEngineCheckpoint(sessionID: "session", to: url) == .saved)
        let first = try #require(harness.engine.transcripts.first)
        let snapshot = try #require(await client.snapshotSession(id: "session"))
        // The private keys never reach the saved snapshot: only the trailer has them.
        #expect(snapshot.history.map(\.content) == ["first", "Answer."])
        await client.closeSession(id: "session")

        // A new process: only the snapshot history is available.
        let restored = try await harness.makeClient(
            sessionID: "session", history: snapshot.history, thinkingSelection: nil
        )
        let outcome = await restored.restoreEngineCheckpoint(sessionID: "session", from: url, onEvent: { _ in })
        #expect(outcome == .restored)
        #expect(harness.mock.checkpointCalls.last == .loadCheckpoint(sessionID: "session", url: url))
        _ = try await restored.sendPrompt(sessionID: "session", prompt: "second", attachments: [], onEvent: { _ in })

        let second = try #require(harness.engine.transcripts.last)
        // The turns already evaluated render byte for byte as before the save:
        // the frozen user content (memory block) and the exact token ids of the
        // assistant turn (the trailer carries them next to the KV).
        let generated = try #require(harness.engine.results.first).tokens
        #expect(!generated.isEmpty)
        #expect(Array(second.prefix(first.count)) == first)
        #expect(second.contains(.message(role: "user", content: "first\n\nMEMORY BLOCK")))
        #expect(second[first.count] == .tokens(generated))
        #expect(second[first.count + 1] == .endOfSequence)
        #expect(second[first.count + 2] == .message(role: "user", content: "second"))
        #expect(second.last == .assistantPrefix(mode: Self.level75))
        // The next sync reuses exactly the saved prefix, generated tokens included.
        let sync = try #require(harness.engine.syncs.last)
        #expect(sync.cached == MockDS4Engine.tokenCount(of: first) + generated.count)
        await restored.shutdown()
    }

    @Test
    func incompatibleCheckpointIsReportedAndTheSessionKeepsWorking() async throws {
        let harness = try DS4ClientHarness()
        harness.mock.enqueueGeneration(["Fine."])
        let client = try await harness.makeClient()
        let url = checkpointURL(harness)
        try Data("another model's cache".utf8).write(to: url)

        let outcome = await client.restoreEngineCheckpoint(sessionID: "session", from: url, onEvent: { _ in })

        #expect(outcome == .incompatible)
        let response = try await client.sendPrompt(sessionID: "session", prompt: "hi", attachments: [], onEvent: { _ in })
        #expect(response.text == "Fine.")
        #expect(harness.engine.syncs.first?.cached == 0)
        await client.shutdown()
    }
}

// MARK: - Trailer

@Suite("DS4 engine checkpoint trailer")
struct DS4EngineCheckpointTrailerTests {
    private func message(
        _ role: String,
        _ content: String,
        keys: [String: Any] = [:]
    ) -> [String: Any] {
        var message: [String: Any] = ["role": role, "content": content]
        for (key, value) in keys {
            message[key] = value
        }
        return message
    }

    private var sampleMessages: [[String: Any]] {
        [
            message("system", "System", keys: [DS4MessageKeys.systemReminder: true]),
            message("user", "first", keys: [DS4MessageKeys.userContent: "first\n\nMEMORY"]),
            message("assistant", "Answer", keys: [
                DS4MessageKeys.rawAssistant: "Think</think>Answer",
                DS4MessageKeys.thinkMode: 7,
                DS4MessageKeys.toolCallReplays: [["name": "fixture.echo", "arguments": #"{"text":"x"}"#]],
                DS4MessageKeys.toolObservation: "Tool error: nope"
            ]),
            message("user", "plain")
        ]
    }

    @Test
    func unknownFormatOrVersionIsIgnored() throws {
        var trailer = DS4CheckpointTrailer.capture(from: sampleMessages)
        trailer.version = 2
        #expect(DS4CheckpointTrailer.decode(try trailer.encoded()) == nil)
        trailer.version = 1
        trailer.format = "title"
        #expect(DS4CheckpointTrailer.decode(try trailer.encoded()) == nil)
        #expect(DS4CheckpointTrailer.decode(Data("not json".utf8)) == nil)
    }
}

// MARK: - Store

@Suite("DS4 engine checkpoint store")
struct DS4EngineCheckpointStoreTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-ds4-checkpoint-store-\(UUID().uuidString)", isDirectory: true)
    }

    private func session(name: String, workingDirectory: URL) -> TerminalSavedSession {
        let id = "session-\(name)"
        return TerminalSavedSession(
            name: name,
            sessionID: id,
            cacheKey: nil,
            workingDirectoryPath: workingDirectory.path,
            createdAt: Date(timeIntervalSince1970: 1),
            savedAt: Date(timeIntervalSince1970: 2),
            modelID: "deepseek-v4-flash",
            agentID: nil,
            agentName: nil,
            selectedTools: [],
            selectedSkillNames: [],
            thinkingSelection: nil,
            systemPrompt: "System",
            history: [],
            checkpointTree: SessionCheckpointTree.fromLinearHistory([], sessionID: id)
        )
    }

    @Test
    func deleteRemovesTheCheckpointTogetherWithTheSession() throws {
        let support = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let project = support.appendingPathComponent("Project", isDirectory: true)
        _ = try TerminalSessionStore.save(session(name: "work", workingDirectory: project), supportDirectoryURL: support)
        _ = try TerminalSessionStore.save(session(name: "keep", workingDirectory: project), supportDirectoryURL: support)
        let work = TerminalSessionStore.engineCheckpointURL(name: "work", workingDirectory: project, supportDirectoryURL: support)
        let keep = TerminalSessionStore.engineCheckpointURL(name: "keep", workingDirectory: project, supportDirectoryURL: support)
        try Data("kv".utf8).write(to: work)
        try Data("kv".utf8).write(to: keep)

        let deleted = try TerminalSessionStore.delete(name: "work", workingDirectory: project, supportDirectoryURL: support)

        #expect(deleted)
        #expect(!FileManager.default.fileExists(atPath: work.path))
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }
}
