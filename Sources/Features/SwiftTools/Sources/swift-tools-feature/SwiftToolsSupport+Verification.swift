//
//  SwiftToolsSupport+Verification.swift
//  ZenCODE
//
//  The evidence `swift.build` and `swift.test` state about their own outcome.
//

import FeatureKit
import Foundation

/// The report of a build or a test run. It encodes as the report alone, so the
/// model reads that text and nothing else; the evidence travels beside it.
struct SwiftVerificationReport: Encodable, Sendable, FeatureInvocationVerificationProviding {
    let text: String
    let featureInvocationVerification: FeatureInvocationVerification?

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

extension SwiftToolsSupport {
    /// Only the command and its status are stated: the report carries no
    /// truncation metadata, so its diagnostics may be partial.
    static func buildReport(_ result: FeatureProcessResult, command: String) -> SwiftVerificationReport {
        SwiftVerificationReport(
            text: renderBuildResult(result, command: command),
            featureInvocationVerification: verification(
                result,
                command: command,
                summary: headerLines(result, command: command).joined(separator: "\n")
            )
        )
    }

    /// A truncated output is not conclusive. The summary is the structured part
    /// of the report, never the raw output.
    static func testReport(_ result: FeatureProcessResult, command: String) -> SwiftVerificationReport {
        let report = renderTestResult(result, command: command)
        let isComplete = !result.stdoutWasTruncated && !result.stderrWasTruncated
        return SwiftVerificationReport(
            text: report,
            featureInvocationVerification: isComplete ? verification(
                result,
                command: command,
                summary: report.components(separatedBy: "\nRaw output:").first ?? report
            ) : nil
        )
    }

    /// `nil` when the run timed out, or when the command spans several lines and
    /// so cannot be told apart from the rest of the report.
    private static func verification(
        _ result: FeatureProcessResult,
        command: String,
        summary: String
    ) -> FeatureInvocationVerification? {
        guard !result.timedOut, command.rangeOfCharacter(from: .newlines) == nil else { return nil }
        return FeatureInvocationVerification(
            invocation: command,
            succeeded: result.exitCode == 0,
            summary: summary
        )
    }
}
