//
//  ZenLiveBridgeFolder.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The private folder of a Live bridge: the link that starts the feature and
//  the socket it calls the app on.
//

import Darwin
import Foundation

/// `<temporary>/zen-live-<pid>-<random>`, which only the user can open. The
/// names are short because macOS limits the path of a socket to 103 bytes.
struct ZenLiveBridgeFolder: Sendable {
    private static let namePrefix = "zen-live-"
    /// The name the feature shows in the list of the processes.
    private static let linkName = "live-sessions"
    private static let socketName = "s"

    private let path: String

    var linkPath: String { path + "/" + Self.linkName }
    var socketPath: String { path + "/" + Self.socketName }

    /// Creates a folder for this process.
    init() throws {
        let template = FileManager.default.temporaryDirectory.path + "/\(Self.namePrefix)\(getpid())-XXXXXX"
        var characters = Array(template.utf8CString)
        let created = characters.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.flatMap { mkdtemp($0) }.map { String(cString: $0) }
        }
        guard let created else {
            throw ZenLiveBridgeError.systemCall("mkdtemp", errno)
        }
        path = created
    }

    /// The folder of the link at `linkPath`; `nil` when no bridge made such a
    /// link. It reads the names alone: a process started just before its folder
    /// was removed is still the feature, and must not open a second app.
    init?(linkPath: String) {
        let link = linkPath as NSString
        let folder = link.deletingLastPathComponent
        guard link.isAbsolutePath,
              link.lastPathComponent == Self.linkName,
              (folder as NSString).lastPathComponent.hasPrefix(Self.namePrefix) else {
            return nil
        }
        path = folder
    }

    private init(path: String) {
        self.path = path
    }

    /// Removes what a bridge creates, and nothing else.
    func remove() {
        unlink(linkPath)
        unlink(socketPath)
        rmdir(path)
    }

    /// Removes the folders of the user's processes that ended without doing it.
    static func removeLeftovers() {
        let temporaryPath = FileManager.default.temporaryDirectory.path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporaryPath)) ?? []
        for name in names where name.hasPrefix(namePrefix) {
            guard let processID = name.dropFirst(namePrefix.count).split(separator: "-").first.flatMap({ pid_t($0) }),
                  processID > 0,
                  kill(processID, 0) != 0,
                  errno == ESRCH else {
                continue
            }
            let folder = ZenLiveBridgeFolder(path: temporaryPath + "/" + name)
            var information = stat()
            guard lstat(folder.path, &information) == 0,
                  information.st_mode & S_IFMT == S_IFDIR,
                  information.st_uid == geteuid() else {
                continue
            }
            folder.remove()
        }
    }

    /// Passes `body` the address of the socket at `path`.
    static func withSocketAddress<Result>(
        _ path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
    ) throws -> Result {
        var address = sockaddr_un()
        // The path ends with a zero byte.
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ZenLiveBridgeError.socketPathTooLong(path)
        }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, size) }
        }
    }
}
