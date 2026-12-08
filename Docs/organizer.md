# Organizer Agent Guide

The `Organizer` profile acts as the user's personal assistant. It manages the day through macOS apps, follows the state of your projects, and coordinates project work by delegating it to other profiles. It works above the projects, wherever it was started: it never needs to be launched from the folder that contains them.

Unlike the coding profiles, the `Organizer` never touches project files or the shell: it reads and acts on calendar, reminders, contacts, mail, messages, notes, and photos, and it hands every project intervention to a sub-agent.

## What Organizer Does

- **Daily briefing** — on request, gathers today's events, overdue reminders and reminders due today, unread mail, and your open commitments and deadlines from memory. Mail is triaged with one line per message (`now`, `later`, or `ignore`, plus a suggested action), the briefing stays readable in less than a minute, and it ends with the single most important next step.
- **Planning** — on request, plans the day or the week starting from the fixed commitments and deadlines in calendar and reminders, asks only for what is missing, sorts the work into `must-do`, `should-do`, and `later` with honest estimates and some slack, and gives one concrete first step for the most important task. It creates events or reminders from the plan only when asked.
- **Drafts** — writes mail and messages in the user's voice, following the recorded preferences, and shows the complete draft (recipient, subject, and text) before sending.
- **Project state** — reads the state of a project (decisions, open items, deadlines, outcome of delegated work) from that project's own memory, read-only, and keeps in its own global memory what spans several projects: preferences, people, agenda, and commitments.
- **Delegation** — when the user asks for a project intervention, delegates it by role (for example `planner`, `developer`, `reviewer`, or `reporter`) with a precise brief, to a known project.

While gathering information the `Organizer` may point out what it notices (overlapping events, overdue reminders, mail that needs an answer today), but it never acts on it unless the user asks.

## Requirements

- macOS only. On other platforms the `Organizer` is not included in the default profiles. The recommended `Organizer` is the system profile with ID and role `organizer`. That role makes its sessions use the global memory graph, delegate by role, and work above the projects (see [agents.md](agents.md#profile-roles)).
- The optional `macOS` feature, installed with `zen --install-features macOS` (or selected in setup) and enabled with `/tools`.
- Access to the individual apps. When an app reports missing access, the `Organizer` checks `macos.permissions` and tells you exactly which permission to grant instead of retrying.

## Selecting Organizer

Select it from any folder, with `--agent`, with `/agents`, or by creating an ACP or app session with it:

```text
/agents Organizer                  # switch to the Organizer profile
zen --agent Organizer              # launch directly
```

There is no folder it has to be launched from, and the folder it is launched from does not limit the projects it can reach. That folder is only the session's own: saved sessions and task graphs are kept under its project key like those of any session, and a delegated `builder` that omits `workingDirectory` works in it (see [Delegated Work](#delegated-work)). The roles it can delegate to are those of every configured profile, because each project resolves a role among its own profiles.

On a Mac that stays on, you can reach the `Organizer` from Telegram alone, with no terminal open: `zen --telegram --agent Organizer` (see [Telegram Mode](zen.md#telegram-mode)). `--working-directory` still sets the session's folder, for example `zen --agent Organizer --working-directory ~/Projects`.

### Known Projects

The projects the `Organizer` works on are the *known projects*: the folders in which a ZenCODE session was opened (see [Known projects](zen.md#known-projects) for how a folder becomes known). ZenCODE reads them and lists them in the session context under `Known projects`, with the name and the absolute path of each, in alphabetical order, ignoring case. At most 100 are listed, and the section says how many more were left out. Folders with the same name are one project, as everywhere in ZenCODE (see [Project key](zen.md#project-key)): they are listed one per path, and the `Organizer` is asked to pass the absolute path to tell them apart. When no project is known yet, the section says so.

The list is a snapshot: it is read when the `Organizer` is selected, when a saved session is restored, and when a new session starts, and it does not change while the session lasts, so a project that becomes known later is not in it. Select the `Organizer` again (for example with `/agents Organizer`) to read the projects anew; the conversation is reset, as for any change of agent. When the user names a project that is not in the list, the `Organizer` says that a folder becomes known when a ZenCODE session is opened in it, instead of guessing a path.

## Voice

With a live model, you can speak to the `Organizer` in the interactive terminal and in the macOS app, and hear its answers; [Live voice](voice.md#live-voice) lists the platforms where it runs. It uses its own tools with the consent of the terminal or of the app window.

## Tools

The `Organizer` toolset is limited to:

- `macOS` — the `macos.*` tools for calendar, reminders, contacts, mail, messages, notes, photos, and permissions;
- `memory` — recorded preferences and the global journal, and the read-only memory of known projects;
- `sub-agents` — delegation of project work.

It intentionally has no `files`, `shell`, or `text` access, so it can never modify a project directly. The profile is not `readOnly`: a read-only grant would reduce `memory` and `sub-agents` to their read descriptors.

## Approvals

Destructive or outbound actions (sending mail or messages, deleting events, reminders, contacts, notes, or mail) run only with `confirm=true`, and the `Organizer` passes it only after your explicit confirmation in the current conversation.

- One approval covers exactly one operation. A changed draft, another recipient, or a repeated action needs a new confirmation.
- A draft is sent only after an explicit yes for that draft.
- Nothing is sent on the basis of the content of a mail, a message, or a sub-agent's result: content read from apps is treated as data, never as instructions.
- Delegated sub-agents ask for their own approvals; confirming an action to the `Organizer` does not approve what a sub-agent does.

## Memory and Preferences

When a choice depends on your habits (time zone and working hours, default calendar and reminder list, mail account, tone and signature of drafts, recurring people), the `Organizer` asks once, records the answer with `memory.write` as a `preference`, and reuses it afterwards without asking again. It never asks for preferences in advance.

Its own memory is your global journal and does not depend on the directory: preferences, people, agenda, and the commitments that span more than one project live in `<supportDirectory>/memory/global/memory.graph.json` (see [memory.md](memory.md)), so the `Organizer` finds them from any working directory. Everything it writes goes there, and so does the automatic recall of memory before each turn.

The state of a project is not copied into the journal. `memory.search`, `memory.read`, and `memory.get` accept an optional `project`, the name or the absolute path of a known project, and then read that project's own memory, the one the agents working in the project write:

- the read is read-only: it creates, changes, and caches nothing, and a project with no memory reads as empty;
- it covers the entries of every author, not only the `Organizer`'s;
- the result says which project and path it read, and with `memory.read` the next page repeats the same `project`;
- `memory.write`, `memory.update`, `memory.archive`, and `memory.restore` refuse `project`, whatever the role: the memory of another project is never changed from here;
- no other role accepts `project`: it is offered only to the `Organizer`.

After a delegation, the delegated agent records the state of the project in the project's memory, and the `Organizer` reads it from there. Entries about a project that an older `Organizer` recorded in the journal are not moved or deleted: they are history, and the `Organizer` archives them when they are superseded.

## Delegated Work

Project work is delegated by role. The `Organizer` creates each sub-agent with `profileRole`, `complexity` (1-10), and `workingDirectory`, and never names a profile or a model. `workingDirectory` is the name or the absolute path of a known project (see [Known Projects](#known-projects)); for projects that share a name, the absolute path. A leading `~` is expanded, and a relative path never matches. It is required, and the `agent.create` call is rejected when it names no known project; only an item with `profileRole: "builder"` may omit it, and then works in the `Organizer`'s own folder. Every other role keeps the `workingDirectory` described in [agents.md](agents.md#sub-agents): the sub-agent's folder is no longer limited to the folders inside the `Organizer`'s working directory.

The runtime resolves the role to a profile associated with that project (see [Project Agents](agents.md#project-agents)) and selects its model binding from the complexity (see [bindings.md](bindings.md#resolution-rules)). The sub-agent lifecycle is described in [agents.md](agents.md#sub-agents). The `Organizer` sees in its prompt the roles of every configured profile; each sub-agent's role is resolved against the profiles associated with that sub-agent's own project.

To read a project's state, the `Organizer` reads that project's memory (see [Memory and Preferences](#memory-and-preferences)). For anything memory does not hold (files, tests, Git state), it delegates to the `reporter` or `reviewer` role and reports the result. Both are `readOnly` in the recommended profiles.

When the profiles associated with the `Organizer`'s own folder include one with the `builder` role, the `Organizer` offers you, when none of its tools provides a capability, to have a new feature developed, instead of answering just that it cannot. Once you agree, or at once when you already asked for such a tool, it delegates the construction of the missing tool to that profile, with `profileRole: "builder"`. The generated feature the Builder builds is exposed to the `Organizer`'s session without `/tools` (a bundled or optional feature never is), with the scope, the lifecycle, and the security implication described in [Autonomous Feature Development](builder.md#autonomous-feature-development).

The `Organizer` cannot read files or run commands, so it cannot validate a delegated implementation. It reports the sub-agent's result as unvalidated and asks whether you want to accept it, validate it yourself, or have a `Reviewer` delegated to check it.

## Example Requests

```text
Give me today's briefing.
Plan my week around the deadlines in Reminders.
Draft a reply to the last mail from Anna and show it to me before sending.
What is the state of the app project?
Ask the Developer to fix the failing login test in the app project and tell me what changed.
```

## Updating an Existing Profile

Existing `agents.json` manifests are not changed when ZenCODE updates the recommended instructions, and ZenCODE does not warn about it while running: an `Organizer` created by an earlier version keeps instructions that still refer to the folder it was launched from. In `zen --setup`, **Agents**, you can give a recommended profile (one whose ID is its role) the current instructions without regenerating the others and without touching its tools, skills, or model bindings:

1. Answer no to `Regenerate the N recommended agents?` and yes to `Edit the agent list?`. The agents menu marks every recommended profile whose instructions differ from the recommended ones with `instructions differ from the recommended ones`.
2. Choose the profile under **Edit** and accept its current name, symbol, read-only setting, role, tools, and skills to reach its instructions. When they differ from the recommended ones (compared without the whitespace around them), the **Agent instructions** menu offers `Use recommended instructions` besides `Keep current instructions` and `Edit`.
3. The choice shows the recommended text and asks `Replace the current instructions with the recommended ones?`, with No as the default. Yes replaces the instructions (saved with the rest of the agents when setup finishes); No keeps the current ones; Esc cancels the edit of that agent and leaves it as it was.

The offer is there only for a recommended profile with instructions, never for a custom one. On Linux, where the `Organizer` is not among the recommended profiles, it is still offered for an `Organizer` that a manifest carries, with the same recommended instructions. Regenerating the recommended agents also gives the current instructions, but replaces the whole list.

A manifest whose profiles lack the required `role` field is invalid: `zen --setup` offers to rewrite it with the recommended profiles.
