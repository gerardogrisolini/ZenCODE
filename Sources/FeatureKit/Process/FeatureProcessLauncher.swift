//
//  FeatureProcessLauncher.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//

import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Starts `Foundation.Process` children.
public enum FeatureProcessLauncher {
    /// `process.run()` with a child that signals can stop.
    ///
    /// On Linux Foundation spawns with the signal mask of the calling thread,
    /// usually a libdispatch worker that blocks SIGTERM, SIGINT, SIGHUP and
    /// most others. They are unblocked on this thread for `run()` only. Keep
    /// this synchronous: a suspension could resume on another thread.
    ///
    /// SIGTTIN and SIGTTOU stay as this thread has them: a background command
    /// that reads `/dev/tty` must fail at once with EIO, not stop until its
    /// timeout.
    public static func run(_ process: Process) throws {
        #if os(Linux)
        var current = sigset_t()
        pthread_sigmask(SIG_SETMASK, nil, &current)
        var childMask = sigset_t()
        sigemptyset(&childMask)
        for terminalSignal in [SIGTTIN, SIGTTOU] where sigismember(&current, terminalSignal) == 1 {
            sigaddset(&childMask, terminalSignal)
        }
        var previous = sigset_t()
        let changed = pthread_sigmask(SIG_SETMASK, &childMask, &previous) == 0
        defer { if changed { pthread_sigmask(SIG_SETMASK, &previous, nil) } }
        #endif
        try process.run()
    }
}
