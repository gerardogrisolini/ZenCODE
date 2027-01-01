//
//  DirectToolExecutor+LocalExec.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import FeatureKit
import Foundation
import ToolCore

extension DirectToolExecutor {
#if canImport(Darwin) || canImport(Glibc)
    public func executeLocalExec(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> String {
        try await localExecOutput(
            sessionID: sessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory
        ).output
    }

    func localExecOutput(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> DirectToolExecutionOutput {
        let arguments = toolCall.argumentsObject
        guard let command = arguments.string("command")?.nilIfBlank else {
            throw DirectToolError.missingArgument("command")
        }
        let cwd = resolvePath(
            arguments.string("workingDirectory") ?? ".",
            cwd: workingDirectory
        )
        // Of the session's workspace: `cwd` is only where the command starts.
        let sandbox = execSandboxes.sandbox(sessionID: sessionID, workingDirectory: workingDirectory)
        if let deniedOutput = await deniedLocalExecOutputIfNeeded(
            sessionID: sessionID,
            toolCall: toolCall,
            command: command,
            cwd: cwd
        ) {
            throw DirectToolExecutorError.authorizationDenied(deniedOutput)
        }
        // Clamp so a mistyped timeout can neither block the session for hours
        // nor drop below one second. Background jobs manage their own lifetime.
        let timeout = min(max(TimeInterval(arguments.int("timeoutSeconds", "timeout") ?? 120), 1), 3_600)
        if arguments.bool("background") == true {
            // The job belongs to the root session, whichever agent starts it.
            let owner = ToolCallHistory.owner(sessionID: sessionID, rootSessionID: sharedChatRootSessionID).map {
                DirectExecJobRuntime.JobOwner(
                    rootSessionID: $0,
                    rootToolCallID: $0 == sessionID ? toolCall.id : nil,
                    agentID: sharedChatSenderID
                )
            }
            let launch = try await execJobRuntime.launchBackgroundJob(
                command: command,
                shellPath: Self.defaultShellPath(),
                workingDirectory: cwd,
                sandbox: sandbox,
                environment: DeveloperToolEnvironment.processEnvironment(),
                timeout: arguments.int("timeoutSeconds", "timeout").map(TimeInterval.init),
                owner: owner
            )
            return DirectToolExecutionOutput(output: launch.summary, execJobRecordID: launch.recordID)
        }
        let launch = try sandbox.launch(
            executableURL: URL(fileURLWithPath: Self.defaultShellPath()),
            arguments: ["-lc", command]
        )
        let result = await runProcess(
            executable: launch.executableURL.path,
            arguments: launch.arguments,
            cwd: cwd,
            environment: DeveloperToolEnvironment.processEnvironment(),
            timeout: timeout
        )
        return DirectToolExecutionOutput(output: renderProcessResult(result))
    }

    private static func defaultShellPath() -> String {
        #if os(Linux)
        return ProcessInfo.processInfo.environment["SHELL"]?.nilIfBlank ?? "/bin/sh"
        #else
        return ProcessInfo.processInfo.environment["SHELL"]?.nilIfBlank ?? "/bin/zsh"
        #endif
    }
#endif
}
