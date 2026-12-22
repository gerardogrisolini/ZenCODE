//
//  ZenCRONHostTests+Shell.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization
import Testing

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension ZenCRONHostTests {
    // MARK: (g) Run by a shell, as cron does

    @Test func shellRunsTheHostByAbsolutePathAndTheHostFindsZenOnPATH() async throws {
        // Builtins only in the fake zen, so nothing else is needed on PATH.
        let fixture = try HostFixture.make(zen: """
        #!/bin/sh
        printf '[%s]\\n' "$@" > "${0%/*}/args.txt"
        exit 5
        """)
        defer { fixture.remove() }

        // cron runs `/bin/sh -c '<command>'` with the PATH of the ZenCODE block
        // of the crontab. The command names ZenCRON by absolute path: its own
        // directory is not on PATH, and neither is anything next to it.
        let hostDirectory = fixture.hostURL.deletingLastPathComponent().path
        let path = "\(fixture.zenDirectory.path):/usr/bin:/bin"
        try #require(!path.split(separator: ":").contains(where: { $0 == hostDirectory }))

        let host = try await HostProcess(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "'\(fixture.hostURL.path)' a b"],
            environment: ["PATH": path],
            standardInput: nil,
            outputDirectory: fixture.root
        )
        try await host.waitForExit(timeout: Self.timeout)
        let result = host.result()

        #expect(result.reason == .exit)
        #expect(result.status == 5)
        #expect(fixture.read("args.txt") == "[a]\n[b]\n")
    }
}
