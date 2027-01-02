//
//  TerminalSignalRestorationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//

#if os(Linux)
import Glibc
import Testing
@testable import ZenCODECore

/// libdispatch installs its handler only for the first source of a signal: a
/// later installation must not leave the terminating signals ignored.
struct TerminalSignalRestorationTests {
    /// No signal is sent: only the dispositions are read. A signal the test
    /// process inherited as ignored stays ignored, so it is not checked.
    @Test
    func aSecondInstallationDoesNotLeaveTheSignalsIgnored() {
        let handled = TerminalSignalRestoration.terminatingSignals.filter { !isIgnored($0) }

        let uninstallFirst = TerminalSignalRestoration.installDispatchHandlers { _ in }
        // libdispatch installs its handler asynchronously, on its manager thread.
        let deadline = ContinuousClock.now + .seconds(10)
        while handled.contains(where: isIgnored), ContinuousClock.now < deadline {
            usleep(1_000)
        }
        uninstallFirst()

        let uninstallSecond = TerminalSignalRestoration.installDispatchHandlers { _ in }
        defer { uninstallSecond() }
        for signalNumber in handled {
            #expect(!isIgnored(signalNumber), "signal \(signalNumber) is ignored")
        }
    }

    private func isIgnored(_ signalNumber: Int32) -> Bool {
        var action = sigaction()
        _ = sigaction(signalNumber, nil, &action)
        return unsafeBitCast(action.__sigaction_handler.sa_handler, to: Int.self)
            == unsafeBitCast(SIG_IGN, to: Int.self)
    }
}
#endif
