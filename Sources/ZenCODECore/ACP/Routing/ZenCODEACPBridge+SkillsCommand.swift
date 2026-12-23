//
//  ZenCODEACPBridge+SkillsCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  ACP answer to /skills: the installed prompt skills, the selection a client
//  with no skill menu makes by naming one, and the usage line.
//

import Foundation
import ZenCODERuntime

/// `/skills` in an ACP session, on the shared command
/// (``ChatSessionController/runSkillsCommand(line:)``).
///
/// ACP has no skill menu: the interaction host of an ACP slot offers consent
/// only, so the shared command would answer its non-interactive text — the
/// selected skills and the usage line — for every line that carries no
/// argument, leaving a client unable to name a skill it cannot see. A bare
/// `/skills` therefore answers the installed catalog here, as the terminal's
/// menu lists it: one row per installed skill, numbered as the shared parser
/// numbers them, the selected ones ticked, then the skills the agent's profile
/// declares that are not installed, then what could not be loaded, if
/// anything, and the usage line. Every line
/// with arguments runs the shared command on the selection the session runs
/// with, handed to the controller first, so `all`, `none`, a skill name, a
/// number, and `install <url|path>` mean what they mean in the terminal —
/// `install` adds to that selection — and `uninstall` answers the refusal of
/// the menu an ACP host cannot show.
///
/// The selection a line applies is kept for the incarnation
/// (``ZenCODEACPBridge/SessionState/skillOverride``), so the turn that follows
/// runs it instead of the ones the profile declares
/// (``ZenCODEACPBridge/effectiveAgentSkills(sessionID:selectedAgent:)``). The
/// session is saved at once, best effort, so the choice survives a process that
/// ends before another turn (a conversation without turns still saves nothing),
/// and the command list is published again, because a client that shows the
/// skills of the session has to see a change.
extension ZenCODEACPBridge {
    static let skillsCommandToken = "/skills"

    /// The answer to the `/skills` line `line` of the prompt that holds the
    /// reservation `promptID`.
    func routeACPSkillsCommand(
        _ line: String,
        sessionID: String,
        epoch: UInt64,
        promptID: UUID,
        fence: ChatCommandFence
    ) async throws -> ACPCommandTurnRoute {
        guard let session = await reservedPromptSession(sessionID: sessionID, epoch: epoch, promptID: promptID) else {
            throw CancellationError()
        }
        let controller = session.controller
        let arguments = ChatCommandRegistry.arguments(from: line, commandPrefix: Self.skillsCommandToken)
        guard !arguments.isEmpty else {
            let available = await controller.availableSkills()
            let issues = await controller.skillCatalogIssues()
            // The selection is what the turns run with, not the controller's
            // menu state: ACP applies the profile's skills to the runner
            // without ever filling that menu.
            let selected = effectiveAgentSkills(
                sessionID: sessionID,
                selectedAgent: session.selectedAgent
            )
            // Only a session without a `/skills` selection runs with the
            // profile's skills, so only then is a missing one worth naming.
            let profile = sessions[sessionID]?.skillOverride == nil
                ? session.selectedAgent ?? configuration.selectedAgent
                : nil
            return .immediate(Self.skillsCatalogText(
                available: available,
                selected: selected,
                issues: issues,
                notInstalled: profile?.uninstalledSkillNames(availableSkills: available) ?? []
            ))
        }

        let effectiveSkills = effectiveAgentSkills(
            sessionID: sessionID,
            selectedAgent: session.selectedAgent
        )
        let outcome = try await Self.performFenced(fence, on: controller) {
            await controller.adoptSkillSelection(effectiveSkills)
            return await controller.runSkillsCommand(line: line)
        }
        if Self.appliesSkillSelection(outcome.notices) {
            let selectedSkills = await controller.selectedPromptSkills()
            // The selection outlives this answer: the next prompt applies it
            // instead of the profile's skills.
            updateLiveSession(id: sessionID, epoch: epoch) { live in
                live.skillOverride = selectedSkills
            }
            // Saved now: the process may end before the next turn does.
            if let snapshot = await sessionRunner.snapshotSession(id: sessionID) {
                await saveSession(sessionID: sessionID, epoch: epoch, snapshot: snapshot)
            }
            await publishAvailableCommands(sessionID: sessionID, epoch: epoch)
        }
        return .immediate(outcome.notices
            .map { Self.acpText(for: $0, context: .skills) }
            .joined(separator: "\n"))
    }

    /// Whether the notices of a `/skills` line report a selection it applied,
    /// as opposed to the refusals of a menu it cannot show, or a failure.
    static func appliesSkillSelection(_ notices: [ChatSessionNotice]) -> Bool {
        notices.contains { notice in
            switch notice {
            case .selectedSkills, .skillInstalled, .skillsUninstalled:
                return true
            default:
                return false
            }
        }
    }

    /// `/skills` as ACP answers it: the selected skills, the installed ones
    /// numbered and ticked, the names `notInstalled` of the skills that are
    /// missing, what the catalog could not load, and the usage line.
    ///
    /// The numbers are the shared parser's: `/skills <number>` names the row
    /// with that number in `available`, which is the catalog order a selection
    /// is parsed against.
    static func skillsCatalogText(
        available: [PromptSkill],
        selected: [PromptSkill],
        issues: [PromptSkillCatalogIssue] = [],
        notInstalled: [String] = []
    ) -> String {
        var lines = [sharedText(for: .selectedSkills(selected))]
        if available.isEmpty {
            lines.append(sharedText(for: .noPromptSkillsInstalled))
        } else {
            let selectedNames = Set(selected.map(\.canonicalName))
            lines.append("Installed prompt skills:")
            for (index, skill) in available.enumerated() {
                let canonicalName = skill.canonicalName == skill.title
                    ? ""
                    : " (\(skill.canonicalName))"
                let marker = selectedNames.contains(skill.canonicalName) ? " [selected]" : ""
                lines.append("  \(index + 1). \(skill.title)\(canonicalName)\(marker)")
            }
        }
        if !notInstalled.isEmpty {
            lines.append(sharedText(for: .skillsNotInstalled(notInstalled)))
        }
        if !issues.isEmpty {
            lines.append(sharedText(for: .skillCatalogIssues(issues)))
        }
        lines.append(sharedText(for: .skillSelectionUsage))
        return lines.joined(separator: "\n")
    }

    /// The shared text of `notice`, without the trailing newline the terminal
    /// writes after it.
    private static func sharedText(for notice: ChatSessionNotice) -> String {
        ChatSessionNoticeText.text(for: notice)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
