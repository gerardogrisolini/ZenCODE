//
//  ZenArtifactTurnGroup.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The file artifacts of a window's transcript, grouped by artifact turn,
//  for the artifacts sidebar, each with whether the operator opened it.
//

import Foundation
import ToolCore
import ZenCODECore

/// One file artifact of the artifacts sidebar: one artifact of a
/// `.fileArtifacts` transcript row, with the agent that produced it.
public struct ZenArtifactEntry: Identifiable, Equatable, Sendable {
    /// `<transcript item id>-<index in its turn>`: unique across the rows and
    /// the sessions of a window, as the row ids are.
    public let id: String
    /// The artifact.
    public let artifact: FileChangeArtifact
    /// The sub-agent that produced the artifact, or `nil` for the coordinator.
    public let agentID: String?
    /// The operator opened the entry's detail. An entry starts unread
    /// (`false`) and stays so until its card opens: showing or scrolling the
    /// sidebar is not reading. Presentation state only: transient, never
    /// saved.
    public let readed: Bool

    public init(id: String, artifact: FileChangeArtifact, agentID: String?, readed: Bool = false) {
        self.id = id
        self.artifact = artifact
        self.agentID = agentID
        self.readed = readed
    }
}

/// The file artifacts of one artifact-history turn
/// (`SessionFileArtifactHistory.Turn.number`), as the sidebar groups them:
/// the live and the sealed rows of the turn, one entry per artifact of each
/// row, in transcript order.
public struct ZenArtifactTurnGroup: Identifiable, Equatable, Sendable {
    /// `<id of the group's first transcript item>-turn-<number>`.
    public let id: String
    /// The artifact turn number.
    public let number: UInt64
    /// The artifacts of the turn, in transcript order.
    public let entries: [ZenArtifactEntry]

    public init(id: String, number: UInt64, entries: [ZenArtifactEntry]) {
        self.id = id
        self.number = number
        self.entries = entries
    }

    /// The entries of the group the operator did not open yet.
    public var unreadCount: Int {
        entries.reduce(0) { $0 + ($1.readed ? 0 : 1) }
    }

    /// The entries of `groups` the operator did not open yet.
    public static func unreadCount(in groups: [ZenArtifactTurnGroup]) -> Int {
        groups.reduce(0) { $0 + $1.unreadCount }
    }

    /// The group with the entries whose id is in `readIDs` marked read; the
    /// ones already read stay so. The group itself when none changes.
    public func markingRead(_ readIDs: Set<String>) -> ZenArtifactTurnGroup {
        guard entries.contains(where: { !$0.readed && readIDs.contains($0.id) }) else { return self }
        return ZenArtifactTurnGroup(id: id, number: number, entries: entries.map { entry in
            guard !entry.readed, readIDs.contains(entry.id) else { return entry }
            return ZenArtifactEntry(id: entry.id, artifact: entry.artifact, agentID: entry.agentID, readed: true)
        })
    }

    /// The groups of the `.fileArtifacts` rows of `transcript`, by artifact
    /// turn number in the order the numbers first appear; every other row is
    /// ignored. Each entry keeps the agent of its row, and is read when its
    /// id is in `readIDs` (``ZenArtifactEntry/readed``): an entry of a new
    /// row, whose id is in no set, starts unread even for a file an earlier
    /// entry already showed, and an entry of an updated row (the same id)
    /// keeps what the operator did. A row without artifacts adds no entry and
    /// starts no group.
    public static func groups(
        in transcript: [ZenTranscriptItem],
        readIDs: Set<String> = []
    ) -> [ZenArtifactTurnGroup] {
        var numbers: [UInt64] = []
        var firstItemIDs: [UInt64: String] = [:]
        var entries: [UInt64: [ZenArtifactEntry]] = [:]
        for item in transcript {
            guard case let .fileArtifacts(turn, agentID, _) = item.content, !turn.artifacts.isEmpty else {
                continue
            }
            if firstItemIDs[turn.number] == nil {
                firstItemIDs[turn.number] = item.id
                numbers.append(turn.number)
            }
            for (index, artifact) in turn.artifacts.enumerated() {
                let id = "\(item.id)-\(index)"
                entries[turn.number, default: []].append(ZenArtifactEntry(
                    id: id,
                    artifact: artifact,
                    agentID: agentID,
                    readed: readIDs.contains(id)
                ))
            }
        }
        return numbers.map { number in
            ZenArtifactTurnGroup(
                id: "\(firstItemIDs[number] ?? "")-turn-\(number)",
                number: number,
                entries: entries[number] ?? []
            )
        }
    }
}
