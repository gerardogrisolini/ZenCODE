//
//  SessionLinkFolder.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The private folder of an invitation, with the socket in it.
//

import Foundation
import NIOCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
// MemberImportVisibility credits the C struct `stat` to CoreFoundation or to
// CDispatch depending on the build configuration: import both.
import CoreFoundation
import CDispatch
import Glibc
#endif

/// `<support directory>/links/zen-link-<pid>-<random>`, which only the user can
/// open. The sandbox of the commands can write the temporary directories, not
/// the support directory. The names are short because the path of a socket is
/// limited.
struct SessionLinkFolder: Sendable {
    private static let namePrefix = "zen-link-"
    private static let socketName = "s"

    private let path: String

    var socketPath: String { path + "/" + Self.socketName }

    /// Holds the folders of the invitations.
    private static var basePath: String {
        AppStorageDirectory.appSupportDirectoryURL().appendingPathComponent("links").path
    }

    /// Creates a folder for this process, whose socket path fits an address.
    init() throws {
        try FileManager.default.createDirectory(
            atPath: Self.basePath, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let template = Self.basePath + "/\(Self.namePrefix)\(getpid())-XXXXXX"
        var characters = Array(template.utf8CString)
        let created = characters.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.flatMap { mkdtemp($0) }.map { String(cString: $0) }
        }
        guard let created else {
            throw SessionLinkError.systemCall("mkdtemp", errno)
        }
        path = created
        // NIO's limit, which is that of macOS, on every platform.
        guard (try? SocketAddress(unixDomainSocketPath: socketPath)) != nil else {
            let tooLong = SessionLinkError.socketPathTooLong(socketPath)
            remove()
            throw tooLong
        }
    }

    private init(path: String) {
        self.path = path
    }

    /// Removes what an invitation creates, and nothing else.
    func remove() {
        unlink(socketPath)
        rmdir(path)
    }

    /// Removes the folders that processes of the user ended without removing.
    static func removeLeftovers() {
        let basePath = Self.basePath
        let names = (try? FileManager.default.contentsOfDirectory(atPath: basePath)) ?? []
        for name in names where name.hasPrefix(namePrefix) {
            guard let processID = name.dropFirst(namePrefix.count).split(separator: "-").first.flatMap({ pid_t($0) }),
                  processID > 0,
                  kill(processID, 0) != 0,
                  errno == ESRCH else {
                continue
            }
            let folder = SessionLinkFolder(path: basePath + "/" + name)
            if ownFolderMode(folder.path) != nil {
                folder.remove()
            }
        }
    }

    /// Throws unless the folder of the socket at `socketPath` is a real folder
    /// of the user that nobody else can open.
    static func requirePrivate(socketPath: String) throws {
        let folder = (socketPath as NSString).deletingLastPathComponent
        var information = stat()
        guard lstat(folder, &information) == 0 else {
            throw SessionLinkError.unreachable(socketPath)
        }
        guard let mode = ownFolderMode(folder), mode & (S_IRWXG | S_IRWXO) == 0 else {
            throw SessionLinkError.unsafeFolder(folder)
        }
    }

    /// The mode of the folder at `path` when it is a folder, not a link to one,
    /// of the effective user.
    private static func ownFolderMode(_ path: String) -> mode_t? {
        var information = stat()
        guard lstat(path, &information) == 0,
              information.st_mode & S_IFMT == S_IFDIR,
              information.st_uid == geteuid() else {
            return nil
        }
        return information.st_mode
    }
}
