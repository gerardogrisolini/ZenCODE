//
//  ZenTranscriptProjectionTests.swift
//  ZenAppSessionTests
//
//  The projection driven by a real `ChatSessionStateReducer` through its
//  public presenter methods.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

private extension ZenLocalTranscriptItem {
    /// A row anchored after the last entry of `snapshot`'s log.
    init(id: UUID = UUID(), anchoredIn snapshot: ChatSessionSnapshot, content: ZenTranscriptItem.Content) {
        self.init(
            id: id,
            epoch: snapshot.epoch,
            anchorSequence: Self.anchorSequence(in: snapshot),
            content: content
        )
    }
}

@Suite
struct ZenTranscriptProjectionTests {
    private let workspace = FileManager.default.temporaryDirectory
        .appendingPathComponent("zen-app-projection-\(UUID().uuidString)", isDirectory: true)

    @Test("Log entries project in order with epoch ids, tool results merge into their call, the live block is no row")
    func projectsTheLog() async throws {
        let reducer = ChatSessionStateReducer(sessionID: "s", workingDirectory: workspace, defaultOrigin: .app)
        var projection = ZenTranscriptProjection()

        await reducer.presentSessionNotice(.help(commandHelp: ["/help shows this command list."]))
        await reducer.turnWillStart(request("Hello"))
        await reducer.presentThought("Planning the read")
        await reducer.presentAssistantContent("Let me read the file.")

        // Streaming: the block is outside the log, and outside the rows.
        var snapshot = await reducer.snapshot
        let epoch = snapshot.epoch
        let changed1 = projection.update(with: snapshot)
        #expect(changed1)
        var items = projection.items
        #expect(items.map(\.id) == ["\(epoch)-log-1", "\(epoch)-log-2"])
        #expect(items[1].content == .userPrompt(text: "Hello", attachments: [], origin: .app))
        #expect(items[1].turnID == 1)
        #expect(items[1].startsTurn)
        #expect(!items[0].startsTurn)
        #expect(projection.liveBlockID(for: snapshot) == "\(epoch)-live-1-0")
        #expect(projection.firstVisiblePromptTitle == "Hello")

        // A streamed token changes no row and composes nothing.
        let compositions = projection.compositionCount
        await reducer.presentAssistantContent(" More.")
        snapshot = await reducer.snapshot
        let changed2 = projection.update(with: snapshot)
        #expect(!changed2)
        #expect(projection.compositionCount == compositions)
        #expect(projection.liveBlockID(for: snapshot) == "\(epoch)-live-1-0")

        // A tool call closes the block; its result fills the call's row with its
        // display metadata, and the time the Core measured for it. The output of
        // a call that succeeded is not in the row: only a failed call keeps its
        // output, the description of the error.
        let call = toolCall("call-1", "local.read")
        let result = DirectAgentToolResult(
            output: "contents", summary: "read 1 file", elapsed: .milliseconds(1_250)
        )
        let rowResult = result.metadataOnly(for: call)
        await reducer.presentToolCallStarted(call)
        snapshot = await reducer.snapshot
        let changed3 = projection.update(with: snapshot)
        #expect(changed3)
        items = projection.items
        let started = try #require(items.last)
        #expect(started.content == .toolCall(call: call, result: nil))
        let callRowID = started.id
        #expect(projection.liveBlockID(for: snapshot) == nil)

        await reducer.presentToolCallCompleted(call, result: result)
        await reducer.presentAssistantContent("Done.")
        snapshot = await reducer.snapshot
        projection.update(with: snapshot)
        // The next block has another id: two blocks of the turn closed.
        #expect(projection.liveBlockID(for: snapshot) == "\(epoch)-live-1-2")
        await reducer.modelTurnDidReturn()
        await reducer.presentFinalResponse(DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "m"))
        await reducer.turnWillFinish()
        let summary = TurnFileChangeSummary(entries: [
            TurnFileChangeSummary.Entry(
                path: "a.txt", additions: 2, deletions: 1, status: .modified,
                isBinary: false, existedBefore: true, beforeDataBase64: nil, patch: "@@"
            ),
        ])
        await reducer.presentFileChangeSummary(summary)
        await reducer.presentSessionNotice(.sessionStarted)

        snapshot = await reducer.snapshot
        let changed4 = projection.update(with: snapshot)
        #expect(changed4)
        items = projection.items
        let contents = items.map(\.content)
        #expect(contents == [
            .notice(.help(commandHelp: ["/help shows this command list."])),
            .userPrompt(text: "Hello", attachments: [], origin: .app),
            .thought("Planning the read", isStreaming: false),
            .assistantText("Let me read the file. More.", isStreaming: false),
            .toolCall(call: call, result: rowResult),
            .assistantText("Done.", isStreaming: false),
            .fileChangeSummary(summary),
            .notice(.sessionStarted),
        ])
        // One row per entry with an id from its epoch and sequence; the
        // completion and the turn phases add none.
        let rowSequences = snapshot.log.filter { entry in
            switch entry.kind {
            case .turnPhase, .toolCallCompleted: false
            default: true
            }
        }.map(\.sequence)
        #expect(items.filter { $0.id.hasPrefix("\(epoch)-log-") }.map(\.id) == rowSequences.map { "\(epoch)-log-\($0)" })
        #expect(items.contains { $0.id == callRowID && $0.content == .toolCall(call: call, result: rowResult) })
        // The payload of the call is not in the projection at all.
        if case let .toolCall(_, projected)? = items.first(where: { $0.id == callRowID })?.content {
            #expect(projected?.output.isEmpty == true)
            #expect(projected?.summary == "read 1 file")
        }
        if case let .toolCall(_, rowResult)? = items.first(where: { $0.id == callRowID })?.content {
            #expect(rowResult?.elapsed == .milliseconds(1_250))
        } else {
            Issue.record("The call's row is not a tool call")
        }
        #expect(items[6].id == "\(epoch)-summary-1")
        #expect(items[6].turnID == 1)
        #expect(items[7].turnID == nil)
        #expect(items.filter(\.startsTurn).count == 1)
        #expect(projection.liveBlockID(for: snapshot) == nil)
        #expect(projection.rebuildCount == 1)
        #expect(items == ZenTranscriptProjection.items(
            for: snapshot,
            localItems: [],
            fileChangeSummaries: projection.fileChangeSummaries
        ))
        // Nothing new: no change.
        let changed5 = projection.update(with: snapshot)
        #expect(!changed5)
    }








    @Test("Incremental updates equal a full rebuild at every step and reuse the projected prefix")
    func incrementalEqualsFullRebuild() async {
        let reducer = ChatSessionStateReducer(sessionID: "s", workingDirectory: workspace, defaultOrigin: .app)
        var projection = ZenTranscriptProjection()
        var locals: [ZenLocalTranscriptItem] = []

        func check() async {
            let snapshot = await reducer.snapshot
            projection.update(with: snapshot)
            let full = ZenTranscriptProjection.items(
                for: snapshot,
                localItems: locals,
                fileChangeSummaries: projection.fileChangeSummaries,
                hiddenPromptSequences: projection.hiddenPromptSequences
            )
            #expect(projection.items == full)
        }

        await check()
        for turn in 1...3 {
            if turn == 2 {
                // A turn a command built: its prompt is hidden.
                projection.hidePrompt(after: ZenLocalTranscriptItem.anchorSequence(in: await reducer.snapshot), epoch: await reducer.snapshot.epoch)
            }
            await reducer.turnWillStart(request("Prompt \(turn)"))
            await check()
            await reducer.presentThought("think \(turn)")
            await check()
            await reducer.presentAssistantContent("text \(turn)")
            await check()
            let call = toolCall("call-\(turn)", "local.write")
            await reducer.presentToolCallStarted(call)
            await check()
            let local = ZenLocalTranscriptItem(anchoredIn: await reducer.snapshot, content: .commandLine("/tasks"))
            locals.append(local)
            projection.insertLocal(local)
            await check()
            await reducer.presentToolCallCompleted(call, result: DirectAgentToolResult(output: "ok", summary: "ok"))
            await check()
            await reducer.presentWorkflowNotice(.openWithoutQuestion(graphID: "g", pendingTaskCount: turn))
            await check()
            await reducer.turnWillFinish()
            await check()
            await reducer.presentFileChangeSummary(TurnFileChangeSummary(entries: [
                TurnFileChangeSummary.Entry(
                    path: "f\(turn)", additions: turn, deletions: 0, status: .added,
                    isBinary: false, existedBefore: false, beforeDataBase64: nil, patch: nil
                ),
            ]))
            await check()
            await reducer.presentSessionNotice(.nothingToSave)
            await check()
        }
        #expect(projection.rebuildCount == 1)
        #expect(projection.hiddenPromptSequences.count == 1)
        #expect(projection.fileChangeSummaries.keys.sorted() == [1, 2, 3])
        let epoch = await reducer.snapshot.epoch
        #expect(projection.items.filter { $0.id.contains("-summary-") }.map(\.id)
            == ["\(epoch)-summary-1", "\(epoch)-summary-2", "\(epoch)-summary-3"])
        #expect(projection.items.filter(\.startsTurn).map(\.content) == [
            .userPrompt(text: "Prompt 1", attachments: [], origin: .app),
            .userPrompt(text: "Prompt 3", attachments: [], origin: .app),
        ])
    }


    @Test("A live voice turn without a transcript projects as a turn without a prompt, grouped by its turn id")
    func liveVoiceTurnWithoutPrompt() async throws {
        let reducer = ChatSessionStateReducer(sessionID: "s", workingDirectory: workspace, defaultOrigin: .app)
        var projection = ZenTranscriptProjection()
        let call = toolCall("call-1", "local.read")
        let result = DirectAgentToolResult(output: "contents", summary: "read 1 file")

        // The provider speaks first and calls a tool: no user transcript.
        await reducer.turnWillStart(request("", isLiveVoice: true))
        await reducer.presentAssistantContent("Let me read the file.")
        var snapshot = await reducer.snapshot
        projection.update(with: snapshot)
        #expect(projection.items.isEmpty)
        let streaming = try #require(projection.liveBlockID(for: snapshot))
        #expect(streaming.hasSuffix("-live-1-0"))

        await reducer.presentToolCallStarted(call)
        await reducer.presentToolCallCompleted(call, result: result)
        await reducer.presentAssistantContent("Here it is.")
        await reducer.presentTurnEnded(.completed)
        await reducer.modelTurnDidReturn()
        await reducer.presentFinalResponse(DirectAgentResponse(text: "Here it is.", stopReason: "stop", modelID: "m"))
        await reducer.turnWillFinish()
        snapshot = await reducer.snapshot
        projection.update(with: snapshot)

        // The rows are those of a normal turn but for the prompt, which is not
        // there; they all belong to the turn, and none starts a visible turn.
        #expect(projection.items.map(\.content) == [
            .assistantText("Let me read the file.", isStreaming: false),
            .toolCall(call: call, result: result.metadataOnly(for: call)),
            .assistantText("Here it is.", isStreaming: false),
        ])
        #expect(projection.items.allSatisfy { $0.turnID == 1 && !$0.startsTurn })
        #expect(projection.firstVisiblePromptTitle == nil)
        #expect(projection.liveBlockID(for: snapshot) == nil)
        #expect(snapshot.turn.isGenerating == false)

        // The next voice turn has the user's words, as a normal turn does, and
        // the incremental projection stays the full one.
        await reducer.turnWillStart(request("What changed?", isLiveVoice: true))
        await reducer.presentAssistantContent("Nothing yet.")
        await reducer.presentTurnEnded(.completed)
        await reducer.modelTurnDidReturn()
        await reducer.presentFinalResponse(DirectAgentResponse(text: "Nothing yet.", stopReason: "stop", modelID: "m"))
        await reducer.turnWillFinish()
        snapshot = await reducer.snapshot
        projection.update(with: snapshot)
        #expect(projection.items.suffix(2).map(\.content) == [
            .userPrompt(text: "What changed?", attachments: [], origin: .app),
            .assistantText("Nothing yet.", isStreaming: false),
        ])
        #expect(projection.items.filter(\.startsTurn).map(\.turnID) == [2])
        #expect(projection.firstVisiblePromptTitle == "What changed?")
        #expect(projection.items == ZenTranscriptProjection.items(for: snapshot, localItems: []))
    }

    /// The voice-only calls the controller makes at the end of a voice turn
    /// (the plan it completed, the summary of its file changes) are for the
    /// channels that write them from a turn result. The window shows the
    /// summary through `presentFileChangeSummary(_:)` once, like a typed
    /// turn's, and writes no table of the plan: a typed turn writes none.
    @Test("A live voice turn shows its file-change summary once, after its rows, and no plan table")
    func liveVoiceTurnSummaryAppearsOnce() async throws {
        let reducer = ChatSessionStateReducer(sessionID: "s", workingDirectory: workspace, defaultOrigin: .app)
        var projection = ZenTranscriptProjection()
        let summary = TurnFileChangeSummary(entries: [
            TurnFileChangeSummary.Entry(
                path: "notes.txt", additions: 1, deletions: 0, status: .added,
                isBinary: false, existedBefore: false, beforeDataBase64: nil, patch: nil
            ),
        ])
        let plan = TerminalSessionPlan(
            id: "plan-voice", originalGoal: "Write the notes", consolidatedText: "Write the notes.",
            isApproved: true,
            points: [TerminalSessionPlanPoint(id: "p1", text: "Write the notes", status: .completed)]
        )

        await reducer.turnWillStart(request("Write the notes", isLiveVoice: true))
        await reducer.presentAssistantContent("Written.")
        await reducer.presentTurnEnded(.completed)
        await reducer.modelTurnDidReturn()
        await reducer.presentLiveVoiceCompletedPlan(plan)
        await reducer.presentFinalResponse(DirectAgentResponse(text: "Written.", stopReason: "stop", modelID: "m"))
        await reducer.turnWillFinish()
        // The two calls the controller makes with the summary of a voice turn.
        await reducer.presentFileChangeSummary(summary)
        await reducer.presentLiveVoiceFileChangeSummary(summary)
        let snapshot = await reducer.snapshot
        projection.update(with: snapshot)

        #expect(projection.items.map(\.content) == [
            .userPrompt(text: "Write the notes", attachments: [], origin: .app),
            .assistantText("Written.", isStreaming: false),
            .fileChangeSummary(summary),
        ])
        #expect(projection.items == ZenTranscriptProjection.items(for: snapshot, localItems: []))
    }

    // MARK: - Helpers

    /// A task graph without tasks at `revision`, with fixed dates.
    private func taskOverview(revision: Int) -> ChatTaskGraphOverview {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        return ChatTaskGraphOverview(
            graph: TaskGraphSnapshot(
                id: "g",
                source: .manual,
                state: .active,
                revision: revision,
                tasks: [],
                createdAt: date,
                updatedAt: date
            ),
            tasks: []
        )
    }

    private func request(_ prompt: String, isLiveVoice: Bool = false) -> ChatTurnRequest {
        ChatTurnRequest(
            prompt: prompt,
            sessionConfiguration: AgentCoreSessionConfiguration(
                sessionID: "s",
                modelID: "m",
                workingDirectory: workspace,
                systemPrompt: nil,
                cacheKey: nil,
                history: []
            ),
            // A live voice turn names no origin: the reducer's applies.
            origin: isLiveVoice ? nil : .app,
            isLiveVoice: isLiveVoice
        )
    }

    private func toolCall(_ id: String, _ name: String) -> DirectAgentToolCall {
        DirectAgentToolCall(id: id, name: name, argumentsObject: [:], argumentsJSON: "{}")
    }
}
