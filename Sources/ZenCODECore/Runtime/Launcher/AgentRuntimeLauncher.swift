//
//  AgentRuntimeLauncher.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

/// Shared entry points for launching ZenCODE terminal, Telegram, and ACP runtimes.
public enum AgentRuntimeLauncher {
    /// Runs one non-interactive turn. Legacy headless mode writes only the final
    /// assistant text; JSONL mode writes the approved lifecycle records. The
    /// sinks receive that output instead of standard output (nil prints it).
    @ChatSessionActor
    public static func runHeadless(
        configuration: AgentConfiguration,
        prompt: String,
        permissionAuthorizer: LocalExecPermissionAuthorizer,
        backendFactory: AgentRuntimeBackendFactory? = nil,
        jsonlSink: ZenCODEHeadlessJSONLWriter.Sink? = nil,
        textSink: ZenCODEHeadlessRunner.TextSink? = nil
    ) async throws {
        try await ZenCODEHeadlessRunner.run(
            configuration: configuration,
            prompt: prompt,
            permissionAuthorizer: permissionAuthorizer,
            backendFactory: backendFactory,
            jsonlSink: jsonlSink,
            textSink: textSink
        )
    }

    /// Runs one terminal-chat lifecycle. The caller owns the supplied runner,
    /// or the host whose runner it is. With `sessionHost` the terminal opens
    /// its slot there and the caller shuts the host down
    /// (``ChatSessionHost/shutdown()``); `sessionRunner`
    /// is then ignored, as the host's runner is the terminal's. Without a host
    /// the terminal builds one over `sessionRunner`, or over a new runner.
    @ChatSessionActor
    public static func runTerminalChat(
        configuration: AgentConfiguration,
        stdinIsTerminal: Bool,
        sessionRunner: AgentCoreSessionRunner? = nil,
        sessionHost: ChatSessionHost? = nil,
        permissionAuthorizer: LocalExecPermissionAuthorizer? = nil
    ) async throws {
        let terminal = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: stdinIsTerminal,
            sessionRunner: sessionRunner,
            sessionHost: sessionHost,
            permissionAuthorizer: permissionAuthorizer
        )
        try await terminal.run()
    }

    /// ``runTerminalChat(configuration:stdinIsTerminal:sessionRunner:sessionHost:permissionAuthorizer:)``
    /// for the terminal chat of `zen`. `sessionTools`, if any, is the host of the
    /// `sessions.*` tools that the runner of `sessionHost` was built with.
    @ChatSessionActor
    static func runTerminalChat(
        configuration: AgentConfiguration,
        stdinIsTerminal: Bool,
        sessionHost: ChatSessionHost,
        permissionAuthorizer: LocalExecPermissionAuthorizer,
        sessionTools: TerminalSessionTools?
    ) async throws {
        let terminal = TerminalChat(
            configuration: configuration,
            stdinIsTerminal: stdinIsTerminal,
            sessionHost: sessionHost,
            permissionAuthorizer: permissionAuthorizer,
            sessionTools: sessionTools
        )
        try await terminal.run()
    }

    /// Runs the session of `zen --telegram` in this process: no TUI, the slot
    /// driven only by the linked Telegram chat, a timestamped log on the
    /// preserved standard error, and nothing on standard output, until
    /// SIGTERM or SIGINT stops it (see `ZenCODETelegramRunner`). Returns the
    /// exit status: 0 after a stop, 1 when the startup or the link to
    /// Telegram failed, which the log tells.
    public static func runTelegram(
        configuration: AgentConfiguration,
        backendFactory: AgentRuntimeBackendFactory? = nil
    ) async -> Int32 {
        await ZenCODETelegramRunner.runProcess(
            configuration: configuration,
            backendFactory: backendFactory
        )
    }

    /// Reads ACP requests from standard input and shuts down the bridge when input ends.
    public static func runACP(
        configuration: AgentConfiguration,
        backendFactory: AgentRuntimeBackendFactory? = nil,
        setupRequired: Bool = false
    ) async {
        // Before the first write: a client that closes the transport must make
        // our answers fail with `EPIPE` (which `ACPWriter` drops) instead of
        // raising `SIGPIPE`, whose default action kills the process before
        // `shutdown()` can run. Feature processes and MCP servers install the
        // same disposition, but only once one of them starts.
        SystemCrontabClient.suppressSIGPIPE(on: AgentOutput.standardOutput)
        // stdout belongs to the ACP stream: the handle below keeps it, and the
        // inherited descriptor is redirected so a feature process, an
        // in-process engine, or any future spawn cannot write into the
        // JSON-RPC messages the client parses.
        AgentOutput.silenceInheritedStandardOutput()
        let writer = ACPWriter()
        let bridge = ZenCODEACPBridge(
            configuration: configuration,
            writer: writer,
            backendFactory: backendFactory,
            setupRequired: setupRequired
        )
        await bridge.serve(acpLineStream(reader: StdioLineReader()))
    }

    /// Produces ACP input lines without running the blocking stdin read on a
    /// Swift concurrency worker.
    ///
    /// The producer task itself only awaits ``readACPLineOffCooperativePool``.
    /// That bridge runs the `poll`/`read` transaction on its dedicated Dispatch
    /// queue and signals its token when this stream is terminated. Consequently,
    /// cancellation cannot leave a producer task parked on the cooperative pool
    /// or prevent the reader from finishing after EOF.
    static func acpLineStream(reader: StdioLineReader) -> AsyncStream<String> {
        AsyncStream { continuation in
            let task = Task(name: "ZenCODE.ACP.stdin-reader") {
                while let line = await readACPLineOffCooperativePool(reader: reader) {
                    continuation.yield(line)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Performs one cancellation-aware stdin read on the Dispatch-backed
    /// blocking-read bridge shared with terminal input.
    ///
    /// This intentionally passes the bridge token into `StdioLineReader`: task
    /// cancellation is not visible from the dedicated Dispatch queue, so the
    /// poll loop must receive the token explicitly to release that thread.
    static func readACPLineOffCooperativePool(reader: StdioLineReader) async -> String? {
        await TerminalBlockingRead.run { token in
            reader.readLine(shouldCancel: token.isCancelled)
        }
    }
}
