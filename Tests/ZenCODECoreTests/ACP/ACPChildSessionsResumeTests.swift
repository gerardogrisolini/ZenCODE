//
//  ACPChildSessionsResumeTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// What `ACPChildSessions` knows for a client that resumes the root, and what it
/// owes it afterwards.
@Suite
struct ACPChildSessionsResumeTests {
    private static let agentID = "agent_00000000-0000-0000-0000-00000000000a"
    private static let childID = "s#\(agentID)"

    private static func snapshot(
        _ status: DirectSubAgentRuntime.Status = .running,
        name: String = "Worker",
        execution: UInt64 = 1,
        completed: UInt64 = 0,
        taskID: String? = nil,
        isCoordinator: Bool = false,
        directory: URL = URL(fileURLWithPath: "/work")
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: agentID, rootSessionID: "s", taskID: taskID, name: name, isDelegatedCoordinator: isCoordinator,
            status: status, pending: status.isPending, latestOutput: nil, executionRevision: execution,
            completedExecutionRevision: completed, latestError: nil, createdAt: .distantPast, updatedAt: .distantPast,
            workingDirectory: directory
        )
    }

    /// A directory that was reported gone is told again by the first snapshot that
    /// finds it back, and not before.
    @Test
    func aDirectoryThatIsBackIsToldOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("acp-child-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var children = ACPChildSessions(rootSessionID: "s")
        /// The fields of every announcement the client is owed.
        func announcements() -> [[String: JSONValue]] {
            children.takeMessages().compactMap { message in
                guard case let .update(update, "s") = message else { return nil }
                return update.objectValue?.filter { !["sessionUpdate", "sessionId"].contains($0.key) }
            }
        }
        children.apply([Self.snapshot(directory: directory)], isComplete: true)
        #expect(announcements().map { $0["cwd"] } == [.string(directory.path)])
        children.repeatAnnouncements()
        #expect(announcements().map { $0["cwd"] } == [.null])

        // Another change does not name a directory that is not there.
        children.apply([Self.snapshot(name: "Builder", directory: directory)], isComplete: true)
        #expect(announcements() == [["title": .string("Builder")]])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for _ in 0..<2 {
            children.apply([Self.snapshot(name: "Builder", directory: directory)], isComplete: true)
        }
        #expect(announcements() == [["cwd": .string(directory.path)]])
        children.repeatAnnouncements()
        #expect(announcements().map { $0["cwd"] } == [.string(directory.path)])
    }

    /// An agent that failed can answer the next message, unless its task attempt
    /// or its role ended with it.
    @Test(arguments: [(nil, false, false), ("a", false, true), (nil, true, true)])
    func whoFailedForGoodAnswersNobody(taskID: String?, isCoordinator: Bool, isOver: Bool) {
        var children = ACPChildSessions(rootSessionID: "s")
        func apply(_ status: DirectSubAgentRuntime.Status) {
            children.apply(
                [Self.snapshot(status, taskID: taskID, isCoordinator: isCoordinator)], isComplete: true
            )
        }
        apply(.running)
        children.beginTurn(of: Self.agentID, revision: 1, prompt: .sharedChat, messageID: "m")
        #expect(children.unansweredSessionIDs.isEmpty)
        apply(.failed)
        #expect(children.unansweredSessionIDs == (isOver ? [Self.childID] : []))
    }

    /// The agent was refused the turn a message asked for: it never started, and
    /// the next one can.
    @Test
    func aRefusedTurnAnswersNothing() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot(taskID: "a")], isComplete: true)
        children.beginTurn(of: Self.agentID, revision: 1, prompt: .sharedChat, messageID: "m")
        children.apply([Self.snapshot(.idle, completed: 1, taskID: "a")], isComplete: true)
        #expect(children.unansweredSessionIDs.isEmpty)
        // Its loop takes the message, and then asks whether it can answer.
        children.apply([Self.snapshot(.running, execution: 2, completed: 1, taskID: "a")], isComplete: true)
        #expect(children.unansweredSessionIDs.isEmpty)
        children.apply([Self.snapshot(.idle, execution: 2, completed: 1, taskID: "a")], isComplete: true)
        #expect(children.unansweredSessionIDs == [Self.childID])
        children.apply([Self.snapshot(.queued, execution: 2, completed: 1, taskID: "a")], isComplete: true)
        #expect(children.unansweredSessionIDs.isEmpty)
        children.beginTurn(of: Self.agentID, revision: 3, prompt: .sharedChat, messageID: "n")
        children.apply([Self.snapshot(.idle, execution: 3, completed: 3, taskID: "a")], isComplete: true)
        #expect(children.unansweredSessionIDs.isEmpty)
    }
}
