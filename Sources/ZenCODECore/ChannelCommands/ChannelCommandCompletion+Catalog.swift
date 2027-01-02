//
//  ChannelCommandCompletion+Catalog.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The first-argument vocabulary of the slash commands.
//

/// Static subcommand vocabulary of the slash commands.
///
/// Every entry mirrors a branch the dispatcher really accepts (see
/// `TerminalChat+Commands` and the individual handlers); nothing here is
/// aspirational, because suggesting a subcommand that then fails to parse is
/// worse than suggesting nothing. Entries that need a further operand are
/// marked `requiresArgument` so accepting them types a separator instead of
/// sending an incomplete line.
///
/// Entries marked terminal-only run in the terminal alone, so the other
/// channels leave them out:
/// - `/sessions tree`, `/sessions branches`, `/sessions checkpoint`: no other
///   channel's handler runs them, so the shared `/sessions` would save the
///   session under that name.
/// - `/tools logs`: the terminal's panel of the recent tool calls.
extension ChannelCommandCompletion {
    /// A first argument of the catalog.
    struct Argument: Sendable {
        let suggestion: ChannelCommandSuggestion
        /// Only the terminal runs it.
        let isTerminalOnly: Bool
    }

    /// The first-argument rows of `command`; empty for a command without a
    /// static vocabulary.
    ///
    /// - Parameter includingTerminalOnly: Whether the arguments only the
    ///   terminal runs are included.
    static func argumentSuggestions(
        for command: String,
        includingTerminalOnly: Bool
    ) -> [ChannelCommandSuggestion] {
        (argumentsByCommand[command] ?? [])
            .filter { includingTerminalOnly || !$0.isTerminalOnly }
            .map(\.suggestion)
    }

    /// Whether `command` also completes the slots after its first argument.
    ///
    /// `/cron` does: its operands (schedule, cron fields, entry number,
    /// mail recipient) form a small static grammar, whereas the later operands
    /// of most other commands are free-form ids, paths or text. `/review` does
    /// for its free-form focus, whose every word keeps the `<focus>` guide.
    static func completesLaterArguments(of command: String) -> Bool {
        command == "/cron" || command == "/review"
    }

    /// Rows for a slot after the first argument.
    ///
    /// `precedingArguments` are the complete arguments before the token under
    /// the cursor (the subcommand first) and `prefix` is that token up to the
    /// cursor. The result is final: already matched against `prefix` and
    /// ordered, because its guide rows are placeholders the prefix must not
    /// filter out. Every command other than `/cron` and `/review` yields
    /// nothing.
    static func laterArgumentSuggestions(
        for command: String,
        precedingArguments: [String],
        prefix: String
    ) -> [ChannelCommandSuggestion] {
        switch command {
        case "/cron":
            return cronLaterArgumentSuggestions(precedingArguments: precedingArguments, prefix: prefix)
        case "/review":
            // The focus is free-form text: every word of it keeps its guide.
            return argumentSuggestions(for: command, includingTerminalOnly: true)
        default:
            return []
        }
    }

    static let argumentsByCommand: [String: [Argument]] = [
        "/sessions": [
            argument("save", "save the current session"),
            argument("new", "start a new session"),
            argument("compact", "compact the context"),
            argument("delete", "delete a saved session"),
            argument("tree", "show the checkpoint tree", terminalOnly: true),
            argument("branches", "list branch leaves", terminalOnly: true),
            argument("checkpoint", "create a checkpoint", terminalOnly: true),
            argument("restore", "restore from a checkpoint")
        ],
        "/memory": [
            argument("context", "show the memory block of the last prompt"),
            argument("verify", "check memory entries against the checkout")
        ],
        "/tasks": [
            argument("status", "show the task graph"),
            argument("list", "list tasks"),
            argument("ls", "list tasks"),
            argument("show", "show one task by id", requiresArgument: true),
            argument("get", "show one task by id", requiresArgument: true),
            argument("retry", "retry a failed task", requiresArgument: true),
            argument("cancel", "cancel a task", requiresArgument: true),
            argument("clear", "clear the task graphs")
        ],
        "/plan": [
            argument("save", "persist the current plan and its queue"),
            argument("load", "restore the first unfinished saved draft"),
            argument("list", "list saved plans"),
            argument("delete", "delete saved plans by id, prefix, or all", requiresArgument: true),
            argument("status", "show plan progress"),
            argument("approve", "approve and start the plan"),
            argument("clear", "discard the active plan in this session")
        ],
        "/agents": [
            argument("list", "list agent profiles"),
            argument("ls", "list agent profiles"),
            argument("status", "list agent profiles")
        ],
        "/tools": [
            argument("all", "select all tool groups"),
            argument("none", "clear the tool selection"),
            argument("off", "clear the tool selection"),
            argument("clear", "clear the tool selection"),
            argument("disabled", "clear the tool selection"),
            argument("logs", "view the recent tool execution logs", terminalOnly: true)
        ],
        "/feature": [
            argument("list", "enable/disable features"),
            argument("ls", "enable/disable features"),
            argument("status", "print known features"),
            argument("reload", "reload feature packages"),
            argument("enable", "enable a feature by id", requiresArgument: true),
            argument("disable", "disable a feature by id", requiresArgument: true),
            argument("edit", "edit a feature by id", requiresArgument: true),
            argument("modify", "edit a feature by id", requiresArgument: true),
            argument("update", "edit a feature by id", requiresArgument: true),
            argument("promote", "promote a feature by id", requiresArgument: true),
            argument("delete", "delete a feature by id", requiresArgument: true),
            argument("build", "build a feature by id", requiresArgument: true),
            argument("validate", "validate a feature by id", requiresArgument: true)
        ],
        "/attach": [
            argument("list", "show pending attachments"),
            argument("delete", "remove pending attachments", requiresArgument: true)
        ],
        "/changes": [
            argument("diff", "include patches"),
            argument("--diff", "include patches")
        ],
        "/undo": [
            argument("file", "undo the last change of a file", requiresArgument: true),
            argument("turn", "undo a turn by its /artifacts number", requiresArgument: true),
            argument("task", "undo a delegated task's changes", requiresArgument: true)
        ],
        "/stats": [
            argument("today", "today"),
            argument("week", "today and the 6 days before"),
            argument("month", "the current calendar month"),
            argument("all", "everything recorded"),
            argument("bindings", "capability advice for the model bindings")
        ],
        "/telegram": [
            argument("on", "start Telegram control"),
            argument("off", "stop Telegram control")
        ],
        "/review": [
            guide("<focus>", "optional: what the review stresses, e.g. security or a path")
        ],
        "/cron": [
            argument("list", "show scheduled prompts with their numbers"),
            argument(
                "add",
                "[-json] [-agent <name>] <schedule> [-f <path>] <prompt>",
                requiresArgument: true
            ),
            argument("remove", "<n> · delete entry n from /cron list", requiresArgument: true),
            argument("run", "<n> · run entry n now, as cron would", requiresArgument: true),
            argument("mailto", "[address|none|default] · where cron mails results")
        ],
        "/voice": [
            argument("on", "start live voice"),
            argument("off", "stop live voice"),
            argument("pause", "close the microphone and stop the spoken answer"),
            argument("resume", "listen again")
        ],
        "/live": [
            argument("on", "start the conversation with GPT-Live"),
            argument("off", "end the conversation"),
            argument("pause", "close the microphone and stop the spoken answer"),
            argument("resume", "go on with the conversation")
        ],
        "/skills": [
            argument("all", "select all installed skills"),
            argument("none", "clear the skill selection"),
            argument("add", "install from GitHub or a local path", requiresArgument: true),
            argument("install", "install from GitHub or a local path", requiresArgument: true),
            argument("uninstall", "uninstall selected app-installed skills")
        ]
    ]

    private static func argument(
        _ command: String,
        _ summary: String,
        requiresArgument: Bool = false,
        terminalOnly: Bool = false
    ) -> Argument {
        Argument(
            suggestion: ChannelCommandSuggestion(
                command: command,
                summary: summary,
                requiresArgument: requiresArgument
            ),
            isTerminalOnly: terminalOnly
        )
    }

    /// A guide row of the catalog: it names what a free-form slot expects and
    /// is never inserted.
    private static func guide(_ command: String, _ summary: String) -> Argument {
        Argument(
            suggestion: ChannelCommandSuggestion(command: command, summary: summary, isGuide: true),
            isTerminalOnly: false
        )
    }
}
