//
//  DirectToolExecutor+LocalIO.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import FeatureKit

extension DirectToolExecutor {
    /// Asks for the consent a command needs to run without a sandbox, and returns
    /// what the model reads when it is not given; `nil` when the command may run.
    /// `local.exec` itself asks only for the commands that do not run in one.
    public func deniedLocalExecOutputIfNeeded(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        command: String,
        cwd: URL
    ) async -> String? {
        guard let authorizationHandler,
              let request = Self.localExecAuthorizationRequest(
                  sessionID: sessionID,
                  toolCallID: toolCall.id,
                  command: command,
                  cwd: cwd,
                  delegatedIdentity: delegatedAuthorizationIdentity
              ) else {
            return nil
        }

        // A tool call is one consent decision. The parser still inventories all
        // executable identities for cache/persistence safety, but pipelines,
        // substitutions, and compound commands must not fan out into a series
        // of terminal dialogs that repeatedly suspend and resume the input UI.
        guard await authorizationHandler(request) else {
            return deniedLocalExecOutput(command: command, cwd: cwd)
        }

        return nil
    }

    /// Builds the `local.exec` consent request for a shell command, or nil when
    /// the parser proves the command safe. Shared by `local.exec` and by the
    /// tools of a feature whose preflight says that the call runs a shell command
    /// (`FeatureToolAuthorization.shellCommand`), so both routes use the same
    /// analysis, cache keys, and persisted approvals. `leavesSandbox` changes only
    /// the title, which then says that the command runs outside the sandbox.
    static func localExecAuthorizationRequest(
        sessionID: String?,
        toolCallID: String,
        command: String,
        cwd: URL,
        leavesSandbox: Bool = false,
        delegatedIdentity: AgentToolAuthorizationRequest.DelegatedIdentity?
    ) -> AgentToolAuthorizationRequest? {
        let analysis = LocalExecCommandParser.authorizationAnalysis(in: command)
        let candidates: [LocalExecCommandParser.AuthorizationCandidate]
        switch analysis {
        case .safe:
            return nil
        case let .candidates(parsedCandidates):
            candidates = parsedCandidates
        case let .incomplete(reason):
            // Consent is mandatory when the parser cannot prove its inventory
            // complete. Use an exact, non-persistable fallback identity only
            // for request presentation/cache scoping.
            candidates = [
                .init(
                    identity: LocalExecCommandParser.unanalyzedCommandIdentity,
                    invocation: "[analysis incomplete: \(reason)] \(command)"
                )
            ]
        }

        return AgentToolAuthorizationRequest(
            sessionID: sessionID,
            toolCallID: toolCallID,
            toolName: "local.exec",
            title: localExecAuthorizationTitle(for: candidates) + (leavesSandbox ? " outside the sandbox" : ""),
            kind: "execute",
            command: command,
            workingDirectory: cwd.path,
            delegatedIdentity: delegatedIdentity
        )
    }

    private static func localExecAuthorizationTitle(
        for candidates: [LocalExecCommandParser.AuthorizationCandidate]
    ) -> String {
        let identities = candidates.map(\.identity)
        guard !identities.contains(where: LocalExecCommandParser.isNonPersistableIdentity) else {
            return "Run a shell command"
        }
        guard identities.count > 1 else {
            return "Run \(identities[0])"
        }

        let visibleIdentities = identities.prefix(3).joined(separator: ", ")
        let remainingCount = identities.count - min(identities.count, 3)
        if remainingCount > 0 {
            return "Run \(visibleIdentities) +\(remainingCount) more"
        }
        return "Run \(visibleIdentities)"
    }

    func deniedLocalExecOutput(command: String, cwd: URL) -> String {
        return """
        Command execution cancelled.
        The user did not approve this `local.exec` request, so no shell command was run.

        Working directory:
        \(cwd.path)

        Command:
        \(command)
        """
    }

    public func resolvePath(_ path: String, cwd: URL) -> URL {
        let expanded = NSString(string: path).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return cwd.appendingPathComponent(expanded).standardizedFileURL
    }

#if canImport(Darwin) || canImport(Glibc)
    /// Generous anti-runaway guard: legitimate commands rarely exceed this many
    /// stdout lines, while an unbounded producer (`yes`, busy log loops) would
    /// otherwise grow process memory without limit before output truncation.
    public static let processStdoutLineLimit = 100_000

    public func runProcess(
        executable: String,
        arguments: [String],
        cwd: URL,
        environment: [String: String]? = nil,
        timeout: TimeInterval
    ) async -> ProcessResult {
        do {
            let result = try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: executable),
                arguments: arguments,
                workingDirectory: cwd,
                environment: environment,
                timeout: timeout,
                stdoutLineLimit: Self.processStdoutLineLimit
            )
            // An output cut at the limit may end inside a secret, which nothing
            // could recognize later.
            let stdout = result.stdoutWasTruncated
                ? "[stdout exceeded its safety limit; output was truncated and the producer was stopped if still running.]\n"
                    + secretFilter.refreshed().redact(cut: result.stdoutData)
                : result.stdout
            let stderr = result.stderrWasTruncated
                ? "[stderr exceeded its safety limit; output was truncated and the producer was stopped if still running.]\n"
                    + secretFilter.refreshed().redact(cut: result.stderrData)
                : result.stderr
            return ProcessResult(
                status: result.exitCode,
                stdout: stdout,
                stderr: stderr,
                timedOut: result.timedOut
            )
        } catch {
            return ProcessResult(
                status: -1,
                stdout: "",
                stderr: error.localizedDescription,
                timedOut: false
            )
        }
    }
#endif

    public func renderProcessResult(_ result: ProcessResult) -> String {
        FeatureProcessOutputRenderer.render(
            exitCode: result.status,
            stdout: result.stdout,
            stderr: result.stderr,
            timedOut: result.timedOut
        )
    }

    public static func toolArguments(from argumentsJSON: String) -> [String: JSONValue] {
        let trimmedJSON = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedJSON.isEmpty,
              let data = trimmedJSON.data(using: .utf8),
              let arguments = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            return [:]
        }
        return arguments
    }

    /// `text`, the output of `toolName`, cut to the executor's absolute limit: a
    /// command keeps its end (``keepingEnd(of:toolName:limit:notice:)``), any
    /// other tool its beginning.
    public func truncated(_ text: String, toolName: String? = nil) -> String {
        if let toolName, Self.isCommandTool(toolName) {
            return Self.keepingEnd(
                of: text,
                toolName: toolName,
                limit: outputLimit,
                notice: "... beginning cut, truncated to \(outputLimit) characters ..."
            )
        }
        return TextUtilities.truncate(
            text: text,
            limit: outputLimit,
            footer: "\n... truncated to \(outputLimit) characters ..."
        )
    }

    /// The tools whose output is the one of a command, foreground or background.
    private static func isCommandTool(_ toolName: String) -> Bool {
        toolName == "local.exec" || toolName == DirectExecJobRuntime.toolName
    }

    /// The end of a command's `output`, where a build or a test says what
    /// failed, after the lines ZenCODE wrote above it and `notice`; `output`
    /// itself when it fits in `limit`.
    private static func keepingEnd(
        of output: String,
        toolName: String,
        limit: Int,
        notice: String
    ) -> String {
        guard output.count > limit else { return output }
        let head = (commandHeaderLines(of: output, toolName: toolName) + [notice[...]])
            .joined(separator: "\n") + "\n"
        return head + output.suffix(max(limit - head.count, 1))
    }

    /// The lines at the top of a command's output that are not the command's:
    /// the exit code and the timeout of `local.exec`, the state of the job and
    /// the offset of the next poll of `exec.job`.
    private static func commandHeaderLines(of output: String, toolName: String) -> ArraySlice<Substring> {
        let lines = output.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false).prefix(3)
        if toolName == DirectExecJobRuntime.toolName {
            let last = lines.firstIndex { $0.hasPrefix(DirectExecJobRuntime.newOutputLinePrefix) }
            return last.map { lines[...$0] } ?? []
        }
        return lines.prefix { $0.hasPrefix("exit_code: ") || $0 == "timed_out: true" }
    }

    public func modelOutput(
        from output: String,
        toolName: String? = nil
    ) -> String {
        // The output of a command gets the executor's absolute limit too: a
        // command may not be safe or cheap to run again.
        if let toolName, Self.isCommandTool(toolName) {
            return Self.keepingEnd(
                of: output,
                toolName: toolName,
                limit: outputLimit,
                notice: """
                ... beginning cut, truncated for model context to \(outputLimit) characters: only the end follows ...
                Run a more focused command if the rest is needed.
                """
            )
        }
        let canonicalToolName = toolName.flatMap {
            DirectSubAgentRuntime.canonicalSubAgentToolName(for: $0)
        }
        // Delegated reports are already curated model output. Keep them intact up
        // to the executor's absolute safety limit so coordinators can consume a
        // complete plan or review instead of an unrecoverable prefix.
        let preservesDelegatedOutput = canonicalToolName == "agent.get"
            || canonicalToolName == "agent.wait"
        let limit = preservesDelegatedOutput
            ? outputLimit
            : min(outputLimit, Self.defaultModelOutputLimit)
        guard output.count > limit else {
            return output
        }
        let footer = """

        ... truncated for model context to \(limit) characters ...
        Re-run the tool with a narrower query, offset/limit, or more focused command if more output is needed.
        """
        let prefixLimit = max(limit - footer.count, 1)
        return """
        \(String(output.prefix(prefixLimit)))\(footer)
        """
    }

    public func summary(from output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "<no output>"
        }
        return String(trimmed.components(separatedBy: .newlines).first?.prefix(160) ?? "")
    }

    public static func canonicalized(
        _ descriptors: [DirectToolDescriptor]
    ) -> [DirectToolDescriptor] {
        var seen = Set<String>()
        return descriptors.filter { descriptor in
            seen.insert(descriptor.name).inserted
        }
    }
}
