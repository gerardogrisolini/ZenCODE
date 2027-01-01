//
//  ZenCronSessionTests.swift
//  ZenCODECoreTests
//

#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import ZenCODERuntime

/// A run that cron starts moves into the login session of the user. launchd is
/// replaced by a thread, and `zen` by the shell: no test starts a job.
struct ZenCronSessionTests {
    @Test(arguments: [
        (["/bin/sh", "/usr/sbin/cron", "/usr/sbin/cron", "/sbin/launchd"], true),
        // A line that still runs ZenCRON.
        (["/Users/me/.zencode/bin/ZenCRON", "/usr/sbin/cron", "/sbin/launchd"], true),
        (["/bin/zsh", "/usr/bin/login", "/Applications/cron.app/Contents/MacOS/cron", "/sbin/launchd"], false),
        (["/bin/bash", "/bin/zsh", "/usr/libexec/sshd-session", "/usr/sbin/sshd", "/sbin/launchd"], false),
        // `/cron run`, and the run in the session itself.
        (["/bin/sh", "/usr/local/bin/zen", "/bin/zsh", "/sbin/launchd"], false),
        (["/usr/local/bin/zen", "/sbin/launchd"], false)
    ])
    func onlyARunThatDescendsFromCronMoves(ancestors: [String], moves: Bool) {
        for mode in [AgentRunMode.headless, .telegram] {
            #expect(ZenCronSession.isNeeded(runMode: mode, hasInteractiveTerminal: false, ancestors: ancestors) == moves)
        }
        // The chat in a terminal never does: the terminal could not follow it.
        #expect(!ZenCronSession.isNeeded(runMode: .tui, hasInteractiveTerminal: true, ancestors: ancestors))
    }

    /// The parents of `cron` and `login` belong to root: the walk must pass them.
    @Test
    func theAncestorsReachLaunchd() {
        #expect(ZenCronSession.ancestorExecutables().last == "/sbin/launchd")
    }

    @Test(arguments: [
        ("exit 7", ZenCronSession.Ending.exited(7)),
        ("exit 0", .exited(0)),
        ("kill -TERM $$", .signaled(SIGTERM))
    ])
    func theRunGetsWhatCronGaveAndReportsHowItEnded(command: String, ending: ZenCronSession.Ending) throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let input = Pipe(), output = Pipe(), errors = Pipe()
        try input.fileHandleForWriting.write(contentsOf: Data([0, 0xFF, 0x0A]))
        try input.fileHandleForWriting.close()

        let result = try ZenCronSession.run(
            executable: "/bin/sh",
            arguments: ["-c", "cat; printf '%s|%s|%s' \"$MAILTO\" \"$1\" \"$PWD\"; printf '\\377err' >&2; \(command)", "sh", "it's\n100% è"],
            environment: ["MAILTO": "me@example.com"],
            workingDirectory: "/usr/share",
            streams: [
                input.fileHandleForReading, output.fileHandleForWriting, errors.fileHandleForWriting
            ].map(\.fileDescriptor),
            forwardedSignals: [],
            launchd: directory.launchd(sessionExists: true)
        )
        try output.fileHandleForWriting.close()
        try errors.fileHandleForWriting.close()

        #expect(result == ending)
        #expect(try output.fileHandleForReading.readToEnd()
            == Data([0, 0xFF, 0x0A]) + Data("me@example.com|it's\n100% è|/usr/share".utf8))
        #expect(try errors.fileHandleForReading.readToEnd() == Data([0xFF]) + Data("err".utf8))
        #expect(directory.isEmpty)
    }

    @Test
    func withoutASessionNothingStarts() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        #expect(throws: ZenCronSessionError.noSession) {
            try ZenCronSession.run(
                executable: "/bin/sh",
                arguments: ["-c", "touch '\(directory.url.path)/started'"],
                forwardedSignals: [],
                launchd: directory.launchd(sessionExists: false)
            )
        }
        #expect(directory.isEmpty)
    }

    /// A sandboxed command can write the temporary directories, not this one.
    @Test
    func theFilesOfARunAreInTheSupportDirectory() {
        let support = AppStorageDirectory.appSupportDirectoryURL().path
        #expect(ZenCronLaunchd.system.directory.path.hasPrefix(support + "/"))
    }

    private struct TemporaryDirectory {
        /// Short, for the name of the socket.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zct-\(UUID().uuidString.prefix(8))", isDirectory: true)

        init() throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }

        var isEmpty: Bool {
            (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.isEmpty == true
        }

        func remove() {
            try? FileManager.default.removeItem(at: url)
        }

        func launchd(sessionExists: Bool) -> ZenCronLaunchd {
            var launchd = ZenCronLaunchd(
                labelPrefix: "test.",
                directory: url,
                sessionExists: { sessionExists },
                start: { _ in },
                remove: { _ in }
            )
            launchd.start = { [launchd] job in
                let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: job), format: nil)
                let arguments = try #require((plist as? [String: Any])?["ProgramArguments"] as? [String])
                let socketPath = try #require(ZenCronSessionHost.socketPath(in: arguments))
                Thread.detachNewThread {
                    _ = ZenCronSessionHost.run(
                        socketPath: socketPath,
                        executable: arguments[0],
                        handledSignals: [],
                        launchd: launchd
                    )
                }
            }
            return launchd
        }
    }
}
#endif
