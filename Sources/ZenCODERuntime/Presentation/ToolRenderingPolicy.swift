//
//  ToolRenderingPolicy.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// Decisions about how a tool call is presented that every surface shares: the
/// terminal, the sub-agent views, the activity rows of the Telegram channel,
/// and the macOS app. They produce no styling and depend on no terminal type,
/// so a channel can apply them without importing terminal presentation.
public enum ToolRenderingPolicy {
    /// Tool executions that remain observable to the runtime but have no terminal
    /// representation (nor one in the activity rows Telegram mirrors from it, or
    /// in the macOS app's transcript).
    /// Keep this presentation-only: authorization, dispatch, transcript
    /// persistence and shared-chat delivery must still see the call.
    public static func shouldSuppressToolRendering(for toolName: String) -> Bool {
        toolName == "agent.message"
    }

    /// Whether a completed call failed, as its status marker shows it: the
    /// result failed, or `local.exec` ended with a non-zero exit code. The
    /// terminal marks it ⚠️, Telegram's activity rows ❌, the macOS app ✗.
    public static func toolResultIsFailure(
        for toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult
    ) -> Bool {
        let hasFailedProcessExit = compactLocalExecExitCode(for: toolCall, result: result)
            .map { $0 != 0 } ?? false
        return result.isFailure || hasFailedProcessExit
    }

    /// The detail written next to the status marker of a completed call: the
    /// elapsed time when it is known (``ToolCallPresentation/elapsedTimeText(_:)``),
    /// then `exit N` for a `local.exec` that ended with a non-zero exit code,
    /// as `1.25s exit 2`. It is `nil` when neither applies. It is assembled
    /// independently from layout.
    ///
    /// - Parameters:
    ///   - toolCall: The call that produced `result`.
    ///   - result: Its result, or `nil` while it is unknown: only the elapsed
    ///     time is then written.
    ///   - elapsed: The time the tool executor measured for the call
    ///     (``DirectAgentToolResult/elapsed``), `nil` for a result it did not
    ///     produce.
    public static func completionDetail(
        for toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult?,
        elapsed: Duration?
    ) -> String? {
        var components: [String] = []
        if let elapsed {
            components.append(ToolCallPresentation.elapsedTimeText(elapsed))
        }
        if let result,
           let exitCode = compactLocalExecExitCode(for: toolCall, result: result),
           exitCode != 0 {
            components.append("exit \(exitCode)")
        }
        return components.isEmpty ? nil : components.joined(separator: " ")
    }

    /// Reads only the leading, complete canonical process-result line. In
    /// particular, an arbitrary phrase or a later stdout line containing
    /// `exit_code:` is not treated as structured process metadata, avoiding
    /// false failures from tool output text.
    package static func compactLocalExecExitCode(
        for toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult
    ) -> Int? {
        guard toolCall.name == "local.exec" else {
            return nil
        }
        for payload in [result.summary, result.output] {
            guard let line = payload.split(
                omittingEmptySubsequences: false,
                whereSeparator: \.isNewline
            ).first else {
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("exit_code: "),
               case let value = trimmed.dropFirst("exit_code: ".count),
               isCanonicalExitCode(value),
               let exitCode = Int(value) {
                return exitCode
            }
        }
        return nil
    }

    /// Whether `value` is an optionally negative run of digits, the shape of
    /// the exit code of a process result.
    package static func isCanonicalExitCode(_ value: Substring) -> Bool {
        let digits = value.first == "-" ? value.dropFirst() : value
        return !digits.isEmpty && digits.allSatisfy(\.isWholeNumber)
    }
}
