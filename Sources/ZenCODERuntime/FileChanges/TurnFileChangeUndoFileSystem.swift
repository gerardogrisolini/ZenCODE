//
//  TurnFileChangeUndoFileSystem.swift
//  ZenCODE
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
// MemberImportVisibility credits the C struct `stat` (`stat()`, `st_mode`,
// `st_dev`, `st_ino`) to CoreFoundation or to CDispatch, whichever the compiler
// reaches first, and that changes with the build configuration: import both.
import CoreFoundation
import CDispatch
import Glibc
#endif

/// The result of applying a ``TurnFileChangeUndoPlan``.
package enum TurnFileChangeUndoResult: Sendable, Equatable {
    /// Every file of the plan was restored.
    case reverted(TurnFileChangeUndoPlan)
    /// Nothing was written.
    case refused(TurnFileChangeUndoRefusal)
    /// Writing stopped at `failedPath`: the files of `revertedPaths` had been
    /// restored, the file that failed and those of `keptPaths` were left as
    /// they are. Nothing is rolled back.
    case incomplete(revertedPaths: [String], failedPath: String, reason: String, keptPaths: [String])

    package var description: String {
        switch self {
        case let .reverted(plan):
            let paths = plan.files.map(\.path).joined(separator: ", ")
            return "Reverted file changes: \(paths)."
        case let .refused(refusal):
            return refusal.localizedDescription
        case let .incomplete(revertedPaths, failedPath, reason, keptPaths):
            var lines = ["Undo stopped at \(failedPath): \(reason)."]
            if !revertedPaths.isEmpty { lines.append("Reverted: \(revertedPaths.joined(separator: ", ")).") }
            if !keptPaths.isEmpty { lines.append("Left unchanged: \(keptPaths.joined(separator: ", ")).") }
            return lines.joined(separator: "\n")
        }
    }
}

extension TurnFileChangeUndoPlan {
    /// Reads every file of the plan and writes nothing: `nil` when each one
    /// is a regular file (or absent) inside the working directory, reached
    /// without a symbolic link, exactly as the newest reverted change left it.
    func verify(workspaceRoot: String) -> TurnFileChangeUndoRefusal? {
        var unsafe: [String] = []
        var conflicts: [String] = []
        for file in files {
            switch TurnFileChangeUndoFileSystem.state(atPath: file.absolutePath, workspaceRoot: workspaceRoot) {
            case let .failure(failure):
                unsafe.append("\(file.path): \(failure.description)")
            case let .success(state):
                if let mismatch = file.mismatch(with: state) {
                    conflicts.append("\(file.path): \(mismatch)")
                }
            }
        }
        if !unsafe.isEmpty { return .init(.unsafePath, details: unsafe + conflicts) }
        if !conflicts.isEmpty { return .init(.conflict, details: conflicts) }
        return nil
    }

    /// Verifies every file, then restores them one by one, reading each file
    /// again right before writing it. A file that no longer matches stops the
    /// undo there: what was restored stays restored, nothing else is written.
    /// Returns the result and the history entries of the restored files.
    func apply(
        workspaceRoot: String
    ) -> (result: TurnFileChangeUndoResult, revertedKeys: [TurnFileChangeUndoHistory.EntryKey]) {
        if let refusal = verify(workspaceRoot: workspaceRoot) {
            return (.refused(refusal), [])
        }
        var reverted: [File] = []
        for (index, file) in files.enumerated() {
            do {
                try TurnFileChangeUndoFileSystem.revert(file, workspaceRoot: workspaceRoot)
                reverted.append(file)
            } catch {
                let failure = error as? TurnFileChangeUndoFileSystem.Failure
                let reason = failure?.description ?? error.localizedDescription
                if reverted.isEmpty, let failure, failure.isRefusal {
                    return (.refused(.init(failure.reason, details: ["\(file.path): \(reason)"])), [])
                }
                return (
                    .incomplete(
                        revertedPaths: reverted.map(\.path),
                        failedPath: file.path,
                        reason: reason,
                        keptPaths: files[(index + 1)...].map(\.path)
                    ),
                    reverted.flatMap(\.keys)
                )
            }
        }
        return (.reverted(self), reverted.flatMap(\.keys))
    }
}

extension TurnFileChangeUndoPlan.File {
    /// Why `state` is not the image the newest reverted change left; `nil`
    /// when it is.
    func mismatch(with state: TurnFileChangeUndoFileSystem.State) -> String? {
        switch state {
        case .absent:
            return expectedImage.exists ? "it no longer exists" : nil
        case let .regular(data, _):
            guard expectedImage.exists else { return "it exists again" }
            return TurnFileChangeImage.content(data) == expectedImage
                ? nil
                : "its content changed after the tracked change"
        }
    }
}

/// The file operations of selective undo, confined to the working directory:
/// no path outside it or in `.git`, no symbolic link on the way, only regular
/// files, a replacement renamed over a file only after reading it again, and
/// an exclusive, owner-only create when a deleted file comes back. It never
/// runs Git, so the index is untouched.
enum TurnFileChangeUndoFileSystem {
    enum State: Equatable {
        case absent
        case regular(Data, mode: mode_t)
    }

    struct Failure: Error, Equatable {
        let description: String
        /// The refusal this is when nothing was written yet; `nil` for an I/O failure.
        var refusalReason: TurnFileChangeUndoRefusal.Reason?

        var isRefusal: Bool { refusalReason != nil }
        var reason: TurnFileChangeUndoRefusal.Reason { refusalReason ?? .conflict }

        static func unsafe(_ description: String) -> Failure {
            Failure(description: description, refusalReason: .unsafePath)
        }

        static func conflict(_ description: String) -> Failure {
            Failure(description: description, refusalReason: .conflict)
        }

        static func posix(_ action: String, _ code: Int32 = errno) -> Failure {
            Failure(description: "\(action) failed: \(String(cString: strerror(code)))", refusalReason: nil)
        }
    }

    /// Why `absolutePath` is not a path undo may write, from the text alone:
    /// it must be strictly inside `workspaceRoot`, normalized, and outside any
    /// `.git` directory or file.
    static func lexicalProblem(absolutePath: String, workspaceRoot: String) -> String? {
        guard let components = relativeComponents(of: absolutePath, workspaceRoot: workspaceRoot) else {
            return "outside the working directory"
        }
        if components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            return "not a normalized path"
        }
        if components.contains(where: { $0.lowercased() == ".git" }) {
            return "inside Git metadata (.git)"
        }
        return nil
    }

    /// The components of `absolutePath` below `workspaceRoot`; `nil` when it
    /// is not strictly below it.
    static func relativeComponents(of absolutePath: String, workspaceRoot: String) -> [String]? {
        let root = URL(fileURLWithPath: workspaceRoot).standardizedFileURL.path
        let prefix = root == "/" ? "/" : root + "/"
        guard absolutePath.hasPrefix(prefix), absolutePath.count > prefix.count,
              URL(fileURLWithPath: absolutePath).standardizedFileURL.path == absolutePath else { return nil }
        return absolutePath.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
    }

    /// The state of the file at `absolutePath`, read without following a
    /// symbolic link; a failure when the path is not one undo may write.
    static func state(atPath absolutePath: String, workspaceRoot: String) -> Result<State, Failure> {
        if let problem = lexicalProblem(absolutePath: absolutePath, workspaceRoot: workspaceRoot) {
            return .failure(.unsafe(problem))
        }
        if let problem = ancestorProblem(absolutePath: absolutePath, workspaceRoot: workspaceRoot) {
            return .failure(.unsafe(problem))
        }
        var info = stat()
        guard lstat(absolutePath, &info) == 0 else {
            let code = errno
            return code == ENOENT ? .success(.absent) : .failure(.unsafe("it cannot be inspected (\(String(cString: strerror(code))))"))
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            break
        case S_IFLNK:
            return .failure(.unsafe("it is a symbolic link"))
        default:
            return .failure(.unsafe("it is not a regular file"))
        }
        let descriptor = open(absolutePath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            return .failure(.unsafe("it cannot be read (\(String(cString: strerror(errno))))"))
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, (opened.st_mode & S_IFMT) == S_IFREG,
              opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
            return .failure(.conflict("it was replaced while being read"))
        }
        do {
            let data = try handle.readToEnd() ?? Data()
            return .success(.regular(data, mode: opened.st_mode & 0o7777))
        } catch {
            return .failure(.unsafe("it cannot be read (\(error.localizedDescription))"))
        }
    }

    /// Why a directory between `workspaceRoot` and the file is unsafe: a
    /// symbolic link or not a directory. Missing directories are not a problem.
    static func ancestorProblem(absolutePath: String, workspaceRoot: String) -> String? {
        guard let components = relativeComponents(of: absolutePath, workspaceRoot: workspaceRoot) else {
            return "outside the working directory"
        }
        var current = URL(fileURLWithPath: workspaceRoot).standardizedFileURL.path
        for component in components.dropLast() {
            current = current == "/" ? "/" + component : current + "/" + component
            var info = stat()
            guard lstat(current, &info) == 0 else {
                return errno == ENOENT ? nil : "a parent directory cannot be inspected"
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                continue
            case S_IFLNK:
                return "a parent directory is a symbolic link"
            default:
                return "a parent path is not a directory"
            }
        }
        return nil
    }

    /// Restores one file of a plan after reading it again: it must still be
    /// exactly as the newest reverted change left it.
    static func revert(_ file: TurnFileChangeUndoPlan.File, workspaceRoot: String) throws {
        let current = try state(atPath: file.absolutePath, workspaceRoot: workspaceRoot).get()
        if let mismatch = file.mismatch(with: current) {
            throw Failure.conflict(mismatch)
        }
        switch (file.action, current) {
        case (.none, _):
            return
        case (.remove, .regular):
            guard unlink(file.absolutePath) == 0 else { throw Failure.posix("Removing the file") }
        case let (.restore, .regular(_, mode)):
            guard let data = file.restoredData else { throw Failure.conflict("no content to restore") }
            try replace(file, with: data, mode: mode, workspaceRoot: workspaceRoot)
        case (.recreate, .absent):
            guard let data = file.restoredData else { throw Failure.conflict("no content to restore") }
            try create(file.absolutePath, with: data, workspaceRoot: workspaceRoot)
        default:
            throw Failure.conflict("its state does not match the planned undo")
        }
    }

    /// Writes `data` to a new file beside the file, reads the file once more,
    /// and only while it is still as the change left it renames the new file
    /// over it, which replaces the directory entry and never follows a link.
    private static func replace(
        _ file: TurnFileChangeUndoPlan.File,
        with data: Data,
        mode: mode_t,
        workspaceRoot: String
    ) throws {
        let path = file.absolutePath
        let directory = (path as NSString).deletingLastPathComponent
        let temporary = directory + "/.zencode-undo-\(UUID().uuidString)"
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.posix("Creating the restored file") }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            guard fchmod(descriptor, mode) == 0 else { throw Failure.posix("Setting the file mode") }
            try handle.close()
            let current = try state(atPath: path, workspaceRoot: workspaceRoot).get()
            if let mismatch = file.mismatch(with: current) {
                throw Failure.conflict(mismatch)
            }
        } catch {
            unlink(temporary)
            throw error
        }
        guard rename(temporary, path) == 0 else {
            let code = errno
            unlink(temporary)
            throw Failure.posix("Replacing the file", code)
        }
    }

    /// Creates the missing parent directories, then the file itself, only if
    /// nothing exists at `path`. The original mode of a deleted file is not
    /// tracked: the file is created readable and writable by its owner only.
    private static func create(_ path: String, with data: Data, workspaceRoot: String) throws {
        guard let components = relativeComponents(of: path, workspaceRoot: workspaceRoot) else {
            throw Failure.unsafe("outside the working directory")
        }
        var current = URL(fileURLWithPath: workspaceRoot).standardizedFileURL.path
        for component in components.dropLast() {
            current = current == "/" ? "/" + component : current + "/" + component
            if mkdir(current, 0o755) != 0, errno != EEXIST {
                throw Failure.posix("Creating the directory \(component)")
            }
            var info = stat()
            guard lstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                throw Failure.unsafe("a parent path is not a directory")
            }
        }
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            let code = errno
            if code == EEXIST { throw Failure.conflict("it exists again") }
            throw Failure.posix("Creating the file", code)
        }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            unlink(path)
            throw error
        }
    }
}
