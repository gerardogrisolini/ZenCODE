//
//  TurnFileChangeImage.swift
//  ZenCODE
//

import Crypto
import Foundation
import ToolCore

/// The exact content of one file at one moment, as selective undo compares
/// it: absent, or the SHA-256 digest of its bytes. In memory only.
package struct TurnFileChangeImage: Hashable, Sendable {
    /// `nil` when the file does not exist.
    let digest: Data?

    static let absent = TurnFileChangeImage(digest: nil)

    static func content(_ data: Data) -> TurnFileChangeImage {
        TurnFileChangeImage(digest: Data(SHA256.hash(data: data)))
    }

    var exists: Bool { digest != nil }
}

/// The image a turn left in one file of its summary, from the same read as
/// the summary entry (``TurnFileChangeTracker/makeSummary(matching:)``).
struct TurnFileChangeFinalImage: Sendable, Equatable {
    let absolutePath: String
    let image: TurnFileChangeImage
}

/// The file changes of one completed tool call, kept as the evidence of who
/// made them: the agent and the task of the call and, for each file, the
/// exact image the operation replaced and the one it wrote, when its
/// evidence carries them. Images are digests: no file content is retained.
struct TurnFileChangeUndoOperation: Sendable, Equatable {
    struct Change: Sendable, Equatable {
        let absolutePath: String
        /// `nil` when the evidence carries no exact image: truncated, binary,
        /// patch-only, or overlapped by an opaque operation.
        let before: TurnFileChangeImage?
        let after: TurnFileChangeImage?
    }

    /// `nil` for a call of the session's own agent.
    let agentID: String?
    /// The task the delegated agent is bound to, from the agent's record.
    let taskID: String?
    /// The graph of ``taskID``: the same ID in two graphs is not one task.
    let taskGraphID: String?
    let callID: String
    let changes: [Change]

    init(
        agentID: String?,
        taskID: String?,
        taskGraphID: String? = nil,
        callID: String,
        fileChanges: [OperationFileChange],
        workingDirectory: URL
    ) {
        self.agentID = agentID
        self.taskID = taskID
        self.taskGraphID = taskGraphID
        self.callID = callID
        changes = fileChanges.compactMap { change in
            guard !change.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let path = FileChangeArtifactMapper.absolutePath(for: change.path, workingDirectory: workingDirectory)
            // A local write records the whole replaced and written text, and
            // an explanation or a compact diff whenever it cannot.
            guard change.explanation == nil, change.compactDiff == nil,
                  change.oldText != nil || change.newText != nil else {
                return Change(absolutePath: path, before: nil, after: nil)
            }
            return Change(
                absolutePath: path,
                before: change.oldText.map { .content(Data($0.utf8)) } ?? .absent,
                after: change.newText.map { .content(Data($0.utf8)) } ?? .absent
            )
        }
    }

    var authorDescription: String {
        switch (agentID, taskID) {
        case (nil, _): "the session's agent"
        case let (agentID?, taskID?): "agent \(agentID) of task \(taskID)"
        case let (agentID?, nil): "agent \(agentID), bound to no task"
        }
    }
}
