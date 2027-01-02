// Which plan `/plan save` stores: the latest complete version in the conversation.

import Foundation
import ToolCore

extension PlanningCommandKernel {
    /// What `/plan save` stores.
    struct PlanSaveSelection: Equatable {
        /// The plans to save, in sequence order; never empty.
        var plans: [TerminalSessionPlan]
        /// The ids of the plans the revisions of this plan dropped.
        var removedPlanIDs: [String]
        /// `true` when replies after the saved version are not a complete plan.
        var hasLaterReplies: Bool
    }

    /// Two plans whose word overlap `|A∩B| / min(|A|,|B|)` reaches this are
    /// versions of one plan; below it the later one is a different plan.
    /// Calibrated on real texts of one project, where different plans reached
    /// at most 0.48 (median 0.16).
    static let planRevisionWordOverlap = 0.5

    /// Follows the versions of the plan through the conversation, oldest first,
    /// and returns the latest complete one; `nil` when there is no plan.
    ///
    /// `activePlans` is the active plan and its queue, empty without one. A
    /// draft is the first version; an approved plan is running and is never
    /// revised, so a plan written after it is a new one. `savedDrafts` are the
    /// library plans that are not completed, oldest save first: a plan of the
    /// conversation with exactly the text of one of them takes its identity,
    /// so that it is still that plan without an active one.
    static func planSaveSelection(
        in messages: [AgentRuntimeMessage],
        activePlans: [TerminalSessionPlan],
        savedDrafts: [TerminalSessionPlan],
        createdAt: Date
    ) -> PlanSaveSelection? {
        let followsRunningPlan = activePlans.first?.isApproved == true
        var current = followsRunningPlan ? [] : activePlans
        // The running plan is never taken over by a plan written after it.
        let drafts = followsRunningPlan
            ? savedDrafts.filter { draft in !activePlans.contains { $0.id == draft.id } }
            : savedDrafts
        var removedPlanIDs: [String] = []
        let start = planRevisionStartIndex(in: messages, activePlans: activePlans)
        // A reply is a later one once a version is behind it and the user has
        // written since: the text of the plan's own turn does not count.
        var hasEarlierVersion = start > 0
        var userWroteSince = false
        var hasLaterReplies = false

        for index in messages.indices.dropFirst(start) {
            let message = messages[index]
            if message.role == .user {
                userWroteSince = true
                continue
            }
            guard message.role == .assistant, let content = message.content.nilIfBlank else {
                continue
            }
            let text = plannerAuthoredBlock(content)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let reply = planReply(
                text,
                after: current,
                underRunningPlan: followsRunningPlan,
                savedDrafts: drafts
            )
            switch reply {
            case nil:
                hasLaterReplies = hasLaterReplies || (hasEarlierVersion && userWroteSince)
                continue
            case let .updated(plans):
                current = plans
            case let .complete(sections):
                if isRevision(text, of: current) {
                    removedPlanIDs += current.dropFirst(sections.count).map(\.id)
                    current = revisedPlans(
                        current,
                        with: sections,
                        savedDrafts: drafts,
                        createdAt: createdAt
                    )
                } else {
                    let goal = planGoal(in: messages, beforeAssistantAt: index) ?? "Saved plan"
                    var takenIDs = Set<String>()
                    current = sections.map { section in
                        let plan = savedCopy(
                            of: section,
                            continuing: nil,
                            in: drafts,
                            excluding: takenIDs
                        ) ?? newPlan(section, goal: planGoal(goal, for: section), createdAt: createdAt)
                        takenIDs.insert(plan.id)
                        return plan
                    }
                    // Another plan: the earlier one and its copies stay as they are.
                    removedPlanIDs = []
                }
            }
            hasEarlierVersion = true
            userWroteSince = false
            hasLaterReplies = false
        }

        guard !current.isEmpty else {
            if followsRunningPlan {
                return PlanSaveSelection(
                    plans: activePlans,
                    removedPlanIDs: [],
                    hasLaterReplies: false
                )
            }
            return latestReplyPlan(in: messages, savedDrafts: drafts, createdAt: createdAt)
                .map { plan in
                    PlanSaveSelection(plans: [plan], removedPlanIDs: [], hasLaterReplies: false)
                }
        }
        // A later revision may have brought back a dropped plan.
        let keptIDs = Set(current.map(\.id))
        return PlanSaveSelection(
            plans: current,
            removedPlanIDs: removedPlanIDs.filter { !keptIDs.contains($0) },
            hasLaterReplies: hasLaterReplies
        )
    }

    /// The first message that may hold a new version of the active plans: the
    /// one after the last message that repeats them unchanged, that is a reply
    /// whose every plan section is one of their texts, or a user message that
    /// quotes one (the `/plan load` handoff, the implementation prompt). Without
    /// such a message, the one after the first reply that holds one of their
    /// texts, and otherwise the first message.
    private static func planRevisionStartIndex(
        in messages: [AgentRuntimeMessage],
        activePlans: [TerminalSessionPlan]
    ) -> Int {
        let texts = Set(activePlans.compactMap { $0.consolidatedText.nilIfBlank })
        guard !texts.isEmpty else { return 0 }
        func quotesPlan(_ message: AgentRuntimeMessage) -> Bool {
            texts.contains { message.content.contains($0) }
        }
        let anchor = messages.lastIndex { message in
            switch message.role {
            case .user: quotesPlan(message)
            case .assistant: repeatsPlans(message.content, texts: texts)
            case .system, .tool: false
            }
        } ?? messages.firstIndex { $0.role == .assistant && quotesPlan($0) }
        return anchor.map { $0 + 1 } ?? 0
    }

    private static func repeatsPlans(_ content: String, texts: Set<String>) -> Bool {
        if texts.contains(content.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return true
        }
        let block = plannerAuthoredBlock(content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sections = planHeadingSections(in: block).map(\.text)
        return (sections.isEmpty ? [block] : sections).allSatisfy(texts.contains)
    }

    /// What an assistant reply holds for the plan.
    private enum PlanReply {
        /// A complete plan, section by section.
        case complete([PlanSection])
        /// The current plans with the ones a partial sequence rewrote.
        case updated([TerminalSessionPlan])
    }

    /// The plan `text` holds after the versions in `current`; `nil` for
    /// questions, partial plans, and other replies.
    private static func planReply(
        _ text: String,
        after current: [TerminalSessionPlan],
        underRunningPlan: Bool,
        savedDrafts: [TerminalSessionPlan]
    ) -> PlanReply? {
        guard !isPlannerQuestionResponse(text) else { return nil }
        if let sections = planSections(derivedFromFinalText: text) {
            return .complete(sections)
        }
        let textOnly = PlanReply.complete([PlanSection(heading: nil, text: text, points: [])])
        guard isPlannerPlanResponse(text) else {
            return isFreePlanRewrite(text, of: current) ? textOnly : nil
        }
        // The reports of a running implementation may use the plan headings:
        // there, only a whole plan opens a new one.
        guard !(underRunningPlan && current.isEmpty) || isCompletePlanText(text) else {
            return nil
        }
        guard let sectionTexts = planSectionTexts(in: text) else {
            // A partial sequence.
            return current.isEmpty
                ? textOnly
                : planSectionUpdates(in: text, of: current, savedDrafts: savedDrafts)
                    .map(PlanReply.updated)
        }
        // A whole 1...M sequence with a section the strict parser rejects stays
        // one text plan.
        guard sectionTexts.first?.heading == nil else { return textOnly }
        return current.isEmpty || isCompletePlanText(text) ? textOnly : nil
    }

    /// `current` with the plans a partial sequence rewrites, in place; `nil`
    /// unless every section of `text` is a complete new text of the plan of
    /// `current` with the same `Piano N/M` numbers.
    private static func planSectionUpdates(
        in text: String,
        of current: [TerminalSessionPlan],
        savedDrafts: [TerminalSessionPlan]
    ) -> [TerminalSessionPlan]? {
        var plans = current
        var updatedIndices = Set<Int>()
        var takenIDs = Set(current.map(\.id))
        for section in planHeadingSections(in: text) {
            guard let index = current.firstIndex(where: { plan in
                let heading = planHeading(of: plan)
                return heading?.number == section.number && heading?.total == section.total
            }), updatedIndices.insert(index).inserted else {
                return nil
            }
            let points = planPoints(derivedFromFinalText: section.text)
            guard points != nil || isCompletePlanText(section.text) else { return nil }
            let update = PlanSection(
                heading: section.heading,
                text: section.text,
                points: points ?? []
            )
            plans[index] = savedCopy(
                of: update,
                continuing: current[index],
                in: savedDrafts,
                excluding: takenIDs
            ) ?? revisedPlan(
                current[index],
                with: update,
                goal: planGoal(planBaseGoal(of: current[0]), for: update)
            )
            takenIDs.insert(plans[index].id)
        }
        return plans
    }

    /// Whether a plan text the strict parser rejects still holds a whole plan:
    /// both headings, and points that do not start past the first one.
    private static func isCompletePlanText(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        guard lines.contains(where: { isPlannerHeading($0, titled: "specifiche concordate") }),
              let implementation = lines.firstIndex(where: {
                  isPlannerHeading($0, titled: "implementation plan")
              }) else {
            return false
        }
        let firstOrdinal = lines[(implementation + 1)...].lazy.compactMap(leadingOrdinal).first
        return firstOrdinal == nil || firstOrdinal == 1
    }

    /// The number of a numbered line, past its leading Markdown markers.
    private static func leadingOrdinal(_ line: String) -> Int? {
        let item = line.drop { $0.isWhitespace || "#*-".contains($0) }
        let digits = item.prefix { $0.isASCII && $0.isNumber }
        let remainder = item.dropFirst(digits.count)
        guard let delimiter = remainder.first, delimiter == "." || delimiter == ")",
              remainder.dropFirst().first?.isNumber != true else {
            return nil
        }
        return Int(digits)
    }

    /// A plan without headings is rewritten by a reply that keeps at least half
    /// of its words.
    private static func isFreePlanRewrite(
        _ text: String,
        of current: [TerminalSessionPlan]
    ) -> Bool {
        guard !current.contains(where: { isPlannerPlanResponse($0.consolidatedText) }) else {
            return false
        }
        let words = planWords(current.map(\.consolidatedText).joined(separator: "\n"))
        return !words.isEmpty && words.intersection(planWords(text)).count * 2 >= words.count
    }

    private static func isRevision(
        _ text: String,
        of current: [TerminalSessionPlan]
    ) -> Bool {
        let previous = planWords(current.map(\.consolidatedText).joined(separator: "\n"))
        let next = planWords(text)
        let smaller = min(previous.count, next.count)
        guard smaller > 0 else { return false }
        return Double(previous.intersection(next).count) / Double(smaller) >= planRevisionWordOverlap
    }

    /// The words plan versions are compared by: lowercased alphanumeric runs of
    /// four characters or more, without the terms of the plan format.
    private static func planWords(_ text: String) -> Set<String> {
        let formatTerms: Set<String> = [
            "specifiche", "concordate", "implementation", "plan", "piano",
            "dependencies", "none",
        ]
        return Set(
            text.lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
                .filter { $0.count >= 4 && !formatTerms.contains($0) }
        )
    }

    /// `sections` as the next version of `current`: position by position the
    /// plans keep their id and creation date, and the goal stays the original
    /// one.
    private static func revisedPlans(
        _ current: [TerminalSessionPlan],
        with sections: [PlanSection],
        savedDrafts: [TerminalSessionPlan],
        createdAt: Date
    ) -> [TerminalSessionPlan] {
        let baseGoal = planBaseGoal(of: current[0])
        var takenIDs = Set(current.map(\.id))
        return sections.enumerated().map { index, section in
            let goal = section.heading == nil && current.count == 1
                ? current[0].originalGoal
                : planGoal(baseGoal, for: section)
            let continued = index < current.count ? current[index] : nil
            if let saved = savedCopy(
                of: section,
                continuing: continued,
                in: savedDrafts,
                excluding: takenIDs
            ) {
                takenIDs.insert(saved.id)
                return saved
            }
            return continued.map { revisedPlan($0, with: section, goal: goal) }
                ?? newPlan(section, goal: goal, createdAt: createdAt)
        }
    }

    /// The saved copy a plan of the conversation is: the draft with exactly the
    /// text of `section`, when the plan it would continue is not in the library
    /// itself and no other plan has taken the draft's id.
    private static func savedCopy(
        of section: PlanSection,
        continuing plan: TerminalSessionPlan?,
        in savedDrafts: [TerminalSessionPlan],
        excluding takenIDs: Set<String>
    ) -> TerminalSessionPlan? {
        if let plan, savedDrafts.contains(where: { $0.id == plan.id }) {
            return nil
        }
        return savedDrafts.first { draft in
            draft.consolidatedText == section.text && !takenIDs.contains(draft.id)
        }
    }

    private static func newPlan(
        _ section: PlanSection,
        goal: String,
        createdAt: Date
    ) -> TerminalSessionPlan {
        TerminalSessionPlan(
            id: planID(from: section.points),
            originalGoal: goal,
            consolidatedText: section.text,
            createdAt: createdAt,
            points: section.points
        )
    }

    /// `plan` with the text and points of `section`, the points renamed after
    /// the plan's id.
    private static func revisedPlan(
        _ plan: TerminalSessionPlan,
        with section: PlanSection,
        goal: String
    ) -> TerminalSessionPlan {
        let ids = Dictionary(
            uniqueKeysWithValues: section.points.enumerated().map { index, point in
                (point.id, "\(plan.id)-\(index + 1)")
            }
        )
        return TerminalSessionPlan(
            id: plan.id,
            originalGoal: goal,
            consolidatedText: section.text,
            createdAt: plan.createdAt,
            points: section.points.map { point in
                TerminalSessionPlanPoint(
                    id: ids[point.id] ?? point.id,
                    text: point.text,
                    dependsOn: point.dependsOn.map { ids[$0] ?? $0 },
                    hasExplicitDependencies: point.hasExplicitDependencies
                )
            }
        )
    }

    /// The `Piano N/M` heading that opens the text of `plan`, if any.
    private static func planHeading(
        of plan: TerminalSessionPlan
    ) -> (number: Int, total: Int, heading: String)? {
        plan.consolidatedText
            .components(separatedBy: .newlines)
            .first
            .flatMap(planSequenceHeading)
    }

    /// The goal of `plan` without the sequence heading of its text.
    private static func planBaseGoal(of plan: TerminalSessionPlan) -> String {
        guard let prefix = planHeading(of: plan).map({ "\($0.heading) — " }),
              plan.originalGoal.hasPrefix(prefix) else {
            return plan.originalGoal
        }
        return String(plan.originalGoal.dropFirst(prefix.count))
    }

    /// The latest reply as one text plan, for a conversation without a plan;
    /// `nil` without a reply or when it asks Planner questions.
    private static func latestReplyPlan(
        in messages: [AgentRuntimeMessage],
        savedDrafts: [TerminalSessionPlan],
        createdAt: Date
    ) -> TerminalSessionPlan? {
        guard let index = messages.lastIndex(where: { message in
            message.role == .assistant && message.content.nilIfBlank != nil
        }) else {
            return nil
        }
        let text = plannerAuthoredBlock(messages[index].content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isPlannerQuestionResponse(text) else { return nil }
        if let saved = savedDrafts.first(where: { $0.consolidatedText == text }) {
            return saved
        }
        return TerminalSessionPlan(
            originalGoal: planGoal(in: messages, beforeAssistantAt: index) ?? "Saved plan",
            consolidatedText: text,
            createdAt: createdAt
        )
    }
}
