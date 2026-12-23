//
//  AgentConfiguration+HelpText.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension AgentConfiguration {
    public static let helpText = """
    ZenCODE

    Autonomous ZenCODE CLI and ACP agent.

    Usage:
      zen [--setup] [--tui] [--telegram] [-p PROMPT] [-f PATH] [--jsonl] [--acp] [--agent NAME] [--model MODEL_ID] [--working-directory PATH] [--worktree NAME] [--skills LIST]

    Modes:
      --tui                  Human terminal chat (default).
      -p, --prompt PROMPT    Run one headless text prompt.
      -f PATH                Run one headless prompt read from a file (absolute path). With -p, the file is added as context.
      --jsonl                Emit headless events and the result as JSON Lines (use with -p/--prompt or -f).
      --acp                  ACP JSON-RPC over stdio for compatible clients.
      --telegram             Run the session from the linked Telegram chat, without the TUI (Telegram must be set up and paired with zen --setup).
      --setup                Open the interactive setup and exit. Requires an interactive terminal; cannot be combined with other options, except --acp with its base options (--agent, --model, --working-directory, --skills, --max-tool-rounds, --max-output-tokens), as ACP terminal authentication launches it.

    Agent runtime:
      --agent NAME           Agent profile from ~/.zencode/agents.json. Default is used when omitted.
      --model MODEL_ID        Configured model id <provider>:<model> (for example openrouter:openrouter/auto or chatgpt:gpt-5) or its model name. Overrides the agent-selected model for this run.
      --working-directory PATH
                              Working directory for local tools. Default: current directory, or home when launched from the executable directory.
      --worktree NAME         Work in the Git worktree NAME of the repository (created in <support>/worktrees on first use); terminal and --ui only.
      --skills LIST           Initial skill selection by name/number, all, or none. In the TUI use /skills to change or install skills.
      --max-tool-rounds N     Maximum model/tool loop rounds per prompt. Default: \(AgentToolRoundPolicy.defaultMaxToolRounds).
      --max-output-tokens N   Maximum generated tokens per model call. Default: model default.

    Tool discovery:
      In the TUI, use /agents to switch agent profiles without restarting the TUI.
      In the TUI, use /tools to enable local, shell, search, git, memory, sub-agent, or optional feature tools.
      In the TUI, use the Builder agent to create and manage generated Swift feature packages with /feature.
      In the TUI, use /skills to select prompt skills installed by the app or install a skill from GitHub or a local folder.
      In the TUI, use /attach to add image or video files to the next prompt.
      In the TUI, use /changes to review tracked file changes and /undo to revert the latest tracked changes.
      In the TUI, delegated sub-agent status is shown automatically in the chat flow.
      In ACP mode, clients pass the enabled tools to the agent runtime.
      Figma MCP tools are added when the local Figma desktop MCP server exposes tools.

    Environment:
      ZENCODE_AGENT_NAME           Agent profile from ~/.zencode/agents.json. Default is used when omitted.
      ZENCODE_AGENT_MODEL          Configured model id <provider>:<model> or its model name. Overrides the agent-selected model for this run.
      ZENCODE_AGENT_CWD            Working directory for local tools.
      ZENCODE_AGENT_SKILLS         Initial chat skill selection by name/number, all, or none.

    With -p or -f, piped stdin is supplied as additional context.
    In ACP mode stdout contains only ACP JSON-RPC messages. In headless mode stdout contains only the final assistant text, unless `--jsonl` is supplied.
    `--jsonl` is ignored with `--help`, `--version`, `--doctor`, and `--install-features`; those meta-commands keep their normal textual output and exit code.

    Example:
      zen --jsonl -p "Summarize the current changes"
    """
}
