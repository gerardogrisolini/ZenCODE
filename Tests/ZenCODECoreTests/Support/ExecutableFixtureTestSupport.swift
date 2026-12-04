//
//  ExecutableFixtureTestSupport.swift
//  ZenCODE
//

import Foundation
import ZenCODERuntime

/// Writes executable script fixtures that a concurrently running test cannot
/// make unexecutable.
///
/// On Linux `execve` fails with `ETXTBSY` while any process holds the file
/// open for writing, and `Process.run()` reports that failure as
/// `NSCocoaErrorDomain` error 256. A fixture written by the test process is
/// exposed to it: a child that another test spawns while the write
/// descriptor is open inherits it and keeps it until its own `exec`, so the
/// fixture's first `exec` can land in that window. The contents are staged in
/// another file instead, and the executable itself is created by `/bin/cp`, a
/// separate process that never forks: no descriptor open for writing on the
/// executable exists in the test process, and none survives the copy.
enum ExecutableFixture {
    struct CopyError: Error, CustomStringConvertible {
        let exitCode: Int32
        let stderr: String

        var description: String {
            "/bin/cp exited with status \(exitCode): \(stderr)"
        }
    }

    static func write(_ contents: String, to url: URL) async throws {
        let stagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("executable-fixture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        try contents.write(to: stagingURL, atomically: false, encoding: .utf8)
        let result = try await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/cp"),
            arguments: [stagingURL.path, url.path],
            timeout: 30
        )
        guard result.exitCode == 0, !result.timedOut else {
            throw CopyError(exitCode: result.exitCode, stderr: result.stderr)
        }
        // `chmod` does not open the file, so it cannot leak a descriptor.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
