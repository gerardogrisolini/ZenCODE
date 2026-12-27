//
//  ZenAppLog.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The log of the app that runs from its bundle, where macOS starts it without
//  a terminal: its standard output and error.
//

import Darwin
import Foundation
import ZenCODECore

/// Sends the output of the app to `<support>/app/ZenCODE.log`.
enum ZenAppLog {
    /// The log. Keep in sync with `ZenAppInstallation.Layout.logFile` of
    /// ZenCODECore (`Sources/ZenCODERuntime/Support/App/ZenAppInstallation.swift`).
    static var fileURL: URL {
        AppStorageDirectory.appSupportDirectoryURL()
            .appending(path: "app", directoryHint: .isDirectory)
            .appending(path: "ZenCODE.log", directoryHint: .notDirectory)
    }

    /// Sends standard output and error to ``fileURL``, emptied first and
    /// readable by the user alone, since the output can quote their work. On a
    /// failure, reported on standard error, they stay as they are.
    static func redirectStandardOutput() {
        let file = fileURL
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            report(error.localizedDescription)
            return
        }
        let permissions: mode_t = 0o600
        let descriptor = open(
            file.path,
            O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_NOFOLLOW | O_CLOEXEC,
            permissions
        )
        guard descriptor >= 0 else {
            report(String(cString: strerror(errno)))
            return
        }
        defer {
            if descriptor > STDERR_FILENO {
                close(descriptor)
            }
        }
        // A log that existed already keeps its permissions when it is opened.
        guard fchmod(descriptor, permissions) == 0,
              dup2(descriptor, STDOUT_FILENO) >= 0,
              dup2(descriptor, STDERR_FILENO) >= 0 else {
            report(String(cString: strerror(errno)))
            return
        }
    }

    private static func report(_ reason: String) {
        let line = "ZenCODE: cannot write the log \(fileURL.path): \(reason)\n"
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
    }
}
