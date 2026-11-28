//
//  ACPSessionReplayToolsAndImagesTests.swift
//  ZenCODE
//
//  The history replay of `session/load` (`ACPHistoryReplay`) presents the
//  tool calls of the history with their results and the images of its
//  prompts: every result completes the call it belongs to, the updates keep
//  the order of the history, the ids are the same at every replay, and an
//  image is replayed only from the bytes the history holds, never from a
//  file. `session/resume` replays nothing.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

struct ACPSessionReplayToolsAndImagesTests {
    static let sessionID = "acp-replay-tools-and-images"
    static let workingDirectory = URL(fileURLWithPath: "/acp-replay/workspace", isDirectory: true)
    /// The bytes of a PNG file's signature: an image as far as the replay is
    /// concerned, which never decodes it.
    static let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    // MARK: - Tool calls and their results

    /// A replayed call is the `tool_call` a live turn writes for it, and its
    /// result the completing `tool_call_update`: same id, title, content,
    /// `rawInput`, and locations; a result the history flags as an error
    /// fails the call.
    @Test
    func aReplayedCallAndItsResultAreTheUpdatesOfALiveTurn() throws {
        let history = [
            AgentRuntimeMessage(role: .user, content: "Check the tree"),
            AgentRuntimeMessage(
                role: .assistant,
                content: "",
                toolCalls: [
                    AgentRuntimeToolCall(id: "call-7", name: "local.exec", argumentsJSON: #"{"command":"git status"}"#),
                    AgentRuntimeToolCall(id: "call-8", name: "local.read", argumentsJSON: #"{"path":"Sources/App.swift"}"#),
                ]
            ),
            AgentRuntimeMessage(role: .tool, content: "clean\nnothing to commit", toolCallID: "call-7", toolName: "local.exec"),
            AgentRuntimeMessage(
                role: .tool,
                content: "No such file",
                toolCallID: "call-8",
                toolName: "local.read",
                toolResultIsError: true
            ),
        ]
        let exec = DirectAgentToolCall(
            id: "call-7",
            name: "local.exec",
            argumentsObject: ["command": "git status"],
            argumentsJSON: #"{"command":"git status"}"#
        )
        let read = DirectAgentToolCall(
            id: "call-8",
            name: "local.read",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#
        )

        let updates = Self.updates(of: history)

        #expect(updates.count == 5)
        #expect(Array(updates.dropFirst()) == [
            ZenCODEACPBridge.toolCallCreateJSONUpdate(for: exec, workingDirectory: Self.workingDirectory),
            ZenCODEACPBridge.toolCallCreateJSONUpdate(for: read, workingDirectory: Self.workingDirectory),
            ZenCODEACPBridge.toolCallCompletionJSONUpdate(
                for: exec,
                result: DirectAgentToolResult(output: "clean\nnothing to commit", summary: "clean"),
                workingDirectory: Self.workingDirectory
            ),
            ZenCODEACPBridge.toolCallCompletionJSONUpdate(
                for: read,
                result: DirectAgentToolResult(output: "No such file", summary: "No such file", status: .failed),
                workingDirectory: Self.workingDirectory
            ),
        ])
        #expect(Self.field("status", of: updates[3]) == "completed")
        #expect(Self.field("status", of: updates[4]) == "failed")
        // The location is absolute, resolved against the session's workspace.
        #expect(updates[2].objectValue?["locations"] == .array([
            .object(["path": .string("/acp-replay/workspace/Sources/App.swift")]),
        ]))
    }

    /// Each result completes the call the rebuild pairs it with: by id,
    /// whatever the order the results arrive in, and also when it arrives in
    /// a later turn for a call still open; a result without an id completes
    /// the oldest open call of its tool in its turn.
    @Test
    func eachResultCompletesTheCallItBelongsTo() {
        let history = [
            AgentRuntimeMessage(role: .user, content: "Two things"),
            AgentRuntimeMessage(
                role: .assistant,
                content: "",
                toolCalls: [
                    AgentRuntimeToolCall(id: "a", name: "local.read", argumentsJSON: #"{"path":"A"}"#),
                    AgentRuntimeToolCall(id: "b", name: "local.read", argumentsJSON: #"{"path":"B"}"#),
                    AgentRuntimeToolCall(id: nil, name: "local.ls", argumentsJSON: "{}"),
                ]
            ),
            AgentRuntimeMessage(role: .tool, content: "output of b", toolCallID: "b", toolName: "local.read"),
            AgentRuntimeMessage(role: .tool, content: "listing", toolName: "local.ls"),
            AgentRuntimeMessage(role: .user, content: "And a?"),
            AgentRuntimeMessage(role: .tool, content: "output of a", toolCallID: "a", toolName: "local.read"),
        ]

        let calls = Self.updates(of: history).compactMap(Self.toolUpdate)

        #expect(calls == [
            .init(kind: "tool_call", id: "a", output: nil),
            .init(kind: "tool_call", id: "b", output: nil),
            .init(kind: "tool_call", id: "restored-tool-1-2", output: nil),
            .init(kind: "tool_call_update", id: "b", output: "output of b"),
            .init(kind: "tool_call_update", id: "restored-tool-1-2", output: "listing"),
            .init(kind: "tool_call_update", id: "a", output: "output of a"),
        ])
        // The late result of `a` follows the prompt of the turn it came in:
        // the last `user_message_chunk` is the second prompt, before it.
        let kinds = Self.updates(of: history).map { Self.field("sessionUpdate", of: $0) }
        #expect(kinds.firstIndex(of: "user_message_chunk") == 0)
        #expect(kinds.lastIndex(of: "user_message_chunk") == 6)
        #expect(kinds.last == "tool_call_update")
    }

    /// A call that reuses the id of an earlier call of the history (a
    /// provider that numbers its calls per turn) is a call of its own: the
    /// first keeps the id, the later one gets one derived from its position,
    /// which its result has too, and the same ids at every replay.
    @Test
    func aCallReusingTheIDOfAnEarlierOneIsReplayedAsACallOfItsOwn() {
        let history = [
            AgentRuntimeMessage(role: .user, content: "First"),
            AgentRuntimeMessage(
                role: .assistant,
                content: "",
                toolCalls: [AgentRuntimeToolCall(id: "call_0", name: "local.read", argumentsJSON: #"{"path":"A"}"#)]
            ),
            AgentRuntimeMessage(role: .tool, content: "A", toolCallID: "call_0", toolName: "local.read"),
            AgentRuntimeMessage(role: .user, content: "Second"),
            AgentRuntimeMessage(
                role: .assistant,
                content: "",
                toolCalls: [AgentRuntimeToolCall(id: "call_0", name: "local.exec", argumentsJSON: #"{"command":"ls"}"#)]
            ),
            AgentRuntimeMessage(role: .tool, content: "B", toolCallID: "call_0", toolName: "local.exec"),
        ]

        let updates = Self.updates(of: history)
        let calls = updates.compactMap(Self.toolUpdate)

        #expect(calls == [
            .init(kind: "tool_call", id: "call_0", output: nil),
            .init(kind: "tool_call_update", id: "call_0", output: "A"),
            .init(kind: "tool_call", id: "call_0#replay-4", output: nil),
            .init(kind: "tool_call_update", id: "call_0#replay-4", output: "B"),
        ])
        let second = updates.filter { Self.field("toolCallId", of: $0) == "call_0#replay-4" }
        #expect(second.first.flatMap { Self.field("name", of: $0) } == "local.exec")
        #expect(Self.updates(of: history) == updates)
    }

    /// A call the history never completed (a turn that ended before its
    /// result) stays as its `tool_call` announced it.
    @Test
    func aCallWithoutAResultIsReplayedAsItWasAnnounced() {
        let history = [
            AgentRuntimeMessage(role: .user, content: "Build"),
            AgentRuntimeMessage(
                role: .assistant,
                content: "Building.",
                toolCalls: [AgentRuntimeToolCall(id: "call-9", name: "local.exec", argumentsJSON: #"{"command":"swift build"}"#)]
            ),
        ]

        let calls = Self.updates(of: history).compactMap(Self.toolUpdate)

        #expect(calls == [.init(kind: "tool_call", id: "call-9", output: nil)])
        #expect(Self.updates(of: history).last.flatMap { Self.field("status", of: $0) } == "pending")
    }

    // MARK: - Order

    /// The updates follow the history: the prompt's text, then its images,
    /// then the block's thought and text, the calls it started, their
    /// results, and the answer after them.
    @Test
    func theUpdatesFollowTheOrderOfTheHistory() {
        let history = [
            AgentRuntimeMessage(
                role: .user,
                content: "What changed here?",
                attachments: [
                    AgentRuntimeAttachment(kind: .image, data: Self.pngBytes, contentType: "image/png", originalFilename: "one.png"),
                    AgentRuntimeAttachment(kind: .image, data: Data([0x01]), contentType: "image/png", originalFilename: "two.png"),
                ]
            ),
            AgentRuntimeMessage(
                role: .assistant,
                content: "Let me look.",
                reasoningContent: "Two screenshots.",
                toolCalls: [AgentRuntimeToolCall(id: "call-1", name: "local.read", argumentsJSON: #"{"path":"A"}"#)]
            ),
            AgentRuntimeMessage(role: .tool, content: "a", toolCallID: "call-1", toolName: "local.read"),
            AgentRuntimeMessage(role: .assistant, content: "The header moved."),
        ]

        let updates = Self.updates(of: history)

        #expect(updates.map { Self.field("sessionUpdate", of: $0) } == [
            "user_message_chunk", "user_message_chunk", "user_message_chunk",
            "agent_thought_chunk", "agent_message_chunk",
            "tool_call", "tool_call_update",
            "agent_message_chunk",
        ])
        #expect(updates.map { Self.contentType(of: $0) } == [
            "text", "image", "image", "text", "text", nil, nil, "text",
        ])
        // The text and the images of the prompt are one message.
        let promptID = "\(Self.sessionID)#replay-0"
        #expect(updates.prefix(3).allSatisfy { Self.field("messageId", of: $0) == promptID })
        #expect(updates.prefix(3).map { Self.content(of: $0)?["data"] } == [
            nil,
            .string(Self.pngBytes.base64EncodedString()),
            .string(Data([0x01]).base64EncodedString()),
        ])
        #expect(Self.field("messageId", of: updates[3]) == "\(Self.sessionID)#replay-1")
        #expect(Self.field("messageId", of: updates[4]) == "\(Self.sessionID)#replay-2")
        #expect(Self.field("messageId", of: updates[7]) == "\(Self.sessionID)#replay-5")
    }

    /// The session context leading a history, the system messages, and the
    /// text a turn appended to its prompt are not the conversation: none is
    /// replayed, and the positions (the ids) count the conversation alone.
    @Test
    func theSessionContextAndTheSystemMessagesAreNotReplayed() throws {
        let history = [
            try #require(AgentRuntimeDynamicContext.message(for: "Project rules")),
            AgentRuntimeMessage(role: .system, content: "[Earlier detailed transcript omitted.]"),
            AgentRuntimeMessage(role: .user, content: "Hi", turnAddition: "Recalled memory"),
            AgentRuntimeMessage(role: .assistant, content: "Hello"),
        ]

        let updates = Self.updates(of: history)

        #expect(updates.map { Self.content(of: $0)?["text"] } == [.string("Hi"), .string("Hello")])
        #expect(updates.map { Self.field("messageId", of: $0) } == [
            "\(Self.sessionID)#replay-0",
            "\(Self.sessionID)#replay-1",
        ])
    }

    // MARK: - Images

    /// Only the images whose bytes the history holds are replayed, in order,
    /// with the MIME type the model received them with. An attachment that
    /// names a file and holds no bytes is not read and not replayed, even when
    /// the file exists and is readable; neither is a placeholder without
    /// bytes, a video, an empty image, or bytes typed as something else.
    @Test
    func onlyTheImagesTheHistoryHoldsAreReplayed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-replay-images-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let onDisk = directory.appendingPathComponent("on-disk.png")
        try Self.pngBytes.write(to: onDisk)
        let jpeg = Data([0xFF, 0xD8, 0xFF])
        let history = [
            AgentRuntimeMessage(
                role: .user,
                content: "Compare",
                attachments: [
                    AgentRuntimeAttachment(kind: .image, data: Self.pngBytes, contentType: "image/png", originalFilename: "kept.png"),
                    AgentRuntimeAttachment(kind: .image, fileURL: onDisk, contentType: "image/png", originalFilename: "on-disk.png"),
                    // What a provider history rebuilds for an image it has no bytes of.
                    AgentRuntimeAttachment(kind: .image, originalFilename: "image-3"),
                    AgentRuntimeAttachment(kind: .video, data: Self.pngBytes, contentType: "video/mp4", originalFilename: "clip.mp4"),
                    AgentRuntimeAttachment(kind: .image, data: Data(), contentType: "image/png", originalFilename: "empty.png"),
                    AgentRuntimeAttachment(kind: .image, data: Self.pngBytes, contentType: "text/plain", originalFilename: "notes.txt"),
                    // A type identifier, as a file the terminal attached has.
                    AgentRuntimeAttachment(kind: .image, data: jpeg, contentType: "public.jpeg", originalFilename: "photo.jpg"),
                ]
            ),
        ]

        let entries = ACPHistoryReplay.entries(history: history, sessionID: Self.sessionID, displayTexts: [:])

        let promptID = "\(Self.sessionID)#replay-0"
        #expect(entries == [
            .userText("Compare", messageID: promptID),
            .userImage(.init(data: Self.pngBytes, mimeType: "image/png"), messageID: promptID),
            .userImage(.init(data: jpeg, mimeType: "image/jpeg"), messageID: promptID),
        ])
        #expect(ACPHistoryReplay.update(for: entries[2], workingDirectory: Self.workingDirectory) == .object([
            "sessionUpdate": .string("user_message_chunk"),
            "content": .object([
                "type": .string("image"),
                "mimeType": .string("image/jpeg"),
                "data": .string(jpeg.base64EncodedString()),
            ]),
            "messageId": .string(promptID),
        ]))
    }

    /// A blank prompt with images keeps the text it always replayed with,
    /// followed by the images; one without any replayable image keeps the
    /// text alone, and nothing stands in for the image.
    @Test
    func aBlankPromptKeepsItsTextAndAddsItsImages() {
        let history = [
            AgentRuntimeMessage(
                role: .user,
                content: " ",
                attachments: [AgentRuntimeAttachment(kind: .image, data: Self.pngBytes, contentType: "image/png", originalFilename: "a.png")]
            ),
            AgentRuntimeMessage(
                role: .user,
                content: "",
                attachments: [AgentRuntimeAttachment(kind: .video, data: Self.pngBytes, originalFilename: "clip.mov")]
            ),
        ]

        let entries = ACPHistoryReplay.entries(history: history, sessionID: Self.sessionID, displayTexts: [:])

        #expect(entries == [
            .userText("Analyze the attached media.", messageID: "\(Self.sessionID)#replay-0"),
            .userImage(.init(data: Self.pngBytes, mimeType: "image/png"), messageID: "\(Self.sessionID)#replay-0"),
            .userText("Analyze the attached media.", messageID: "\(Self.sessionID)#replay-1"),
        ])
    }

    /// An image is bounded as an attachment of a prompt is: up to
    /// ``ZenCODEACPBridge/maximumAttachmentBytes`` it is replayed, one byte
    /// more and it is not.
    @Test
    func anImageLargerThanAPromptAttachmentIsNotReplayed() {
        let limit = ZenCODEACPBridge.maximumAttachmentBytes
        func image(byteCount: Int) -> AgentRuntimeAttachment {
            AgentRuntimeAttachment(kind: .image, data: Data(count: byteCount), contentType: "image/png", originalFilename: "big.png")
        }

        #expect(ACPHistoryReplay.replayedImage(of: image(byteCount: limit))?.data.count == limit)
        #expect(ACPHistoryReplay.replayedImage(of: image(byteCount: limit + 1)) == nil)
    }

    // MARK: - session/load and session/resume of a saved session

    /// A real `session/load` of a saved session after a restart: before its
    /// reply the client receives the prompt with its image (the bytes the
    /// saved session holds, though the file it was attached from is gone),
    /// the call with its result, and the answers, in order.
    @Test
    func sessionLoadReplaysTheSavedToolCallAndImageBeforeItsReply() async throws {
        try await ACPSessionPersistenceTests.withSupportDirectory { _, workspace in
            let sessionID = "acp-replay-saved-\(UUID().uuidString.lowercased())"
            _ = try TerminalSessionStore.save(Self.savedSession(sessionID: sessionID, workspace: workspace))

            let wire = ACPPersistenceWire()
            let bridge = try ACPSessionPersistenceTests.makeBridge(
                wire: wire,
                backend: ACPPersistenceBackend(),
                workspace: workspace
            )
            await bridge.handleMessage(ACPSessionPersistenceTests.restoreRequest(
                "session/load",
                id: 1,
                sessionID: sessionID,
                workspace: workspace
            ))

            let responseIndex = try #require(wire.index(ofResponse: 1))
            #expect(wire.message(at: responseIndex)?["error"] == nil)
            let replayed = Self.replayUpdates(in: wire, before: responseIndex)
            #expect(replayed.map { Self.field("sessionUpdate", of: $0) } == [
                "user_message_chunk", "user_message_chunk",
                "agent_message_chunk", "tool_call", "tool_call_update",
                "agent_message_chunk",
            ])
            #expect(Self.content(of: replayed[0])?["text"] == .string("What does this screen show?"))
            #expect(Self.content(of: replayed[1]) == [
                "type": .string("image"),
                "mimeType": .string("image/png"),
                "data": .string(Self.pngBytes.base64EncodedString()),
            ])
            #expect(Self.field("messageId", of: replayed[1]) == Self.field("messageId", of: replayed[0]))
            #expect(Self.field("toolCallId", of: replayed[3]) == "call-1")
            #expect(Self.field("toolCallId", of: replayed[4]) == "call-1")
            #expect(Self.field("status", of: replayed[4]) == "completed")
            #expect(Self.texts(ofToolUpdate: replayed[4]).last == "struct App {}")
            let location = replayed[3].objectValue?["locations"]?.arrayValue?.first?.objectValue?["path"]?.stringValue
            #expect(location?.hasSuffix("/workspace/Sources/App.swift") == true)
            #expect(Self.content(of: replayed[5])?["text"] == .string("It shows the app."))
            // Nothing of the replay is written after the reply.
            #expect(Self.replayUpdates(in: wire, before: wire.count).count == replayed.count)
            await bridge.shutdown()
        }
    }

    /// `session/resume` of the same saved session restores it and replays
    /// nothing: no prompt, image, answer, or tool call reaches the client.
    @Test
    func sessionResumeReplaysNeitherToolCallsNorImages() async throws {
        try await ACPSessionPersistenceTests.withSupportDirectory { _, workspace in
            let sessionID = "acp-replay-resumed-\(UUID().uuidString.lowercased())"
            _ = try TerminalSessionStore.save(Self.savedSession(sessionID: sessionID, workspace: workspace))

            let wire = ACPPersistenceWire()
            let backend = ACPPersistenceBackend()
            let bridge = try ACPSessionPersistenceTests.makeBridge(wire: wire, backend: backend, workspace: workspace)
            await bridge.handleMessage(ACPSessionPersistenceTests.restoreRequest(
                "session/resume",
                id: 1,
                sessionID: sessionID,
                workspace: workspace
            ))

            let responseIndex = try #require(wire.index(ofResponse: 1))
            #expect(wire.message(at: responseIndex)?["error"] == nil)
            #expect(Self.replayUpdates(in: wire, before: wire.count).isEmpty)

            // The conversation was restored all the same.
            await bridge.handleMessage(ACPSessionPersistenceTests.promptRequest(id: 2, sessionID: sessionID, text: "Next"))
            #expect(wire.stopReason(id: 2) == "end_turn")
            let observation = try #require(await backend.observations.last)
            #expect(observation.history.contains { $0.toolCallID == "call-1" })
            // A restored history leads with the session's dynamic context,
            // which is a user message without attachments: the prompt is the
            // one that carries the image.
            let prompt = try #require(observation.history.first { $0.role == .user && !$0.attachments.isEmpty })
            #expect(prompt.attachments.first?.data == Self.pngBytes)
            await bridge.shutdown()
        }
    }

    /// The image of a `session/prompt` is saved with its bytes, whether the
    /// prompt carried them or pointed at a file of the workspace, and a
    /// `session/load` after a restart replays those bytes, also once the file
    /// is gone: the replay never reads it again.
    @Test
    func aPromptImageIsSavedWithItsBytesAndReplayedAfterARestart() async throws {
        try await ACPSessionPersistenceTests.withSupportDirectory { _, workspace in
            let onDisk = workspace.appendingPathComponent("shot.png")
            let fileBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
            try fileBytes.write(to: onDisk)

            let firstWire = ACPPersistenceWire()
            let bridge = try Self.makeBridge(wire: firstWire, backend: ACPReplayAttachmentBackend(), workspace: workspace)
            await bridge.handleMessage(ACPSessionPersistenceTests.newSessionRequest(id: 1, workspace: workspace))
            let sessionID = try #require(firstWire.sessionID(ofResponse: 1))
            await bridge.handleMessage(ACPSessionPersistenceTests.promptRequest(id: 2, sessionID: sessionID, blocks: [
                ["type": "text", "text": "Describe both"],
                ["type": "image", "mimeType": "image/png", "data": Self.pngBytes.base64EncodedString()],
                ["type": "image", "mimeType": "image/png", "uri": onDisk.absoluteString],
            ]))
            #expect(firstWire.stopReason(id: 2) == "end_turn")
            await bridge.shutdown()

            // The saved session holds the bytes of both images.
            let saved = try #require(try TerminalSessionStore.savedSessions(for: workspace).first { $0.sessionID == sessionID })
            let prompt = try #require(saved.history.first { $0.role == .user })
            #expect(prompt.attachments.map(\.data) == [Self.pngBytes, fileBytes])

            try FileManager.default.removeItem(at: onDisk)

            let wire = ACPPersistenceWire()
            let restarted = try Self.makeBridge(wire: wire, backend: ACPReplayAttachmentBackend(), workspace: workspace)
            await restarted.handleMessage(ACPSessionPersistenceTests.restoreRequest(
                "session/load",
                id: 1,
                sessionID: sessionID,
                workspace: workspace
            ))
            let responseIndex = try #require(wire.index(ofResponse: 1))
            let replayed = Self.replayUpdates(in: wire, before: responseIndex)
            #expect(replayed.map { Self.content(of: $0)?["type"] } == [
                .string("text"), .string("image"), .string("image"), .string("text"),
            ])
            // The replayed prompt is the text the saved history holds: the
            // prompt as the model read it, the attachments it names included
            // (`PromptContentFormatter`), which the images follow.
            let savedPrompt = try #require(saved.history.first { $0.role == .user }?.content)
            #expect(Self.content(of: replayed[0])?["text"] == .string(savedPrompt))
            #expect(savedPrompt.hasPrefix("Describe both"))
            #expect(replayed[1...2].map { Self.content(of: $0)?["data"] } == [
                .string(Self.pngBytes.base64EncodedString()),
                .string(fileBytes.base64EncodedString()),
            ])
            await restarted.shutdown()
        }
    }

    // MARK: - Helpers

    /// A saved session ACP wrote: a prompt with an image whose file is gone,
    /// a call with its result, and the answers.
    static func savedSession(sessionID: String, workspace: URL) -> TerminalSavedSession {
        let history = [
            AgentRuntimeMessage(
                role: .user,
                content: "What does this screen show?",
                attachments: [
                    AgentRuntimeAttachment(
                        kind: .image,
                        fileURL: workspace.appendingPathComponent("gone/screen.png"),
                        data: pngBytes,
                        contentType: "image/png",
                        originalFilename: "screen.png"
                    ),
                ]
            ),
            AgentRuntimeMessage(
                role: .assistant,
                content: "Let me check.",
                toolCalls: [AgentRuntimeToolCall(id: "call-1", name: "local.read", argumentsJSON: #"{"path":"Sources/App.swift"}"#)]
            ),
            AgentRuntimeMessage(role: .tool, content: "struct App {}", toolCallID: "call-1", toolName: "local.read"),
            AgentRuntimeMessage(role: .assistant, content: "It shows the app."),
        ]
        return TerminalSavedSession(
            name: "What does this screen show?",
            sessionID: sessionID,
            cacheKey: nil,
            workingDirectoryPath: workspace.path,
            createdAt: Date(timeIntervalSince1970: 1_000),
            savedAt: Date(timeIntervalSince1970: 2_000),
            modelID: ACPSessionPersistenceTests.plainModel.id,
            agentID: nil,
            agentName: nil,
            selectedTools: [],
            selectedSkillNames: [],
            thinkingSelection: nil,
            systemPrompt: nil,
            history: history,
            checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: sessionID),
            autosaveChannel: TerminalSavedSession.acpAutosaveChannel
        )
    }

    static func makeBridge(
        wire: ACPPersistenceWire,
        backend: ACPReplayAttachmentBackend,
        workspace: URL
    ) throws -> ZenCODEACPBridge {
        let configuration = try AgentConfiguration(
            hostedModelID: ACPSessionPersistenceTests.plainModel.id,
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [ACPSessionPersistenceTests.plainModel],
            runMode: .acp,
            workingDirectory: workspace
        )
        return ZenCODEACPBridge(
            configuration: configuration,
            writer: ACPWriter(sink: wire.sink),
            backendFactory: backend.factory
        )
    }

    /// The replay of `history` for ``sessionID``, update by update.
    static func updates(of history: [AgentRuntimeMessage]) -> [JSONValue] {
        ACPHistoryReplay.entries(history: history, sessionID: sessionID, displayTexts: [:]).map {
            ACPHistoryReplay.update(for: $0, workingDirectory: workingDirectory)
        }
    }

    /// The `session/update` payloads among the first `count` messages of
    /// `wire` that a replay writes: chunks of a message and tool calls.
    static func replayUpdates(in wire: ACPPersistenceWire, before count: Int) -> [JSONValue] {
        (0..<count).compactMap { index in
            guard let message = wire.message(at: index),
                  message["method"]?.stringValue == "session/update",
                  let update = message["params"]?.objectValue?["update"],
                  let kind = field("sessionUpdate", of: update),
                  [
                      "user_message_chunk", "agent_message_chunk", "agent_thought_chunk",
                      "tool_call", "tool_call_update",
                  ].contains(kind) else {
                return nil
            }
            return update
        }
    }

    struct ToolUpdate: Equatable {
        let kind: String
        let id: String
        /// The last text of a completion's content, its output when it has one.
        let output: String?
    }

    static func toolUpdate(_ update: JSONValue) -> ToolUpdate? {
        guard let kind = field("sessionUpdate", of: update),
              kind == "tool_call" || kind == "tool_call_update",
              let id = field("toolCallId", of: update) else {
            return nil
        }
        let texts = texts(ofToolUpdate: update)
        return ToolUpdate(kind: kind, id: id, output: kind == "tool_call_update" && texts.count > 1 ? texts.last : nil)
    }

    static func texts(ofToolUpdate update: JSONValue) -> [String] {
        (update.objectValue?["content"]?.arrayValue ?? []).compactMap {
            $0.objectValue?["content"]?.objectValue?["text"]?.stringValue
        }
    }

    static func field(_ key: String, of update: JSONValue) -> String? {
        update.objectValue?[key]?.stringValue
    }

    static func content(of update: JSONValue) -> [String: JSONValue]? {
        update.objectValue?["content"]?.objectValue
    }

    static func contentType(of update: JSONValue) -> String? {
        content(of: update)?["type"]?.stringValue
    }
}

/// A backend that keeps every session's history as a provider does, the
/// attachments of a prompt with it: a prompt adds itself, with its
/// attachments, and its reply.
actor ACPReplayAttachmentBackend: AgentRuntimeBackend {
    private var sessions: [String: AgentRuntimeSessionSnapshot] = [:]

    nonisolated var factory: AgentRuntimeBackendFactory {
        { [self] _, _ in self }
    }

    func createSession(
        id: String,
        cwd: String,
        systemPrompt: String?,
        history: [AgentRuntimeMessage],
        cacheKey: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        sessions[id] = AgentRuntimeSessionSnapshot(
            sessionID: id,
            workingDirectoryPath: cwd,
            systemPrompt: systemPrompt,
            cacheKey: cacheKey,
            history: history,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func createSessionIfNeeded(
        id: String,
        cwd: String,
        systemPrompt: String?,
        history: [AgentRuntimeMessage],
        cacheKey: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        guard sessions[id] == nil else { return }
        createSession(
            id: id,
            cwd: cwd,
            systemPrompt: systemPrompt,
            history: history,
            cacheKey: cacheKey,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func updateSessionOptions(
        id: String,
        systemPrompt: String?,
        allowedToolNames: Set<String>?,
        thinkingSelection: AgentThinkingSelection?,
        preserveThinking: Bool
    ) {
        guard let snapshot = sessions[id] else { return }
        sessions[id] = AgentRuntimeSessionSnapshot(
            sessionID: id,
            workingDirectoryPath: snapshot.workingDirectoryPath,
            systemPrompt: systemPrompt,
            cacheKey: snapshot.cacheKey,
            history: snapshot.history,
            allowedToolNames: allowedToolNames,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        )
    }

    func closeSession(id: String) {
        sessions.removeValue(forKey: id)
    }

    func shutdown() async {
        sessions.removeAll()
    }

    func preloadModel(
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        "replay-attachment-model"
    }

    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        []
    }

    func snapshotSession(id: String) -> AgentRuntimeSessionSnapshot? {
        sessions[id]
    }

    func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        let reply = "reply to: \(prompt)"
        if let snapshot = sessions[sessionID] {
            sessions[sessionID] = snapshot.replacingHistory(snapshot.history + [
                AgentRuntimeMessage(role: .user, content: prompt, attachments: attachments),
                AgentRuntimeMessage(role: .assistant, content: reply),
            ])
        }
        await onEvent(.content(reply))
        return DirectAgentResponse(text: reply, stopReason: "end_turn", modelID: "replay-attachment-model")
    }
}
