//
//  PlanningCommandKernel.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Shared Planner identity, output freshness, and coordinator history projection.
//

import Foundation
import ToolCore

package enum PlanningCommandKernel {
    static let planAuthorAgentName = "plan-author"

    package static func plannerSnapshots(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        rootSessionID: String?
    ) -> [DirectSubAgentRuntime.AgentSnapshot] {
        snapshots.filter { snapshot in
            (rootSessionID == nil || snapshot.rootSessionID == rootSessionID)
                && snapshot.name.caseInsensitiveCompare(planAuthorAgentName) == .orderedSame
                && isPlannerSnapshotProfile(snapshot)
        }
    }

    static func freshPlannerSnapshot(
        from snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        baseline: PlannerTurnBaseline,
        rootSessionID: String?
    ) -> DirectSubAgentRuntime.AgentSnapshot? {
        let completed = plannerSnapshots(snapshots, rootSessionID: rootSessionID).filter { snapshot in
            (snapshot.status == .idle || snapshot.status == .closed)
                && !snapshot.pending
                && snapshot.latestOutput?.nilIfBlank != nil
        }

        if let expectedAgentID = baseline.expectedAgentID,
           baseline.expectedAgentWasAvailable {
            let expected = completed.filter { snapshot in
                snapshot.id == expectedAgentID
                    && snapshot.latestOutputRevision > (baseline.expectedRevision ?? 0)
            }
            guard expected.count == 1 else { return nil }
            return expected[0]
        }

        let fresh = completed.filter { snapshot in
            if snapshot.id == baseline.expectedAgentID,
               let expectedRevision = baseline.expectedRevision {
                return snapshot.latestOutputRevision > expectedRevision
            }
            guard let priorRevision = baseline.revisionsByAgentID[snapshot.id] else {
                return true
            }
            return snapshot.latestOutputRevision > priorRevision
        }
        guard fresh.count == 1 else { return nil }
        return fresh[0]
    }

    static func plannerResponse(
        parentResponse: DirectAgentResponse,
        snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        baseline: PlannerTurnBaseline,
        rootSessionID: String?
    ) -> (response: DirectAgentResponse, snapshot: DirectSubAgentRuntime.AgentSnapshot)? {
        guard let snapshot = freshPlannerSnapshot(
            from: snapshots,
            baseline: baseline,
            rootSessionID: rootSessionID
        ), let output = snapshot.latestOutput?.nilIfBlank,
           let text = plannerAuthoredBlock(output).nilIfBlank else {
            return nil
        }
        return (
            DirectAgentResponse(
                text: text,
                stopReason: parentResponse.stopReason,
                modelID: snapshot.modelID?.nilIfBlank ?? parentResponse.modelID,
                stopDetail: parentResponse.stopDetail
            ),
            snapshot
        )
    }

    /// Drops the progress commentary the Planner streamed before its protocol
    /// block. The provider concatenates the text of every tool round, so a
    /// narrating Planner leaves a preamble ahead of its `Planner questions`,
    /// `Specifiche concordate`, `Implementation plan`, or `Piano 1/M` heading.
    /// The text is returned unchanged when it has no such heading or already
    /// starts with it.
    static func plannerAuthoredBlock(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        guard let headingIndex = lines.firstIndex(where: { line in
            isPlannerQuestionsHeadingLike(line) || isPlannerPlanHeading(line)
        }), let firstContentIndex = lines.firstIndex(where: { $0.nilIfBlank != nil }),
              headingIndex != firstContentIndex else {
            return text
        }
        return lines[headingIndex...]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A snapshot belongs to a Planner exactly when the role of the profile it
    /// was created from is `planner`.
    static func isPlannerSnapshotProfile(
        _ snapshot: DirectSubAgentRuntime.AgentSnapshot
    ) -> Bool {
        snapshot.profileRole == .planner
    }

    static func isPlannerQuestionResponse(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        guard let firstContentIndex = lines.firstIndex(where: { $0.nilIfBlank != nil }),
              isPlannerQuestionsHeading(lines[firstContentIndex]) else {
            return false
        }
        guard lines.filter({ isPlannerQuestionsHeadingLike($0) }).count == 1 else {
            return false
        }
        guard !lines.contains(where: { isPlannerPlanHeading($0) }) else {
            return false
        }
        return lines[(firstContentIndex + 1)...].contains(where: { line in
            line.trimmingCharacters(in: .whitespacesAndNewlines).range(
                of: #"^\d+[.)]\s+\S"#,
                options: .regularExpression
            ) != nil
        })
    }

    /// True when the Planner returned a plan: any output that is not its
    /// `Planner questions` block and carries at least one plan heading. Every
    /// other text is discussion awaiting the user's reply.
    static func isPlannerPlanResponse(_ text: String) -> Bool {
        guard !isPlannerQuestionResponse(text) else { return false }
        return text.components(separatedBy: .newlines).contains { isPlannerPlanHeading($0) }
    }

    /// A heading line lowercased, without its Markdown heading markers or the
    /// bold markers around the title (`**Title**`, `**Title:**`, `**Title**:`).
    private static func normalizedPlannerHeading(_ line: String) -> String {
        var heading = String(
            line.trimmingCharacters(in: .whitespacesAndNewlines)
                .drop(while: { $0 == "#" || $0.isWhitespace })
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        let colon = heading.hasSuffix(":") ? ":" : ""
        let title = heading.dropLast(colon.count)
        if title.count > 4, title.hasPrefix("**"), title.hasSuffix("**") {
            heading = title.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces) + colon
        }
        return heading
    }

    /// Whether `line` is the heading `title`, with or without its colon.
    static func isPlannerHeading(_ line: String, titled title: String) -> Bool {
        let heading = normalizedPlannerHeading(line)
        return heading == title || heading == title + ":"
    }

    private static func isPlannerQuestionsHeading(_ line: String) -> Bool {
        isPlannerHeading(line, titled: "planner questions")
    }

    private static func isPlannerQuestionsHeadingLike(_ line: String) -> Bool {
        let heading = normalizedPlannerHeading(line)
        return heading == "planner questions" || heading.hasPrefix("planner questions:")
    }

    private static func isPlannerPlanHeading(_ line: String) -> Bool {
        isPlannerHeading(line, titled: "specifiche concordate")
            || isPlannerHeading(line, titled: "implementation plan")
            || planSequenceHeading(line) != nil
    }

    /// Recognises the heading that opens one plan of a multi-plan Planner
    /// output, such as `Piano 1/2: Title`, `## Plan 2/2`, or `**Piano 1/3**`.
    /// Markdown heading markers and surrounding bold markers are ignored; the
    /// returned `heading` is that cleaned line in its original case.
    static func planSequenceHeading(
        _ line: String
    ) -> (number: Int, total: Int, heading: String)? {
        let heading = String(
            line.trimmingCharacters(in: .whitespacesAndNewlines)
                .drop(while: { $0 == "#" || $0.isWhitespace })
        )
        .trimmingCharacters(in: CharacterSet(charactersIn: "*").union(.whitespacesAndNewlines))
        guard heading.range(
            of: #"^(piano|plan)\s+[0-9]+\s*/\s*[0-9]+(\s*[:.\-–—].*)?$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil else {
            return nil
        }
        let isDigit: (Character) -> Bool = { $0.isASCII && $0.isNumber }
        let ordinals = heading.drop(while: \.isLetter).drop(while: \.isWhitespace)
        let numberText = ordinals.prefix(while: isDigit)
        let totalText = ordinals.dropFirst(numberText.count)
            .drop(while: { $0.isWhitespace || $0 == "/" })
            .prefix(while: isDigit)
        guard let number = Int(numberText), let total = Int(totalText) else {
            return nil
        }
        return (number, total, heading)
    }

    static func historyByReplacingCoordinatorOutput(
        _ history: [AgentRuntimeMessage],
        with plannerOutput: String
    ) -> [AgentRuntimeMessage] {
        guard let turnStart = history.lastIndex(where: { $0.role == .user }) else {
            return history + [AgentRuntimeMessage(role: .assistant, content: plannerOutput)]
        }
        // The last user message is the hidden operational prompt. Keep the
        // replay-required tool envelope from its turn, but do not persist that
        // implementation detail into snapshots or resumed conversations.
        var correctedHistory = Array(history[..<turnStart])
        correctedHistory.append(contentsOf: history[history.index(after: turnStart)...].compactMap {
            message -> AgentRuntimeMessage? in
            guard message.role == .assistant else { return message }
            guard !message.toolCalls.isEmpty else { return nil }
            // Preserve the provider/tool-call envelope required for replay, but
            // remove coordinator prose from the operational assistant response.
            return message.replacing(content: "")
        })
        correctedHistory.append(
            AgentRuntimeMessage(role: .assistant, content: plannerOutput)
        )
        return correctedHistory
    }
}
