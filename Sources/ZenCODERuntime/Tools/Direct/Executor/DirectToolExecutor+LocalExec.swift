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
        let sandbox = try await authorizedSandbox(
            sessionID: sessionID,
            toolCall: toolCall,
            command: command,
            cwd: cwd,
            workingDirectory: workingDirectory
        )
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
        let launch = try DirectExecLaunch(
            command: command,
            shellPath: Self.defaultShellPath(),
            environment: DeveloperToolEnvironment.processEnvironment(),
            sandbox: sandbox
        )
        let result = await runProcess(
            executable: launch.executableURL.path,
            arguments: launch.arguments,
            cwd: cwd,
            environment: launch.environment,
            timeout: timeout
        )
        var output = renderProcessResult(result)
        // The status of a command that did not start is negative.
        if sandbox != nil, result.status > 0 {
            output += "\n" + Self.sandboxFailureNote
        }
        return DirectToolExecutionOutput(output: output)
    }

    /// What the model reads under the output of a sandboxed command that failed.
    private static let sandboxFailureNote =
        "[This command ran in the sandbox. If it failed because of that, run it again with unsandboxed=true.]"

    /// The sandbox that `command` has to run in, or `nil` when it runs without one.
    ///
    /// The sandbox takes the place of the consent: a command that is not approved
    /// runs in it and nobody is asked. The user is asked only when the command has
    /// to run without it, because the call says so (`unsandboxed`) or because there
    /// is none to use. Throws when the command must not run at all.
    private func authorizedSandbox(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        command: String,
        cwd: URL,
        workingDirectory: URL
    ) async throws -> FeatureProcessSandbox? {
        // Of the session's workspace: `cwd` is only where the command starts.
        let sandbox = execSandboxes.usableSandbox(sessionID: sessionID, workingDirectory: workingDirectory)
        let leavesSandbox = sandbox != nil && toolCall.argumentsObject.bool("unsandboxed") == true
        guard let authorizationHandler,
              let request = Self.localExecAuthorizationRequest(
                  sessionID: sessionID,
                  toolCallID: toolCall.id,
                  command: command,
                  cwd: cwd,
                  leavesSandbox: leavesSandbox,
                  delegatedIdentity: delegatedAuthorizationIdentity
              ) else {
            return leavesSandbox ? nil : sandbox
        }
        // A command that can stay in the sandbox only asks whether it is approved.
        // A handler that does not answer the check decides as for any request.
        let check = sandbox == nil || leavesSandbox ? nil : AgentToolPreapprovalCheck()
        let isApproved = await AgentToolAuthorizationContext.$preapprovalCheck.withValue(check) {
            await authorizationHandler(request)
        }
        if check?.isApproved == false {
            return sandbox
        }
        guard isApproved else {
            throw DirectToolExecutorError.authorizationDenied(deniedLocalExecOutput(command: command, cwd: cwd))
        }
        return nil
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
