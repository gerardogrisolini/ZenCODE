//
//  ZenCODEACPBridge+AvailableCommands.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The slash commands an ACP session advertises (available_commands_update)
//  and their publication when they change.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    func availableCommandsUpdate(for session: SessionState) -> JSONValue {
        .object([
            "sessionUpdate": .string("available_commands_update"),
            "availableCommands": Self.availableCommands(allowedToolNames: session.allowedToolNames)
        ])
    }

    /// The commands of a session with the grant `allowedToolNames`.
    static func availableCommands(allowedToolNames: Set<String>?) -> JSONValue {
        var commands: [JSONValue] = [.object([
            "name": .string("goal"),
            "description": .string("Work until the goal is complete or genuinely blocked"),
            "input": .object(["hint": .string("Goal to achieve")])
        ])]
        if subAgentsAreAvailable(to: allowedToolNames) {
            commands.append(.object([
                "name": .string("review"), "description": .string("Review with delegated agents"),
                "input": .object(["hint": .string("Instructions or subcommand")])
            ]))
        }
        // `/plan` starts a Planner discussion, which needs the messaging tools
        // as well: advertising it to a session that would refuse it only makes
        // the client offer a command that cannot run.
        if subAgentsAreAvailable(to: allowedToolNames, requiresMessaging: true) {
            commands.append(.object([
                "name": .string("plan"), "description": .string("Create or manage a plan"),
                "input": .object(["hint": .string("Instructions or subcommand")])
            ]))
        }
        commands.append(.object([
            "name": .string("tasks"),
            "description": .string("Show the session task graph, and retry, cancel, or clear its tasks"),
            "input": .object(["hint": .string("status, show <id>, retry <id>, cancel <id>, or clear")])
        ]))
        commands.append(.object([
            "name": .string("changes"),
            "description": .string("Show the files changed by the last turn, with their patches on request"),
            "input": .object(["hint": .string("diff to include the patches")])
        ]))
        commands.append(.object([
            "name": .string("undo"),
            "description": .string("Revert the file changes of the last turn, or of a file, a turn, or a task"),
            "input": .object(["hint": .string("file <path>, turn <n>, or task <id>")])
        ]))
        // The client has no skill menu of its own: this is the only way to see
        // and select the session's prompt skills from the editor (see
        // `ZenCODEACPBridge+SkillsCommand.swift`).
        commands.append(.object([
            "name": .string("skills"),
            "description": .string("List the installed prompt skills, and select them"),
            "input": .object(["hint": .string("all, none, a skill name or number, or install <url|path>")])
        ]))
        if isTelegramCommandVisible() {
            commands.append(.object([
                "name": .string("telegram"),
                "description": .string("Telegram status, or turn it on/off for this session"),
                "input": .object(["hint": .string("on or off")])
            ]))
        }
        return .array(commands)
    }

    func publishAvailableCommands(sessionID: String, epoch: UInt64) async {
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        let update = availableCommandsUpdate(for: session)
        guard session.presentedCommands != update else { return }
        sessions[sessionID]?.presentedCommands = update
        await writer.sendSessionUpdate(sessionID: sessionID, update: update)
    }
}
