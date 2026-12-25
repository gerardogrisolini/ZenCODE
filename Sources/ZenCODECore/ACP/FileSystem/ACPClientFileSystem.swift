//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation
import ToolCore
import ZenCODERuntime

/// ACP owns the RPCs; the neutral runtime sees only transient text operations.
/// A client read is not an atomic snapshot of a later client write. We serialize
/// our own edits, recheck the preimage and verify the acknowledged result, but
/// cannot lock out external editor changes between requests.
final class ACPClientFileSystem: Sendable {
    let canRead: Bool
    let canWrite: Bool
    private let writer: ACPWriter
    private let timeout: Duration = .seconds(30)
    // Reuse the cancellation-aware keyed FIFO, with absolute paths as lease keys.
    private let fileLeases = AgentSessionTurnLease()

    init(writer: ACPWriter, canRead: Bool, canWrite: Bool) {
        self.writer = writer
        self.canRead = canRead
        self.canWrite = canWrite
    }

    static func negotiated(writer: ACPWriter, params: [String: Any]) -> ACPClientFileSystem? {
        // JSONValue preserves the boolean wire type (NSNumber/`as? Bool` does not).
        guard let data = try? JSONSerialization.data(withJSONObject: params),
            let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return nil }
        let fs = value.objectValue?["clientCapabilities"]?.objectValue?["fs"]?.objectValue
        let read = fs?["readTextFile"] == .bool(true)
        let write = fs?["writeTextFile"] == .bool(true)
        guard read || write else { return nil }
        return .init(writer: writer, canRead: read, canWrite: write)
    }

    /// The operations of the session `sessionID`. `requester`, when there is one,
    /// names the session of whoever starts an operation, in its task: a delegated
    /// agent uses the files of the session that created it.
    func access(
        sessionID rootSessionID: String,
        requester: (@Sendable () async -> String)? = nil,
        isValid: @escaping @Sendable () async -> Bool
    ) -> ClientTextFileSystem {
        let read: ClientTextFileSystem.Read = { path in
            let sessionID = await requester?() ?? rootSessionID
            return try await self.read(path, sessionID: sessionID, isValid: isValid)
        }
        let write: ClientTextFileSystem.Write = { path, contents in
            let sessionID = await requester?() ?? rootSessionID
            try await self.fileLeases.withLease(sessionID: path.standardizedFileURL.path) {
                var before: String?
                var fileIsNew = false
                if self.canRead {
                    do {
                        before = try await self.read(path, sessionID: sessionID, isValid: isValid)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as ACPFileSystemTimeout {
                        throw error
                    } catch let error as ACPClientError where error.isResourceNotFound {
                        // ACP does not standardize a missing-file error code, but
                        // the client's `-32002` says the path is not there: the
                        // write creates it, and the diff is the whole content.
                        fileIsNew = true
                    } catch {
                        // A failed read is unknown, never evidence of absence.
                    }
                }
                try await self.commit(
                    contents, before: before, fileIsNew: fileIsNew, path: path,
                    sessionID: sessionID, isValid: isValid)
            }
        }
        let edit: ClientTextFileSystem.Edit = { path, transform in
            let sessionID = await requester?() ?? rootSessionID
            return try await self.fileLeases.withLease(sessionID: path.standardizedFileURL.path) {
                let before = try await self.read(path, sessionID: sessionID, isValid: isValid)
                let after = try transform(before)
                try await self.commit(
                    after, before: before, path: path,
                    sessionID: sessionID, isValid: isValid)
                return (before, after)
            }
        }
        return ClientTextFileSystem(
            read: canRead ? read : nil,
            write: canWrite ? write : nil,
            edit: canRead && canWrite ? edit : nil
        )
    }

    private func read(
        _ path: URL, sessionID: String,
        isValid: @escaping @Sendable () async -> Bool
    ) async throws -> String {
        let result = try await request(
            "fs/read_text_file", path: path, sessionID: sessionID,
            isValid: isValid)
        guard case .string(let contents)? = result?.objectValue?["content"] else {
            throw ACPError.internalError("ACP client returned invalid text file content.")
        }
        return contents
    }

    private func commit(
        _ contents: String, before: String?, fileIsNew: Bool = false, path: URL, sessionID: String,
        isValid: @escaping @Sendable () async -> Bool
    ) async throws {
        if let before {
            let current = try await read(path, sessionID: sessionID, isValid: isValid)
            guard current.utf8.elementsEqual(before.utf8) else {
                throw ACPError.internalError(
                    "The client file changed before the write. Re-read it and retry; nothing was written.")
            }
        }
        let result = try await request(
            "fs/write_text_file", path: path, contents: contents,
            sessionID: sessionID, isValid: isValid)
        // ACP v1 acknowledges a write with `null` or with a `WriteTextFileResponse`
        // object, which may carry `_meta`: any object acknowledges the write.
        // Rejecting the object would report a successful write as failed and
        // invite a blind retry.
        guard result == .null || result?.objectValue != nil else {
            throw ACPError.internalError(
                "ACP client returned an invalid write acknowledgment; the file may have changed.")
        }
        // Once acknowledged, a failed verification must not misreport the write
        // as failed and invite a blind retry. Only the presentation degrades.
        var verified = false
        if canRead {
            do {
                let after = try await read(path, sessionID: sessionID, isValid: isValid)
                verified = after.utf8.elementsEqual(contents.utf8)
            } catch {
                verified = false
            }
        }
        guard let recorder = OperationFileChangeRecorder.current else { return }
        // A file the client did not have is new: the diff is the content the
        // write created, not an unknown previous text.
        if fileIsNew, verified, !contents.contains("\0") {
            recorder.record(
                .init(path: path.path, oldText: "", newText: contents)
            )
            return
        }
        guard let before, verified,
            !before.contains("\0"), !contents.contains("\0")
        else {
            recorder.record(
                .init(
                    path: path.path, oldText: nil, newText: nil,
                    explanation:
                        "Client write acknowledged. Diff unavailable: previous content is unknown, verification failed, or concurrent changes make the comparison uncertain."
                ))
            return
        }
        guard !before.utf8.elementsEqual(contents.utf8) else { return }
        recorder.record(.init(path: path.path, oldText: before, newText: contents))
    }

    private func request(
        _ method: String, path: URL, contents: String? = nil, sessionID: String,
        isValid: @escaping @Sendable () async -> Bool
    ) async throws -> JSONValue? {
        try Task.checkCancellation()
        guard await isValid() else { throw CancellationError() }
        let path = path.standardizedFileURL.path
        guard path.hasPrefix("/"), !path.contains("\0") else {
            throw ACPError.invalidParams("Client file path must be absolute and contain no NUL.")
        }
        var params: [String: JSONValue] = ["sessionId": .string(sessionID), "path": .string(path)]
        if let contents { params["content"] = .string(contents) }
        let payload = JSONValue.object(params)
        return try await withThrowingTaskGroup(of: Optional<JSONValue>.self) { group in
            group.addTask(name: "ACP client filesystem request") {
                try Task.checkCancellation()
                guard await isValid() else { throw CancellationError() }
                return try await self.writer.request(method: method, params: payload)
            }
            group.addTask(name: "ACP client filesystem timeout") {
                try await Task.sleep(for: self.timeout)
                throw ACPFileSystemTimeout()
            }
            defer { group.cancelAll() }
            let result = try await group.next()!
            try Task.checkCancellation()
            guard await isValid() else { throw CancellationError() }
            return result
        }
    }
}

private struct ACPFileSystemTimeout: LocalizedError {
    var errorDescription: String? {
        "ACP client filesystem request timed out. An already sent write may have completed; inspect the file before retrying."
    }
}

extension ZenCODEACPBridge {
    func canUseClientFileSystem(sessionID: String, epoch: UInt64) -> Bool {
        liveSession(id: sessionID, epoch: epoch) != nil
    }

    /// The text file system the client serves to the turns of incarnation
    /// `epoch` of `sessionID`, or `nil` when the client advertised no file
    /// system capability. It stays usable for as long as the incarnation is
    /// live, not only during one prompt: the editor's prompts and the turns of
    /// the slot's Telegram channel run inside it
    /// (`ClientTextFileSystem.$current`), so their writes reach the editor's
    /// buffers instead of the disk, and a request made after the session
    /// closed is cancelled.
    ///
    /// The delegated agents those turns create use it too. What one with a child
    /// session asks is a request of that session.
    func clientTextFileSystem(sessionID: String, epoch: UInt64) -> ClientTextFileSystem? {
        var requester: (@Sendable () async -> String)?
        if exposesChildSessions {
            requester = { [weak self] in
                await self?.fileRequestSessionID(sessionID: sessionID, epoch: epoch) ?? sessionID
            }
        }
        return clientFileSystem?.access(sessionID: sessionID, requester: requester) { [weak self] in
            await self?.canUseClientFileSystem(sessionID: sessionID, epoch: epoch) == true
        }
    }

    /// The session whose tool asks for a file in this task: the child session of
    /// the delegated agent whose turn runs it, announced when this returns, or
    /// `sessionID` for the session's own agent and for an agent without one.
    private func fileRequestSessionID(sessionID: String, epoch: UInt64) async -> String {
        guard let agentID = DelegatedAgentContext.agentID,
              let childID = await childSessionID(ofAgent: agentID, sessionID: sessionID, epoch: epoch) else {
            return sessionID
        }
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        return childID
    }
}
