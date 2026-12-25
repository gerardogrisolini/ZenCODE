# Xcode ACP setup

Xcode can run `zen` as an ACP stdio coding agent.

## Prerequisites

1. Install `ZenCODE` and run the setup once. `zen` does not open it
   automatically:

   ```bash
   zen --setup
   ```

2. If you want the optional Xcode-native tools, install their macOS-only feature package:

   ```bash
   zen --install-features xcode-tools
   ```

   The Xcode MCP implementation is not part of the `zen` executable or the root
   SwiftPM graph. It runs through the separately installed
   `xcode-tools-feature` process.

   Xcode also passes its own `xcode-tools` MCP server to every ACP session.
   With the `xcode-tools` feature installed and enabled, `zen` does not start
   that server, even when the session's agent does not select the feature:
   the session uses the feature's tools, named `xcode.*`, so `zen` opens a
   single connection to Xcode, which asks for the MCP consent once, and the
   changes the tools make to files show their diffs and artifacts like local
   writes. A read-only profile (`Planner`, `Reviewer`, `Reporter`, or a
   read-only one of your own) is not given the four tools that change files,
   `xcode.XcodeWrite`, `xcode.XcodeUpdate`, `xcode.XcodeRM`, and
   `xcode.XcodeMV`, while the others, `xcode.XcodeMakeDir` included, stay
   available to it. Without the feature installed, the session uses Xcode's own
   server, with tools named `xcode-tools.*` and no diff or artifact for the
   changes they make to files.

3. Make sure the recommended agents exist. The setup can create `Developer`, `Builder`, `Planner`, `Reviewer`, `Reporter`, `Tester`, and `Assistant`.
4. Verify the executable path:

   ```bash
   which zen
   ```

   The default script install usually returns `/usr/local/bin/zen`.

## Add `ZenCODE` in Xcode

1. Open **Xcode**.
2. Open **Xcode > Settings…**.
3. Select **Intelligence**.
4. In **Coding Agents**, click **Add an Agent**.

![Xcode Intelligence settings showing Coding Agents](Images/xcode-intelligence-agents.png)

## Configure the agent

In the agent editor, set:

- **Name**: `ZenCODE`
- **Executable**: the full path returned by `which zen`, for example `/usr/local/bin/zen`
- **Arguments**: `--acp`
- **Interpreter**: leave empty

To pin a specific agent profile, add this environment variable:
- **Name**: `ZENCODE_AGENT_NAME`
- **Value**: `Developer`

![Xcode agent arguments and environment configuration](Images/xcode-agent-arguments.png)

Save the agent.

## Recommended configuration

Use this final configuration:

```text
Name: ZenCODE
Executable: /usr/local/bin/zen
Arguments: --acp
Interpreter: <empty>
Environment:
  ZENCODE_AGENT_NAME=Developer
```

## Agent mentions and commands in the chat

> **A leading `@Agent` mention changes the agent of the whole conversation.**
> `@Planner analyze the parser` does not send a message to a Planner: it makes
> `Planner` the agent of this Xcode conversation, then sends `analyze the
> parser` to it. Every later message also goes to `Planner`, with that
> profile's tools (the `Planner` is read-only), until another mention such as
> `@Developer` switches back.

How a mention works:

- It must be the first word of your message. It matches the id, name, or
  display name of an agent profile, ignoring case, accents, and punctuation:
  `@planner` and `@Planner` are the same mention.
- The conversation takes the profile's instructions, tools, and role, and the
  profile's own model when it sets one. A mention does not update the model
  menu in Xcode.
- The rest of your message is the prompt. The model receives it after the
  context Xcode attaches (project structure, open file), without the mention.
- The change lasts for this conversation only. A new conversation starts again
  with the agent set in `ZENCODE_AGENT_NAME`, or the project's default
  Developer agent.
- A mention can come before a command, such as `@Developer /goal fix the
  build`. The command then runs as that agent.
- A name that matches no profile (`@Nobody …`) is not a mention: the whole
  message goes to the current agent as ordinary text.

Do not confuse it with:

| You type | Effect |
| --- | --- |
| `@Planner analyze X` | Makes `Planner` the agent of the conversation and sends it `analyze X`. |
| `/plan analyze X` | Starts the planning workflow: a read-only Planner sub-agent asks its questions and writes a plan to approve, save, and implement. The conversation's agent does not change. |
| `@agent-name …` in the terminal or in Telegram | Sends a live message to an active agent in the shared chat. It does not change the agent. |

Commands picked from the Xcode command menu (`/goal`, `/plan`, `/review`,
`/tasks`, `/changes`, `/undo`, `/skills`, and `/telegram` while the settings
enable it) run as commands and never reach the model as plain text. Xcode sends
its context (a `<system-reminder>` and the `Project structure …` block) as
separate text blocks before your text, so ZenCODE reads the command, or the
mention, from your own text. A command that starts a turn still passes Xcode's
context to the model before its prompt.

ACP has no skill menu, so `/skills` is the only way to see and choose the
session's prompt skills from the editor. A bare `/skills` answers the installed
catalog as text: one numbered row per skill, the selected ones marked
`[selected]`, then the usage line. `/skills install <url|path>` installs a skill
and adds it to the skills the session runs with. The selection is the session's:
the following messages run with it instead of the ones the agent profile
declares, it is saved with the conversation as soon as you make it and comes
back when you reopen it, also when it is `/skills none`, and a leading `@Agent`
mention drops it, because the profile the conversation is routed to brings its
own skills.

## Troubleshooting

- **Xcode cannot start the agent**: use an absolute executable path, not just `zen`.
- **Xcode tools are unavailable**: install or update `xcode-tools` with `zen --install-features xcode-tools` in Terminal (this also enables the package, so it turns a disabled one back on), keep Xcode open, and approve any MCP/automation prompt shown by Xcode.
- **No model is configured**: run `zen --setup` in Terminal, then start the session in Xcode again.
- **“This provider requires authentication” in Xcode 27 beta 3**: update ZenCODE, select **Continue with ZenCODE**, then retry the session. This is an Xcode ACP compatibility acknowledgment, not provider authentication.

## Standard ACP presentation: scope and verification

ZenCODE emits standard ACP v1 `plan`, `tool_call`, `tool_call_update` and
`available_commands_update` updates. `goal` is always advertised; `review` and
`plan` only when the session's tools allow sub-agents (`plan` also needs the
messaging tools it routes through), and `telegram` while the settings enable
it. `tasks` is advertised too, which reads and controls the session task graph
(`/tasks`, `/tasks show <id>`, `/tasks get <id>`, `/tasks retry <id>`,
`/tasks cancel <id>`, `/tasks clear`), as are `changes` and `undo`, and
`skills`, which lists and selects the session's prompt skills (`/skills`,
`/skills all`, `/skills none`, `/skills <name>`, `/skills <number>`,
`/skills install <url|path>`; `/skills uninstall` still needs the terminal's
menu); textual command responses remain the fallback. The client's Tasks section follows the
graph by itself. A turn publishes it through
its own update pipeline, so the `plan` update never overtakes the content that
turn produced; outside a turn the session keeps an observer of its task-graph
events for its whole life, and a turn that ended by cancellation reconciles the
section at its end. A section is written once per change, and an older graph
never replaces a newer one, while `/tasks` answers with the graph as text on
demand. Creating a delegated agent is distinct from that agent's execution and
from task validation. Failed/blocked/cancelled plan entries are explicitly
labelled because ACP's plan status enum has no matching failure values. A tool
call is described with standard ACP v1 fields only, because clients read `_meta`
for nothing. The `tool_call` carries a readable `title`, the programmatic `name`
(`local.exec`, `xcode.XcodeRead`), the `kind`, the `locations`, and the
tool's arguments as `rawInput`. The title always names the tool, as the one
Telegram shows does: `<tool name> <target>` (`local.exec git diff --check HEAD`,
`local.read Sources/App.swift`, `xcode.XcodeRead App/main.swift`), or the
name alone when the call has no safe target; a payload such as a file's content
or a message is never in it. The `kind` says what the call does, with the
values of ACP v1, and is the same for every client: ZenCODE does not adapt it
to the client that connects. One rule decides it
(`ACPToolKind.of(_:hasFileLocations:)`), which the `tool_call`, its
completion, and a replayed history share. A call that names a location and
changes files of the project is `delete` or `move` when its tool declares so,
and `edit` otherwise. The tools that change files are `local.write`,
`local.append`, `local.replace`, `local.edit`, `local.multiEdit`,
`local.applyPatch`, `local.delete`, `local.move`, `xcode.XcodeWrite`,
`xcode.XcodeUpdate`, `xcode.XcodeRM`, and `xcode.XcodeMV`, the last with its
canonical `sourcePath`/`destinationPath` or the aliases `from`/`to` and
`source_path`/`destination_path`. A client can build the artifact of a changed
file and its diff badge from such a call and its locations. A `git.restore` that
discards changes to named worktree files (`worktree` and `discardChanges`) is
`edit` too, since it rewrites them. A feature tool says so in its contract. A
call that carries none — a feature installed by an earlier version of ZenCODE,
or a history replayed before the feature's tools are listed — takes the file
access the feature catalog declares for its tool (`toolFileAccess`), so these
rows stay file changes with their locations (`delete` and `move` only when the
tool's presentation is known too).
Every other call takes its kind from the presentation its tool declares:
`read` for a tool that reads or inspects, also when the call names no file,
`fetch` for a read whose target is a URL (a web fetch), `search`, and
`execute` for a tool that runs a command or code: `local.exec`, the Git tools
that change the repository or reach a remote (`git.add`, `git.commit`,
`git.fetch`, `git.pull`, `git.push`, `git.stash`, `git.switch`, and a
`git.restore` that is not an `edit`), `swift.build`, `swift.test`, `swift.run`,
`swift.package`, the builds, tests, snippets, and previews of Xcode, and
`feature.build`. Everything else is `other`: a task, a to-do, a memory entry, a
sub-agent, the other changes of a feature package, a browser page, and a
directory creation (`local.mkdir`, `xcode.XcodeMakeDir`), which tracks no file
of the project, as well as a call whose tool declares no presentation. A file a
tool creates is an `edit` whose diff has no `oldText`.

Following the standard has a visible cost in Xcode. Xcode draws a label of its
own for every kind other than `other` and ignores the `title` we send: every
`search` row reads `AgentSearch`, a command row reads `Terminal Command`, a
`read` row is only the chip of the file it names, and a read that names no file
may not be shown at all. This is accepted, so that every client gets the real
kind. A row of kind `other` still shows our title (the row of a `tasks.create`
call reads its tool and the task title). A `session/request_permission`
sends no `kind` at all: its `toolCall` is an update the client merges into the
call announced before it, and it must not change the kind of that row. For the
same reason it does not change the description of a call the client already
shows: then it carries the call's id, `status: pending`, and the consent text,
and nothing else, so the row keeps its title, its location, and its arguments.
A call the client does not show is described by the request itself, as if it
announced it. If a delegated call needs an announcement before its permission
prompt, its row is `execute` for a shell command and `other` otherwise, and a
destructive operation is announced without a file location; the prompt
still describes the operation being authorized. Reloading a conversation uses
the descriptors already known to ZenCODE, so a built-in search keeps its title
and its kind without rediscovering tools. Clients show
neither `name` nor `rawInput`, so the `content` of the `tool_call` is a readable
block: `Tool: <name>`, `Agent: <name>`
for a delegated agent's call, and `Arguments:` with one `key: value` line per
argument, in key order. A value of several lines or longer than 240 characters
shows the start of its first line and how many lines and characters it has;
`rawInput` keeps it whole. ACP replaces the content of a call with the one of
its update, so the `tool_call_update` that completes a call carries the final
`status` and, as `content`, that block again, then the result (text), then, for a
tool that changed files, `Files changed by <tool> [(agent <name>)]:` with one
line per file (`added`, `modified`, or `deleted`, with its line counts), and then
the diffs, so each changed file says which tool and which agent changed it. It
has no `title` (the one of the `tool_call` stays, with no elapsed time), and
neither `rawInput` nor a `rawOutput` that would repeat it. The `toolCall` of a
`session/request_permission` carries `rawInput` only when the client does not
show the call: `command`, `workingDirectory`, and `description`,
`Run shell command in <dir>` for a shell command and `<title> in <dir>` for
every other request (`Push to remote in /tmp/project`). Such a permission has no
original arguments of its own either and describes the operation in `command`
(`delete -r /tmp/x`).

The conversation text is described with standard fields as well. ZenCODE does not
echo your prompt back (Xcode already shows the message you sent), and the session
is titled by your first prompt, once: not by the folder's name, and not renamed
by the prompts after it. Every message of the agent, text or thought, carries the
standard `messageId`: the answer of the model is one message while it streams, the
text that resumes after a new tool call, a thought, or a plan is a new one, and the
answer of a command, the summary of the changed files, a message of the shared
chat written on its own, and a workflow notice are messages of their own, never
joined with the model's answer. An update of a row the client already shows does
not end the message: a sub-agent that works while the model writes does not split
its text. Reopening a conversation replays its messages with ids that are the same
every time.

Each execution of a sub-agent is **one row**: a `tool_call` with the id
`acp:work:<agent>:<execution>`, `kind` `other`, and the agent's name and its
task's title as title (`Worker — Fix the parser`, the name alone without a task),
updated in place with `tool_call_update`. It is the same for every client. Its
`status` is `pending` while the agent is queued, `in_progress` while it works,
`completed` when the execution completes, and `failed` when it fails or the agent
is closed or interrupted first; nothing is written for a row after its final
state. An agent woken up by a message runs another execution, which is a new row.
Each update carries the whole content, because ACP replaces it:

1. the activity, in order: every tool as a list item
   (`- ✓ local.read Sources/App.swift`,
   `- ✗ local.exec swift build — exit_code: 1`, and `- … search.grep foo` while it
   runs, completed in the same item), the comments of the agent as paragraphs, and
   the shared-chat messages it receives with their route label;
2. at the end, the agent's answer or the error, whole, in a block of its own.

A row shows at most 100 entries and about 16,000 characters of activity: the
oldest entries leave first, and a line says how many (`… 12 earlier entries`). A
comment or a message shows at most 2,000 characters.

A tool of a sub-agent also has a row of its own when there is something to do with
it: it changes files of the project and names one (the row opens when the call
starts), it changed files without announcing it, as a shell command can (the row
and its completion are written together, so its diffs show), or it asks for your
consent (see the permission dialogs below). Such a row has the id
`acp:tool:<agent>:<call>`, the title `[agent <name>] <title>`
(`[agent Worker] local.edit Sources/App.swift`), the same content as a call of the
session's own agent (with its `Agent:` line and its
`Files changed by <tool> (agent <name>):` lines), and the same `kind`,
`locations`, `name`, and `rawInput`.

The rows are written inside a prompt and outside one, until their final state,
because a sub-agent keeps working after the prompt that started it ended or was
cancelled. The tasks of a graph, with the attempts of a resumed one, are in the
`plan`, and the session's own calls, the `agent.*` ones included, stay ordinary
rows, except an `agent.message` addressed to you, which shows as its message (see
below).

The live shared chat of the session is presented too, under the route label the
terminal and the macOS app show (`💬 **Worker [18:05:09] → Coordinator**`). A
message a sub-agent sends, to the coordinator, to another sub-agent, or to you, is
an `agent_message_chunk` of its own, and so is every message addressed to you (also
when the coordinator writes to everybody). The `agent.message` call with which the
coordinator writes to you is then not shown, because its title would repeat the
message; one that failed is. What the coordinator writes to a sub-agent is in the
title of that call and in the row of the agent that receives it, as what you write
to a sub-agent is; a message that wakes an agent up is in the row that opens then,
and one that no row can show is a message of its own, so no message is lost.
Reopening a conversation does not replay these messages: there every
`agent.message` call is a row. A message is shown once per incarnation
of the session, and only if it was sent after the incarnation started. ZenCODE only
reads the room, so it drains no mailbox and starts no turn, and the delivery to
the agents does not change. The room is read after every tool the agent or a
delegated agent completes, every 750 ms while a prompt runs, and when the prompt
ends, before the summary of the changed files, which stays the last text section.
The notices of a `/goal` workflow (a question waiting for your reply, a blocked
workflow, a graph still open, a failure that can be resumed) are messages of
their own too, with the text the terminal writes.

Diffs are **per operation**, not a reconstructed end-of-turn summary. When Xcode
advertises the standard ACP filesystem capabilities, `local.read` /
`local.multiRead` read client text, and `local.write` / `local.edit` /
`local.multiEdit` / `local.replace` write through the client rather than bypassing
its buffers. The latter three require both read and write capabilities. No extra
agent, MCP extension or Xcode setting is required. The tool descriptions direct
text edits to these client-backed tools; project structure, builds, tests and
diagnostics continue to use the Xcode tools. Other local operations (including
append, applyPatch, move and delete) retain their filesystem implementation.

For client writes, a complete known preimage is rechecked before the write and the
acknowledged result is reread before emitting a standard diff. This is not atomic
against concurrent editor changes: ACP v1 has no revision-conditional write. A
missing/unreadable preimage is unknown, not proof that a file was absent. Client
errors never fall back to disk; failed verification after an acknowledged write
suppresses the diff without falsely reporting that the write failed. Client-owned
parent-directory handling and actual UI rendering remain client behavior. The
capabilities are checked on every connection and are not persisted.

Without negotiated client access, diffs are **per local operation**. The
local write/edit/replace/multiEdit/append/applyPatch/delete/move paths capture
actual before/committed text. Binary
or unreadable files, directories, failed/rolled-back operations, and opaque
shell/Git/MCP effects retain text instead of inventing a diff. A move is represented
as deletion at the source and a write at the destination. Partial rollback failures
retain their existing explicit error text. No patch string is passed off as a
file's old or new contents. Capture is limited to verified regular files, at most
64 KiB per text and 256 KiB per operation. Snapshot reads and emitted old/new
content have separate cumulative 256 KiB budgets; oversize evidence falls back to
text without truncation. Ordinary tool results without operation evidence keep
only their existing output content, without synthetic diff-unavailable notices.

Concurrent known local commits are serialized. An overlapping opaque execution
suppresses reliable-diff presentation. **After a successful background exec launch,
that conservative suppression lasts until this ZenCODE process exits**, even if
the job later finishes: there is no trustworthy end-of-writers signal here.
Unrelated external writers are outside the in-process attribution guarantee.

Permission dialogs use the root ACP session for delegated requests. Only offered
`allow_once`/`allow_always` choices authorize; cancellation takes precedence over
contradictory selection fields. Legacy response envelopes are still decoded, but
an invented `allow_*` option is not authorization. The client owns the approvals:
`permissions.json` is neither read nor written for its requests, so every call
that needs consent is sent to it, also one approved in the terminal, and it
answers from its own list (in Xcode, Settings > Intelligence > Permissions) or
by asking. An `allow_always` it answers stays in memory until the root session is
closed, in every folder and for every agent of that session; the paragraph that
begins with **Always** in
[Terminal TUI Commands](zen.md#terminal-tui-commands) says what it covers.
`reject_always` is not saved: it stays in memory until the root session is
closed, for that request in its session and folder and, when a delegated agent
asked, for that agent only. Full-access policy remains unchanged. Pending tool
rows do not claim execution while permission is still being requested.

The permission of a delegated agent's tool call stays on the root session and
refers to a call the client knows. A call that changes files of the project
already has its row (see above). For any other one the session writes, right
before the `session/request_permission`, a `tool_call` whose id is
agent-qualified (`acp:tool:<agent>:<call>`), the title, the `locations`, and the
`rawInput` that describe the call, the tool's `name`, the `kind` (`execute` for
a shell command, `other` otherwise), and `status: pending`. The permission that
follows describes the call only when
the client still does not show it, and carries the consent alone otherwise. The
title of a call a permission describes, or an announcement presents, names the
tool as the title of a tool call does: `local.exec git diff --check HEAD` for
the shell, `local.delete: Delete /x` for another tool, and the agent first for
a delegated agent's request (`[agent Worker] local.exec swift build`); the
request's text names the agent too (`Requested by <agent>`). The call then
always receives a final state: a refused, dismissed, or unanswered request ends
it with a `tool_call_update` with `status: failed`, final, so the completion of
the refused tool writes nothing more; an allowed one sets it `in_progress`, and
the completion of the tool closes it with the ordinary completing
`tool_call_update` (status and content). This holds inside a prompt, after its
cancellation, and outside any prompt, because the agent keeps working after the
prompt that started it. A delegated call that needs no consent (an earlier
`Allow Always`, full access) has no request and is presented like any other
delegated call. The calls belong to the session's incarnation: a closed or
replaced session receives no update of a call an older incarnation presented.
When an agent is closed or interrupted while a tool with a row of its own runs,
that row ends with the agent, as `failed`. One case leaves a call open (`pending`
or `in_progress`), because its completion never reaches the session: a session
whose slot Telegram drives when the tool completes (Telegram presents it).

Wire/schema tests **do not demonstrate that Xcode renders these views**. Rendering
must be verified independently in a real Xcode session (plan replacement/clear,
automatic plan updates during and between turns, `/tasks`, parallel agents and
retry, sub-agent rows, shared-chat messages, file diff, command catalog,
permission cancel/deny). The tool-call rows are one of them: each call carries
its ACP kind, and Xcode draws its own label for every kind other than `other`,
so a real session must check what the reading, searching, fetching, and running
rows look like (a read without a file too), that a task, memory, agent, or
feature row shows the title it was given, and that a file the turn edits,
creates, moves, or deletes still offers its artifact and diff badge.
No live-provider/network exercise or Xcode UI verification accompanies these source
changes. Presentation is prompt-scoped for text and for the session's own tool
rows, with no live updates while no ACP prompt is active. The exceptions are the
plan, published by the session's own task-graph observer between turns and by an
explicit `/tasks` with its answer, the rows of the sub-agents, which the session's
own observer follows until their final state, and the workflow notices (the shared
chat is then read after each tool a delegated agent completes). The session starts
to follow its sub-agents as soon as a backend exists, and follows the new one when
the backend is replaced: the agents of the old one end as `failed`. Each execution
has a separate transient identity; previous output cannot complete a later running
turn. Close drains accepted updates before replying; replacement prompt/session
fences suppress stale output.
