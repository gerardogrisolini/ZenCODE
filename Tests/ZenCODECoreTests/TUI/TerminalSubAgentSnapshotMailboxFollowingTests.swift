//
//  TerminalSubAgentSnapshotMailboxFollowingTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The loop that follows a subscription to the sub-agent snapshots, shared by
/// the `/subagent` detail controller and the sub-agent tabs of the macOS app.
@Suite
struct TerminalSubAgentSnapshotMailboxFollowingTests {
    private static func snapshots(_ revision: UInt64) -> [DirectSubAgentRuntime.AgentSnapshot] {
        [
            DirectSubAgentRuntime.AgentSnapshot(
                id: "agent_1",
                name: "dev",
                status: .running,
                pending: true,
                latestOutput: nil,
                executionRevision: revision,
                latestError: nil,
                createdAt: Date(timeIntervalSince1970: 0),
                updatedAt: Date(timeIntervalSince1970: 0)
            )
        ]
    }

    @Test
    func appliesTheNewestValueAndEndsWhenTheStreamFinishes() async {
        let (stream, continuation) = AsyncStream.makeStream(of: [DirectSubAgentRuntime.AgentSnapshot].self)
        for revision in 1...3 {
            continuation.yield(Self.snapshots(UInt64(revision)))
        }
        continuation.finish()
        let mailbox = TerminalSubAgentSnapshotMailbox(agentID: "agent_1", lifecycle: nil)

        var applied: [UInt64] = []
        let sleepFailed = await mailbox.follow(stream, updateInterval: .zero, sleep: { _ in }) { delivery in
            applied.append(delivery.snapshots[0].executionRevision)
            return true
        }

        #expect(!sleepFailed)
        #expect(applied.last == 3)
    }

    @Test
    func stopsWhenTheApplierDeclinesEvenIfTheStreamNeverFinishes() async {
        let (stream, continuation) = AsyncStream.makeStream(of: [DirectSubAgentRuntime.AgentSnapshot].self)
        continuation.yield(Self.snapshots(1))
        let mailbox = TerminalSubAgentSnapshotMailbox(agentID: "agent_1", lifecycle: nil)

        var applyCount = 0
        let sleepFailed = await mailbox.follow(stream, updateInterval: .zero, sleep: { _ in }) { _ in
            applyCount += 1
            return false
        }
        continuation.finish()

        #expect(!sleepFailed)
        #expect(applyCount == 1)
    }

    @Test
    func reportsAThrottleThatWasCancelled() async {
        let (stream, continuation) = AsyncStream.makeStream(of: [DirectSubAgentRuntime.AgentSnapshot].self)
        continuation.yield(Self.snapshots(1))
        let mailbox = TerminalSubAgentSnapshotMailbox(agentID: "agent_1", lifecycle: nil)

        let sleepFailed = await mailbox.follow(
            stream,
            updateInterval: .seconds(60),
            sleep: { _ in throw CancellationError() }
        ) { _ in true }
        continuation.finish()

        #expect(sleepFailed)
    }
}
