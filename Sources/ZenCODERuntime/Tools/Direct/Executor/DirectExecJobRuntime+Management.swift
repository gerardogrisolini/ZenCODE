//
//  DirectExecJobRuntime+Management.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The `exec.job` management tool: poll, kill, and list the background jobs of
//  the runtime.
//

import Foundation
import ToolCore

#if os(macOS) || os(Linux)
extension DirectExecJobRuntime {
    // MARK: - exec.job dispatch

    public func execute(toolCall: DirectAgentToolCall) async throws -> String {
        let arguments = toolCall.argumentsObject
        let action = arguments.string("action")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch action {
        case "poll", "status", "output":
            let jobID = try requiredJobID(in: arguments)
            let offset = arguments.int("offset") ?? 0
            return try poll(jobID: jobID, offset: offset)
        case "kill", "stop", "terminate":
            let jobID = try requiredJobID(in: arguments)
            return try await kill(jobID: jobID)
        case "list", nil, "":
            return list()
        default:
            throw DirectTodoTaskRuntimeError.invalidArgument(
                "action '\(action ?? "")' (expected poll, kill, or list)"
            )
        }
    }

    // MARK: - Poll / Kill / List

    public func poll(jobID: String, offset: Int) throws -> String {
        guard let job = jobsByID[jobID] else {
            throw DirectExecJobError.jobNotFound(jobID)
        }
        let snapshot = job.transcript.read(
            from: offset,
            hiding: secretFilter.refreshed(),
            isComplete: job.status != .running
        )

        var lines: [String] = [statusLine(for: job)]
        if snapshot.outputWasDropped {
            lines.append("[output before the retained tail was dropped; showing what is still buffered]")
        }
        if snapshot.text.isEmpty {
            lines.append("[no new output since offset \(min(max(offset, 0), snapshot.nextOffset))]")
        } else {
            lines.append("\(Self.newOutputLinePrefix)poll again with offset \(snapshot.nextOffset) for later output]")
            lines.append(snapshot.text)
        }
        if job.status == .running {
            lines.append("Job is still running. Poll again with exec.job {\"action\":\"poll\",\"id\":\"\(jobID)\",\"offset\":\(snapshot.nextOffset)} or stop it with {\"action\":\"kill\",\"id\":\"\(jobID)\"}.")
        }
        return lines.joined(separator: "\n")
    }

    public func kill(jobID: String) async throws -> String {
        guard let job = jobsByID[jobID] else {
            throw DirectExecJobError.jobNotFound(jobID)
        }
        guard job.status == .running else {
            return "Job \(jobID) already finished: \(statusLine(for: job))"
        }
        let pid = job.process.processIdentifier
        terminate(jobID: jobID, reason: "requested by user")
        return "Requested termination of job \(jobID) (pid \(pid)). Final output remains readable with exec.job {\"action\":\"poll\",\"id\":\"\(jobID)\"}."
    }

    public func list() -> String {
        guard !jobOrder.isEmpty else {
            return "No background jobs. Start one with local.exec {\"command\":\"...\",\"background\":true}."
        }
        let lines = jobOrder.compactMap { jobID -> String? in
            guard let job = jobsByID[jobID] else {
                return nil
            }
            return "- \(statusLine(for: job)) — \(commandPreview(job.command))"
        }
        return """
        \(lines.count) background job(s):
        \(lines.joined(separator: "\n"))
        """
    }

    // MARK: - Rendering helpers

    private func statusLine(for job: Job) -> String {
        switch job.status {
        case .running:
            return "job \(job.id): running (pid \(job.process.processIdentifier))"
        case .exited:
            return "job \(job.id): exited (code \(job.exitCode.map(String.init) ?? "unknown"))"
        case .killed:
            let reason = job.killReason.map { " — \($0)" } ?? ""
            return "job \(job.id): killed (code \(job.exitCode.map(String.init) ?? "unknown"))\(reason)"
        }
    }

    private func commandPreview(_ command: String) -> String {
        let singleLine = command
            .components(separatedBy: .newlines)
            .joined(separator: " ")
        guard singleLine.count > 80 else {
            return singleLine
        }
        return String(singleLine.prefix(80)) + "…"
    }

    private func requiredJobID(in arguments: [String: Any]) throws -> String {
        guard let jobID = arguments.string("id", "jobID", "job_id")?.nilIfBlank else {
            throw DirectToolError.missingArgument("id")
        }
        return jobID
    }
}
#endif
