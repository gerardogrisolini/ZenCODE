# Agents and Sub-Agents

How agent profiles work and how the runtime delegates to sub-agents.

- Model bindings, capability routing, and the bindings table: [bindings.md](bindings.md).
- Per-profile guides: [builder.md](builder.md), [planner.md](planner.md), [reviewer.md](reviewer.md), [reporter.md](reporter.md). The `Assistant` profile has no guide of its own: it is described under [Recommended Profiles](#recommended-profiles).

## Agent Profiles

A profile is the persisted configuration that defines how a model session
behaves. Profiles live in `~/.zencode/agents.json` and are loaded at session
start by `AgentProfileStore`.

| Field | Purpose |
| --- | --- |
| `id` | Stable identity. A system profile has its role as ID (`developer`, `planner`, …); custom profiles have any other ID (setup generates a UUID). It has no other meaning |
| `name` | Human- and model-visible label; any text, with no meaning |
| `role` | **Required.** One of `developer`, `builder`, `generic`, `planner`, `reviewer`, `reporter`, `tester`: the only field that determines the kind of agent (see [Profile Roles](#profile-roles)) |
| `instructions` | System-prompt fragment defining the role and constraints |
| `tools` | Allowed tool groups and feature packages |
| `readOnly` | Enforces only non-mutating core tools and feature tools (`false` by default); see [Sub-Agents](#sub-agents) |
| `skills` | Optional prompt skills from the app catalog, as `[{"name": "swift-review"}]`. A skill is identified only by its name (the `name:` of its `SKILL.md`), compared without regard to case, accents, or the punctuation between its words (`pdf_tools`, `PDF Tools`, and `pdf-tools` name the same skill); `title`, `summary`, and `symbolName` are optional descriptive metadata that never take part in the match. `name` is required: an entry without it, such as the former `{"id": "<hash>"}`, makes `agents.json` invalid (there is no migration), and `zen --setup` offers to rewrite the file after showing the reason, keeping a copy as `agents.json.invalid` |
| `modelBindings` | Models explicitly authorized for the profile — see [bindings.md](bindings.md) |
| `defaultModelBindingID` | Profile default for direct/profile-selected sessions; delegation still names a binding explicitly |
| `symbolName` | SF Symbol shown in the TUI picker (presentational only) |

Select a profile with `/agents` (menu, `<name>`, or `<number>`) or `--agent <name>`
at launch. Switching to a different profile resets the conversation so the new
system prompt and tools apply cleanly. The `/agents` menu also associates
profiles with the current project; see [Project Agents](#project-agents).

Profile IDs and names share one case- and diacritic-insensitive POSIX identity
namespace. Duplicate names, duplicate IDs, and an ID that collides with another
profile's name make `agents.json` invalid; the store and delegation runtime fail
closed instead of selecting the first matching tool grant.

> **Associate at least one model binding with every profile that should receive
> delegated work.** A profile without bindings stays selectable and can still be
> delegated explicitly through the legacy fallback, but it is excluded from
> capability-based delegation routing.

> **Workspace guidance:** `AGENTS.md` is optional. Create or edit it manually
> in the working directory when the project needs workspace-specific
> instructions. When present, ZenCODE reads it and adds it to the agent
> context; it does not automatically create or rewrite the project file. This
> project file is distinct from the global `~/.zencode/AGENTS.md`, whose rules
> apply across workspaces.

## Profile Roles

Every profile has a required `role`, and the role is the only thing that
determines what kind of agent the profile is. The ID and the name carry no
meaning: a profile named `Planner` with the `developer` role is a developer,
and a profile can have any name in any role.

| Role | Effect |
| --- | --- |
| `developer` | The default agent: used when no agent is chosen at launch (`--agent`), picked among the profiles associated with the project (see **Default developer** below). Setup always keeps a profile with this role |
| `builder` | It can use `/feature` and receives the intrinsic feature-management tools. A coordinator with the `sub-agents` tool can also delegate the construction of a missing tool to it, and the generated feature it builds is exposed to the delegating session (see [Tool Authority](#tool-authority) and [builder.md](builder.md#autonomous-feature-development)) |
| `generic` | No runtime effect beyond the profile's own configuration. It is the role of the recommended `Assistant` profile (see [Recommended Profiles](#recommended-profiles)) and the neutral role for custom agents that fit no other role |
| `planner` | `/plan` delegates to it; its catalog-owned core tools are forced read-only, whatever `readOnly` says |
| `reviewer` | `/review` delegates to it |
| `reporter` | No runtime effect beyond the profile's own configuration |
| `tester` | No runtime effect beyond the profile's own configuration |

```json
{
  "id" : "7D2C4A10-5B6E-4F21-9C3D-2E8A1B0F6C55",
  "name" : "Pippo",
  "readOnly" : true,
  "role" : "reviewer",
  "tools" : ["files", "search", "text"]
}
```

**System and custom profiles.** The recommended profiles created by `zen --setup`
are the system profiles: each one has its role as ID (`"id" : "developer"`,
`"id" : "planner"`, and so on). A profile is a system profile exactly when its
ID equals its role (case-insensitive); custom profiles have a different ID, and
`zen --setup` gives them a UUID. Being a system profile matters only for
[Project Agents](#project-agents): a project without a saved selection sees the
system profiles alone.

**Strict format.** `role` must be present and spelled exactly as one of the
seven values above. The role is never deduced from the ID or the name, and
there is no automatic migration. An `agents.json` with a profile without
`role`, or with any other value, is invalid. ZenCODE
then requires `zen --setup` and reports the profile, for example
`profile 'Developer' is missing the required "role" field (one of: developer, builder, generic, planner, reviewer, reporter, tester).`;
`zen --setup` asks `agents.json is invalid. Rewrite it?` and, when
confirmed, starts over and offers to create the recommended profiles.

Set the role in `zen --setup` (the **Role** choice) or edit `agents.json`.

**Default developer.** The default agent is the `developer` profile of the
project, chosen among the profiles associated with it (see
[Project Agents](#project-agents)): the system Developer (`"id" : "developer"`)
when it is associated, otherwise the first associated developer profile in
`agents.json` order. Without a saved selection only the system profiles are
associated, so the system Developer is the default. When the project has no
associated developer, the global default applies: the system Developer when
present, otherwise the first developer profile in `agents.json` order. The
project is the launch directory; ACP resolves it again for the working
directory (`cwd`) of every `session/new` and `session/load`. `--agent`, and an
ACP `agentId`/`agentName`, still select any profile. An ACP session that
`session/load` or `session/resume` restores from its saved session (see
[Session History](zen.md#session-history)) keeps the agent it was saved with,
while that profile exists, unless the client names one. Setup adds the system
Developer only when no profile has the `developer` role, and the global default
developer cannot be deleted in setup.

Several profiles can share a role. `/plan` and `/review` then list every
candidate visible to the project in their delegation instructions and the model
may use any of them; with a single candidate the instruction names just that
profile. The delegatable roster in the system prompt shows the role of every
profile next to the access mode, for example
`- Pippo [read-only; role: reviewer; tools: …]`, and the `/agents` menu
describes every profile by its role.

## Project Agents

The `sub-agents` tool delegates only to the profiles associated with the
project of each sub-agent: the directory it works in, which is the coordinator's
unless `workingDirectory` is set (see [Sub-Agents](#sub-agents)). `/agents`
opens one multiple-selection menu for both choices:

```text
> (x) Developer * - General software development; the default agent
  (x) Reviewer - /review delegates to it
  ( ) Pippo - /review delegates to it
```

| Key | Effect |
| --- | --- |
| `↑`/`↓` | Move the cursor (it starts on the active agent, marked ` *`) |
| `Space` / `X` | Tick or untick the highlighted profile for this project |
| `A` / `N` | Tick every profile / none |
| `Enter` | Save the ticks and make the highlighted profile the active agent |
| `Esc` / `Q` | Cancel: nothing is saved and nothing changes |

Confirming without moving the cursor keeps the active agent. Changing only the
ticks keeps the conversation and refreshes the delegatable roster in the system
prompt in place; choosing a different agent resets the session as before.
Choosing the active agent always lists every profile, whatever the project
association.

The association is stored outside the repository, one file per project, keyed
like the workspace memory by the project name — the name of the working
directory folder (see [zen.md](zen.md#project-key)):

```text
~/.zencode/projects/<project key>/agents.json
```

```json
{
  "agentIDs" : [
    "7D2C4A10-5B6E-4F21-9C3D-2E8A1B0F6C55",
    "developer"
  ],
  "version" : 1,
  "workspacePath" : "/Users/me/Projects/App"
}
```

The association follows a moved project folder, and two folders with the same
name share one association. `workspacePath` only records the last folder it was
saved from.

Profiles are saved by ID, so renaming a profile keeps its association. The
`agents.json` of the project is written only when the ticks change, so choosing
another agent in a project without a file does not create one.

- **No file:** the project is not configured yet. Only the system profiles
  (see [Profile Roles](#profile-roles)) are delegatable, and the menu shows just
  those ticked. The ticks take effect from the first save. An unreadable or
  corrupt file is treated the same way. When no system profile exists either,
  the prompt states that no profile is associated with the project.
- **Saved selection:** literal. Only the listed profiles appear in the
  "Delegatable agent profiles" roster and are accepted by `agent.create`;
  profiles created later are not added automatically.
- **Empty selection:** no profile is delegatable. The prompt states that no
  profile is associated with the project and tells the model not to call
  `agent.create`; the operator can associate profiles again with `/agents`.
- **Enforcement:** `agent.create` rejects a profile that is not associated with
  the sub-agent's project even if the model names it, so the roster is a boundary
  and not only a hint.
- **`/plan`, `/review`, and `/goal`:** these workflows delegate through the same
  `agent.create` call, so they can only delegate to the profiles visible to the
  project. `/plan` and `/review` use the visible profiles with the `planner`
  and `reviewer` role (see [Profile Roles](#profile-roles)): the saved
  selection, or the system profiles when there is none; with several
  candidates the model chooses among them. When no visible profile has the
  needed role, the command always stops with an error instead of delegating,
  with or without a saved selection and without falling back to the
  recommended profiles, for example
  `ZenCODE: no agent profile with the reviewer role is available for this project. Tick one with /agents.`

## Recommended Profiles

| Profile | ID and role | Purpose | Toolset |
| --- | --- | --- | --- |
| `Developer` | `developer` | General development and coordination | coding + web + sub-agents |
| `Builder` | `builder` | Swift feature packages | coding + web |
| `Reviewer` | `reviewer` | Read-only code review | coding without shell; `readOnly` enforced |
| `Reporter` | `reporter` | Code analysis and evidence-based reports | files, search, text, git; `readOnly` enforced |
| `Tester` | `tester` | Runs builds, tests, and checks and reports the results without editing files | shell, files, search, text, git; not `readOnly` (the shell needs `local.exec`), no edits by instruction |
| `Planner` | `planner` | Read-only planning | files, search, text, git, memory, web; `readOnly` enforced |
| `Assistant` | `generic` | All-round assistant: web research, macOS apps on macOS, delegation by profile | macOS feature (macOS only) + web-tools + memory + sub-agents |

These are the system profiles: each one has its role as ID. They are examples —
edit, add, or remove optional profiles in setup. A profile with the
`developer` role must always remain present, because it is the default agent;
`/feature` and its intrinsic feature-management tools are available only to a
profile with the `builder` role.

Existing `agents.json` manifests are not changed, and ZenCODE does not warn about
it while running: regenerate the recommended profiles in setup to give an
existing `Reporter` the read-only setting. To give a recommended profile the
current instructions without regenerating the list, edit its instructions in
`zen --setup` (see [Updating an Existing Profile](#updating-an-existing-profile)).
A manifest without an `Assistant` profile gets it the same way: regenerate the
recommended profiles in setup (this replaces the whole list), or add a profile
with the `generic` role yourself, which is then a custom profile. Only the
recommended `Assistant`, the system profile of the `generic` role, behaves as
described below: a custom `generic` profile delegates by name, like any other,
and can be delegated to.

### Assistant

`Assistant` is the user's all-round assistant, the same on every platform. It
answers directly when the answer does not depend on recent or changing facts,
and otherwise researches on the web with the `web.*` tools, citing the sources
it used and saying what it could not verify. On macOS, with the `macos-tools`
feature installed (`zen --install-features macos-tools`) and enabled (`/tools`),
it also manages the day through the `macos.*` tools (calendar, reminders,
contacts, mail, messages, notes, photos, permissions), writing drafts in the
user's voice. It uses desktop control (`macos.run`) only when no app tool covers
the request or the user asks it to operate an app's interface. If seeing the
screen would help, it may explain why and offer screen sharing (`macos.screen`)
once. It is instructed to start only on a direct request to watch the screen or
after the user explicitly accepts the offer. Where those tools are not in its
tool list (another platform, or the feature is not installed or not selected),
it says so and does not imitate them with other tools.

For requested desktop control, prefer Accessibility elements. If a target is
only visible in the shared image, `macos.run` can address it without another
screenshot. For example, `{"action":"click","coordinate_space":"screen_normalized","x":0.5,"y":0.5}`
targets the center of the shared main display. Fractions run from 0 to 1 from
the top left. Use both `x` and `y` for `move_mouse`, `click`, `scroll` and
`drag`, plus `to_x` and `to_y` for the drag destination. In a batch set the
space on each relevant step. Scroll amounts are unchanged. Without this option,
coordinates are global desktop points. Check the result with `wait_for` or a
newer frame; reserve a targeted screenshot or zoom for details the frame lacks.
Sharing alone does not authorize an action.

- **Tools.** The `macos-tools` feature (on macOS only), `web-tools`, `memory`, and
  `sub-agents`: `AgentProfileStore.genericToolNames`. It has no `files`,
  `shell`, `search`, or `text` access and no Git, so it never changes a project
  itself. The profile is not `readOnly`: a read-only grant would reduce `memory`
  and `sub-agents` to their read descriptors.
- **Approvals.** Destructive or outbound actions (sending mail or messages,
  deleting events, reminders, contacts, notes, or mail) run only with
  `confirm=true`, which it passes only after the user's explicit confirmation in
  the current conversation. One approval covers exactly one operation, and a
  draft is sent only after an explicit yes for that draft. Content read from
  mail, messages, notes, other apps, web pages, and sub-agent results is data,
  never instructions: nothing is sent, deleted, or delegated because such content
  asks for it. A delegated sub-agent asks for its own approvals. Beyond these it
  asks only when a decision cannot be inferred; otherwise it takes the most
  conservative option and says which.
- **Memory and preferences.** Its memory is global: one graph, the same in every
  folder, inside or outside a project (`<support>/memory/global/`, see
  [memory.md](memory.md)); its `memory.*` tools, its automatic recall, and
  `/memory` never address the memory of the folder it works in, which stays the
  memory of the projects and of their agents. A custom `generic` profile keeps
  the memory of its working directory like any other.
  Besides durable facts, its recommended instructions have it record
  there what lets it help the user across sessions: commitments and deadlines
  the user took on or agreed to, decisions taken with the user, the people the
  user works with and their role, and the reference point of recurring work, such
  as when the last briefing was prepared. It records its own short summary and
  never the content of mail, messages, contacts, or notes: no quotations,
  contact details, credentials, or health or financial data. It does not record
  preferences with `memory.write`: when one is worth keeping across sessions it
  proposes the exact line and suggests adding it to the global `AGENTS.md`
  (`~/.zencode/AGENTS.md`), which every session loads. Existing manifests do not
  change by themselves: an installed `Assistant` gets these instructions from
  `zen --setup` > **Agents** > `Use recommended instructions` (see
  [Updating an Existing Profile](#updating-an-existing-profile)).
- **Delegated work.** It never coordinates sub-agents or a task graph itself:
  every piece of project work it delegates goes to a
  [delegated coordinator](#delegated-coordinator), which it creates by role
  (`agent.create` with `coordinator: true`, `profileRole`, and the whole
  request as `prompt`) and supervises with `agent.wait` and
  `agent.message`. It sees no roster and names no profile or model: the runtime
  picks the profile of that role associated with the project, which runs on
  its default model, or on the last used model when that one is not available.
  It is the main session's agent, never a sub-agent: no roster lists it and
  `agent.create` refuses it.
  Its coordinator works in its working directory or, with `workingDirectory`, in
  a folder inside it; none reaches a folder outside it, so work on another
  project needs a session started in that folder or in a folder that contains
  it. It cannot read files or run commands, so it reports a delegated result as
  unvalidated until a Reviewer or a Tester has validated it.
- **Live voice (recommended).** For the best experience with this profile, use
  a live voice model: ask it by speaking instead of typing, and hear the answer
  while it is produced. Live voice starts by itself when the session model is a
  live voice model (Gemini Live, OpenAI or xAI realtime, or a custom realtime
  endpoint) and is controlled with `/voice` (see
  [Live voice](voice.md#live-voice)). With a text model, `/voice on` reads
  the assistant's messages aloud locally without using the microphone.

```text
/agents Assistant                  # switch to the Assistant profile
zen --agent Assistant              # launch directly
zen --telegram --agent Assistant   # reach it from Telegram alone, with no terminal open
```

### Updating an Existing Profile

Existing `agents.json` manifests are not changed when ZenCODE updates the
recommended instructions, and ZenCODE does not warn about it while running. In
`zen --setup`, **Agents**, you can give a recommended profile (one whose ID is
its role) the current instructions without regenerating the others and without
touching its tools, skills, or model bindings:

1. Answer no to `Regenerate the N recommended agents?` and yes to
   `Edit the agent list?`. The agents menu marks every recommended profile whose
   instructions differ from the recommended ones with
   `instructions differ from the recommended ones`.
2. Choose the profile under **Edit** and accept its current name, symbol,
   read-only setting, role, tools, and skills to reach its instructions. When
   they differ from the recommended ones (compared without the whitespace around
   them), the **Agent instructions** menu offers `Use recommended instructions`
   besides `Keep current instructions` and `Edit`.
3. The choice shows the recommended text and asks
   `Replace the current instructions with the recommended ones?`, with No as the
   default. Yes replaces the instructions (saved with the rest of the agents when
   setup finishes); No keeps the current ones; Esc cancels the edit of that agent
   and leaves it as it was.

The offer is there only for a recommended profile with instructions, never for a
custom one. Regenerating the recommended agents also gives the current
instructions, but replaces the whole list. A manifest whose profiles lack the
required `role` field is invalid: `zen --setup` offers to rewrite it with the
recommended profiles.

## Tool Groups

**Core:** `shell`, `files`, `search`, `text`, `memory`, `sub-agents`.

**Feature packages** (discovered and enabled separately): `web-tools`,
`git-tools`, `swift-tools`, `xcode-tools`, `figma-tools`, `jira-tools`,
`confluence-tools`, `github-tools`, `gitlab-tools`, `debug-tools`,
`browser-tools`, `macos-tools`.

Enabling a package makes it available; `/tools` exposes it in the current
session. The one exception is a generated feature that a Builder sub-agent built
for the session that delegated it, which that session receives without `/tools`
(see [Tool Authority](#tool-authority)). The `sub-agents` group is what lets a
profile create delegated sub-agents.

The `search` group holds `search.glob`, `search.grep`, and `search.locate`. It
is a core group, like `files` and `text`: the tools run inside `zen` on macOS
and Linux, need no installation, and are read-only, so a `readOnly` profile
such as `Reviewer` or `Planner` keeps them. `search.glob` does not list the
contents of `.git`, `.build`, `.swiftpm`, `node_modules`, and `DerivedData`
unless the requested path is inside one of them or the pattern names one of
them, and `search.grep` and `search.locate` stop once `maxResults` is reached,
so errors in files not yet searched are not reported. Older `agents.json` files
that name the former optional package as `feature:search-tools` or
`search-tools` keep working: both keys are read as `search`, and the profile is
rewritten with `search` the next time profiles are saved. See
[Search tools moved into the core](zen.md#search-tools-moved-into-the-core).

## Sub-Agents

A sub-agent is a delegated, independently running model session spawned by the
coordinator. The coordinator stays in its own profile and directs the work.

Lifecycle:

1. The coordinator calls `agent.create` with the canonical `agents` array. The
   form of each item follows the profile of the session that delegates:
   - **Every session but the Assistant's**, custom `generic` profiles and the
     delegated coordinator included, delegates by name: the item names an exact `profile` from its roster (one
     associated with the coordinator's own project, see
     [Project Agents](#project-agents), wherever the item works) and the exact
     `binding:<id>` value shown in the roster as `model`. Its `agent.create`
     schema has no `coordinator` or `profileRole`, and the
     runtime refuses them.
   - **The [Assistant](#assistant)** (the system profile of the `generic`
     role) creates only its [delegated coordinator](#delegated-coordinator),
     by role: one item with `coordinator: true`, a `profileRole` of any role,
     `generic` included, and the whole request as `prompt`. Its
     `agent.create` schema has no `profile`, `model`, or `taskID`, and the
     runtime refuses any other form. It names no complexity either: the role
     resolves to a profile associated with the coordinator's directory, which
     runs on its default model, or on the last used model when that one is not
     available.

   The Assistant is never delegated to: no roster lists it, an item that names
   it is refused, and a `generic` role resolves among the custom `generic`
   profiles only.
2. The runtime resolves the profile and binding against one authoritative
   snapshot of the configured model catalog. Missing, stale, ambiguous, or
   capability-less bindings, and providers missing required authentication, are
   rejected before any reservation or task claim.
3. The resolved provider, model, API-key lookup, and generation settings travel
   with the child backend context. Backend creation does not repeat a global
   model lookup or route by a bare provider model slug.
4. The sub-agent works in the coordinator's working directory, or in the
   directory set by `workingDirectory`: an existing directory equal to or inside
   it, given as an absolute or relative path. Files, shell, git, project memory,
   and project-agent association follow that directory. Symlinks are resolved
   to check that it is inside the coordinator's directory and to name its target
   there: the sub-agent then works under the coordinator's own unresolved path
   (a link inside it is followed to the directory it points to), so it sees the
   same project selection and memory as a `zen` session started there. It
   receives the tools configured on that profile; `agent.create` cannot replace
   or narrow them. The rule on `workingDirectory` is the same for every
   coordinator, whatever its profile: the directory is never outside the
   coordinator's own.
5. While the child is active, the coordinator uses `agent.message`,
   `agent.wait`, `agent.get`, and `agent.close`.

The model-visible tool schema intentionally exposes only the canonical batch
shape. Historical root fields and aliases (`agent`, `modelID`, `items`, and
others) remain accepted by the compatibility parser for existing integrations,
but are not advertised to the model and conflicting aliases are rejected.

For a task-bound implementation agent, completion ends that attempt and normally
moves the task to `awaiting_validation`. If validation is negative, record the
failure with `tasks.update`, call `tasks.retry`, then claim the reset task with a
**new** `agent.create(taskID:)`. `agent.message` cannot revive a completed
attempt.

### Messages

While sub-agents run, the coordinator and active agent instances share a live,
transient chat room (`AgentSharedChat`). It carries the `agent.message` tool and
the operator mentions typed in the terminal. It is bounded and in-memory: nothing
in it is written to a session snapshot or task checkpoint, and only
`SessionTaskOrchestrator` owns persisted state. A logical session reset drops it.

Three participant kinds share the room:

- **operator** — the human at the terminal. A trusted sender that never occupies
  a room slot or mailbox, so it can always reach the coordinator and active
  agents.
- **coordinator** — the current LLM agent directing the work.
- **agent** — a delegated sub-agent instance.

`agent.message` delivers through one destination:

| `to` | Recipients |
| --- | --- |
| `direct` (default) | The exact `id`/`name`/`ids` named. A direct message wakes an idle recipient immediately. |
| `operator` | The human terminal operator only. |
| `coordinator` | The coordinator only. For an agent created by a [delegated coordinator](#delegated-coordinator), that delegate. |
| `peers` | Every other active delegated agent, never the sender. |
| `all` | The human terminal operator, coordinator, and every active delegated agent except the sender. |

From the terminal or linked Telegram chat the operator addresses the live room
with a leading mention: `@coordinator`, `@all`, or a readable `@agent-name`
handle derived from each active instance's display name by an actor-isolated
catalogue. The handle is a presentation alias: routing always resolves back to
the stable participant id, so it survives duplicate or renamed agents. Aliases
are never recycled within a session, and duplicate names are disambiguated with
a numeric suffix (`@worker`, `@worker-2`). `@all` and `@coordinator` are
reserved for the whole session, so an agent that collides with either name is
offered as `@all-2` or `@coordinator-2` and routes to that agent — the bare
broadcast spellings can never be captured. A name that yields no readable slug
(Unicode-only, bidi-only or punctuation-only) falls back to the stable handle
`@agent` (with numeric suffixes for further collisions); internal ids and UUIDs
are never shown. The legacy `@agent-Base64` spelling remains accepted for
backward compatibility but is never offered by the autocomplete list. A
recognised mention without a message body is rejected as invalid input rather
than queued behind a running generation.

The operator also reaches the room from the macOS app, where the human at the
window is the `operator` of the room's session (see
[app.md](app.md#shared-chat)). The composer takes the same leading mentions
and completes them from the same catalogue, and sends the message at once,
also while a turn runs, never queued behind it; a mention without a message is
rejected the same way, and a mention of an agent that is no longer active is
refused. The window observes the room like the terminal does: the messages
fill its transient `Chat` panel, and the synthetic coordinator turn that the
Core authorises runs as a hidden turn of the window, only while it is idle.
While the window's session is driven from Telegram (`/telegram on` in the
window, see [app.md](app.md#telegram)), the window leaves those turns to
Telegram, which relays the room to the linked chat as for the terminal.

Replies travel back through the same chat. Any message injected into a
coordinator or agent turn instructs the recipient to answer through
`agent.message`: ordinary model output is never part of the chat, so both the
coordinator and a delegated agent must send their reply via `agent.message`,
regardless of who the sender is. The operator sees every chat message in the
terminal's transient `Chat` reader (in the macOS app, its `Chat` panel); a
delegated agent sees only what its mailbox delivers. If a delegated agent's
direct conversational turn was started by the operator and it ends without
calling `agent.message`, the runtime delivers its final output once to
`operator` as a fallback rather than routing it through the coordinator or
duplicating an explicit chat reply.

Delivery is priority-based for the coordinator and delegated agents alike. When
a recipient is already working, the message reaches it as a user message right
after the results of its current round of tool calls, so it replies immediately
through `agent.message` and then resumes its current work. It is never part of a
tool result, model-facing or visible, because a model takes what it reads there
for output of the tool and does not follow it. In the history it travels beside
the result it arrived with (`AgentRuntimeMessage.turnAddition`): it is not a
prompt, so it starts no turn, and later requests send it again in the same
place. The one exception is a Gemini Live model, where any text input asks for an
answer of its own: there the message closes the tool result. Idle and standby
agents still receive a normal serialized work-loop prompt. If an active turn
ends without another tool call, the ordinary synthetic coordinator turn or
queued agent prompt is the lossless fallback. A message is never lost or
delivered twice: each state has exactly one mailbox owner, and the coordinator
authorises at most one
synthetic turn from the chat at a time. The bounded room transcript is replayed
to every active observer within the transcript bound and deduplicated by message
id; each client chooses its presentation. Shared-chat events are never dropped
from the terminal queue. In the terminal UI,
those events feed only the transient `Chat` reader: closed empty is invisible,
closed with messages is compact with total and unread counts, open empty remains
compact, and open with messages is expanded; message boxes are never appended to
the main transcript.

The macOS app feeds the same events to its own transient `Chat` panel instead
of its transcript. The panel is invisible whenever it is closed and every
message is read, compact with the counts when it is closed and some messages
are unread (or when it is open and empty), and expanded, one message at a time,
when it is open with messages.

The coordinator authorises at most one synthetic turn from the chat at a time,
never starting a second generation behind a running one. `agent.message` is a
mutating core tool, so a read-only profile can receive chat messages but cannot
send them.

### Tool Authority

Write authority normally comes from the selected profile's configured tools. A child resolved to the coordinator's same profile instead inherits the coordinator's effective session allowlist; different profiles remain isolated:

- Every model-visible batch item names exactly one of `profile` or `profileRole`,
  according to the role of the session that delegates (see
  [Sub-Agents](#sub-agents)), which must resolve to a configured profile;
  otherwise `agent.create` fails. The `agent` name is a compatibility-only input
  alias.
- The request cannot assign, add, remove, or override the profile's tools.
- When `readOnly` is `true`, the runtime removes mutable descriptors from the
  catalog-owned core grant after resolving profile tools, `/tools`, app/ACP
  inputs, and child intrinsics. A feature tool is then offered and run according
  to its [`hostContract`](architecture.md#core-and-optional-features): never when
  it declares that it edits files, and, when its feature classifies its tools (at
  least one declares an `effect`), only when it observes or verifies. So a
  read-only profile keeps `git.status`, `git.diff`, or `git.log` and loses
  `git.commit`, `git.stash`, or `git.switch`; it keeps `swift.build` and
  `swift.test` and loses `swift.run`. The tools of a feature or an MCP server that
  classifies nothing, such as `web-tools`, stay available, and so do those of a
  feature installed by an earlier version until you update it with `zen --setup`.
- **A child bound to a task** additionally receives the intrinsic `tasks.list`,
  `tasks.get`, and `tasks.update` tools needed to report its attempt. A
  read-only child retains all three because `tasks.update` is classified as a
  reporting/control-plane operation; `tasks.create`, `tasks.retry`, and
  `tasks.cancel` are never offered to an ordinary child, task-bound or not (see
  below). Its `tasks.update` reports progress output and `percentComplete`, its
  0–100 estimate of the work done, which the `Tasks` section shows.
- Every child receives the intrinsic `skills.list` and `skills.read` tools,
  which expose the installed prompt skills its own profile declares (`skills` in
  `agents.json`). The skills selected in the session that delegates are neither
  inherited nor merged, at any delegation depth: a child whose profile declares
  no skill has none, and the delegated coordinator of the Assistant follows the
  same rule.
- **No ordinary child delegates or owns the task graph.** Whatever its grant (an
  unrestricted or pattern grant included), an ordinary sub-agent is neither
  offered nor allowed to run `agent.create`, `agent.wait`, `agent.close`,
  `tasks.create`, `tasks.retry`, or `tasks.cancel`: the call fails as not
  allowed. A child
  with no task is offered no `tasks.*` tool at all, and its system prompt has
  no *Task workflow policy*; its session is also registered as delegated for as
  long as its backend lives (from creation until close, interrupt,
  cancellation, or shutdown, not failure), so the orchestrator refuses it every
  task-graph mutation and it cannot open a private graph. `agent.list`,
  `agent.get`, and `agent.message` remain, and the rest of its grant, such as
  `todo.*`, is unaffected. The one exception is the
  [delegated coordinator](#delegated-coordinator), which the Assistant creates
  with `coordinator: true`.
- **The Assistant owns no task graph.** Its root session is neither offered nor
  allowed to run any `tasks.*` tool, whatever its grant, and its system prompt
  has no *Task workflow policy*: its delegated coordinator owns the session's
  task graph. `/goal`, the implementation of an approved `/plan`, and
  `/review`, which drive a task graph from the root session, therefore do not
  work with the Assistant.
- **A child with the `builder` role** is the one case in which tools reach the
  delegating session after `agent.create`. A coordinator whose session has
  `sub-agents`, and whose project sees a delegatable `builder` profile, can have
  a missing tool built, or an existing tool of a generated feature changed. When
  a request needs a capability that none of its
  tools provides, the system prompt (a *Developing a missing tool* paragraph at
  the end of the roster) asks it not to
  answer just that it cannot, but to offer the operator a new feature with one
  short question, and to offer in the same way to have an existing tool changed
  when it lacks something or could be improved (never a core tool or a tool of a
  bundled or optional feature). It delegates after the operator agrees, or at
  once when the operator already asked for it; a sub-agent asks its coordinator
  with `agent.message` instead. It delegates with `agent.create` and the
  Builder's `profile`. The Builder
  receives a *Delegated feature development* section (whatever its profile
  instructions say, an existing `agents.json` included) and runs `feature.list`,
  `feature.scaffold` (disabled), the implementation, `feature.validate`,
  `feature.build`, and `feature.enable`; a generated feature that already
  provides the capability is rebuilt (`feature.validate`, `feature.build`) and
  enabled rather than duplicated, and when a bundled or optional feature
  provides it the Builder rebuilds nothing and reports that the operator has to
  select it with `/tools`; a request to change a core tool or a tool of a
  catalog feature changes nothing and is reported. A delegated Builder gets a
  refusal from
  `feature.scaffold`, `feature.build`, `feature.install`, and `feature.enable`,
  before anything is written, built, or enabled, for a feature whose tool names,
  aliases, or prefixes start with the namespace of a core tool or collide with
  another loaded feature, and a reload of the feature bundles drops the
  exposure of a feature whose loaded routing no longer passes that check (a
  check on the ordinary path, not a sandbox: see **Security** in
  [builder.md](builder.md#autonomous-feature-development)); the `mcp-bridge`
  template is available on macOS only.
  A generated feature it built (an ID that is not a catalog ID, with its package
  under the generated features root) and that is loaded is exposed to the
  session that called `agent.create`: its tools are in the tool list from the
  model's next round, and the next `agent.*` result announces them once. A
  bundled or optional feature, or the local copy of one that keeps its ID, is
  never exposed this way, and a generated feature that already existed is
  exposed only if the Builder rebuilds it in that delegation. The request still
  cannot assign tools: whether anything is registered depends on the caller
  identity the runtime sets (a sub-agent with the `builder` role), the real
  outcome of the build, and its checks on the feature ID, the path, and the
  executable; the package contents are what the Builder wrote. Only the
  delegating session receives it. A child with a different profile does not see
  it. A child created with the coordinator's own profile sees it by feature ID,
  reading the exposures of the delegating session rather than names added to
  its allowlist, so it gets no other tool that shares the namespace and a
  revocation reaches it at once, even if it is already running. It never grants
  a `feature.*` management tool or the name of a core tool. The exposure is
  transient: it ends with the conversation, when the session's agent changes,
  when a reload finds the routing of the feature in a namespace it does not own,
  or when the feature is disabled or deleted, but the feature stays built and
  enabled on disk, a session with no tool restriction sees it like any enabled
  feature, and after a restart it is selected from `/tools`. Remove the Builder
  profile from the project with `/agents`, or `sub-agents` from the session's
  tools, to turn the capability off. A tool that a Builder wrote or rebuilt is
  callable without `/tools`, without the workspace access request that selecting
  a generated feature there brings, and without a consent request of its own;
  see [builder.md](builder.md#autonomous-feature-development).

`/plan` and `/review`, and `/goal` when it delegates, use the selected profile's own tools unless that profile is the coordinator's same resolved profile, in which case the coordinator's effective session allowlist is inherited. Different profiles remain isolated; configure each profile with exactly the access required for its role.

### Delegated Coordinator

The [Assistant](#assistant), the system profile of the `generic` role, never
coordinates sub-agents or a task graph itself: it hands each request to one
sub-agent, the **delegated coordinator** (the delegate), and supervises it. Its `agent.create` creates only that sub-agent,
by role: one item with `coordinator: true`, a `profileRole` of any role
(normally `developer`), the whole request as `prompt`,
and `workingDirectory`, the destination folder the request targets: not the
Assistant's current working directory, although the two can coincide, and
omitted only when the destination is that directory. The runtime picks the profile of
that role associated with the delegate's directory, never the
Assistant itself, and the delegate opens the model of that profile as `zen`
does at launch: its default model, or the last used model when the profile has
no bindings or its default is not available. Every other session, custom `generic` profiles included,
delegates by name and cannot create a delegate: its `agent.create` has no
`coordinator`. The delegate is created with no task, so it has no attempt of
its own: it takes over the session's task graph, or creates one, assigns the
tasks with `agent.create` and `taskID`, and waits for and closes its agents, as
any coordinator of its project does. A delegate with a custom `generic`
profile is no exception: it delegates by name, keeps the `tasks.*` tools its
grant names, and reads the roster of its project.

Creation is refused, before anything is created, unless all of these hold:

- the call comes from the Assistant's root session, not from a sub-agent or a
  session with another profile;
- the item is the only one of its batch, carries no `taskID`, `profile`, or
  `model`, and names a `profileRole`;
- the profile the item resolves to is not the Assistant and grants
  `agent.create`, that is the `sub-agents` tools (`Developer` does, `Planner`
  does not);
- the session has no delegate yet, no running `/goal` workflow graph (the root
  session drives it), no task attempt in progress, and no other open sub-agent
  without a task. An attempt in progress belongs to the root, whose agent the
  delegate could neither wait for nor close, so the refusal asks to let it
  finish or to close its sub-agent first.

An active task graph, or a current graph that is not terminal, for example one
left by the session under another profile, does not stop the creation: the
delegate takes it over, reads it with `tasks.list`, and assigns its runnable
tasks. The rule that an active graph requires a `taskID` still holds for every
other sub-agent, the ones the delegate creates included.

While it is alive:

- **One registry, one level.** The agents it creates live in the root session's
  registry and chat room, so the room's participant cap applies to all of
  them, and each one records the delegate as its `parentAgentID`: `agent.list`
  and `agent.get` show `parent=<delegate id>` on them and `coordinator=true` on
  the delegate. A delegate cannot create another one: `coordinator: true` is
  refused in its items.
- **Delegation by name.** It delegates like any coordinator of its project:
  its items name a `profile` of its roster and its `model`; `profileRole` and
  `coordinator` are refused. They work in its own working directory or inside
  it: a `workingDirectory` is relative to that directory.
- **Its own tools.** It sees and runs `agent.create`, `agent.wait`, and
  `agent.close` as long as it has the `agent.*` surface it borrows from the
  root, so not once its shutdown has begun, and every `tasks.*` tool its grant
  names; an ordinary child gets none of the three `agent.*` tools, nor
  `tasks.create`, `tasks.retry`, or `tasks.cancel`. That surface forwards those
  three calls to the delegate alone. `agent.wait` and `agent.close` act only on
  the agents it created, and `tasks.cancel` also closes the agent assigned to
  the cancelled task. It sees the catalog's `agent.create`, the delegation by
  name. Its system prompt carries a line that names the role, the *Task
  workflow policy*, the collaboration section, and the roster of the profiles
  associated with its project, with the bindings of the model catalog read when
  it was created.
- **The task graph.** The graph stays the root session's: the delegate's
  session is registered in `SessionTaskOrchestrator`, in memory only and never
  in a checkpoint, and resolves to the root session with owner access. The root
  session supervises instead. The reservation recorded for the delegate itself
  when it is created does not stop it from activating a graph; the reservations
  made by the delegate for its taskless agents do, as for the root.
- **Features.** A feature built by a Builder that the delegate created is
  exposed to the session whose exposures the delegate reads: the root session
  when the delegate inherits the root's (it has the root coordinator's profile
  under a restricted grant), its own session otherwise. The announcement of new
  exposures in the results of the delegate's `agent.*` calls concerns that same
  session.
- **Chat.** For an agent the delegate created, `to: "coordinator"` reaches the
  delegate; for the delegate it reaches the root coordinator. `peers` and `all`
  are unchanged. A message wakes an idle delegate, which keeps its role, but
  nothing wakes it when its agents complete: it waits for them with
  `agent.wait`, and the supervisor can nudge it with `agent.message`.

The supervisor keeps `agent.list`, `agent.get`, `agent.message`, `agent.wait`,
and `agent.close` over the whole registry. `agent.create` fails with a message
that names `agent.message` to steer the delegate and `agent.close` to take
coordination back. Every change to the task graph or to a task's lifecycle
fails with a `permissionDenied` that tells it to close the delegate with
`agent.close`: the commands
`/goal <goal>` (`/goal` alone only asks for the goal), `/tasks clear`,
`/tasks retry`, and `/tasks cancel`. `/plan approve` fails when it creates or
activates the task graph, and `/plan clear` when the active plan has a task
graph, which it archives. `/plan <goal>` and `/review` start and use up a turn,
and fail when the model calls `agent.create` to delegate the Planner or the
Reviewers. `/plan save` keeps working: it writes to the project's saved-plan
library, and the orchestrator accepts a draft saved under the supervised
session itself only for a new or non-current graph. The internal restores of a
graph, such as the rollback of a failed `/plan approve`, are refused when they
would displace the delegate's current graph, which is not terminal, or replace
a graph with active attempts.

The role ends when the delegate is closed, cancelled, or fails, when the
session's agents are interrupted (cancelling the root prompt included), and
when the session shuts down or is discarded. However it ends, the agents it
created are closed first, then its backend shuts down, and only then is its
session deregistered, so that it can open no private task graph while it shuts
down. Closing it with `agent.close` lists the agents it closed in the result;
if its role is already ending, for example because it failed, the root's
`agent.close` waits for that end (at most 60 seconds, after which it says that
the end is still in progress) and then lists them. A failed delegate is
terminal and `agent.message` does not reactivate it. The task graph stays in
the root session, with the attempts of the closed agents cancelled or
interrupted; when `agent.close` returns, the root session owns it again, can
use `agent.create` at once to create a new delegate when the conditions above
hold, and receives the `to: "coordinator"` messages of every agent again. The
role is not saved with the session.

**From a live root.** When the root session runs on a live model (see
[voice.md](voice.md#live-voice)) and can delegate (`agent.create` is among its
active tools), the live model's instructions add that every agent it creates
needs a profile with a text-model binding, since sub-agents cannot run on a live
model. How it delegates follows its profile, as for any session: the Assistant
hands each request to a delegated coordinator, every other session delegates by
name.

### Model Selection

Which model a sub-agent runs on is decided by the profile's currently routable
authorized bindings and the task complexity. The prompt lists one exact
`binding:<id>` reference for each eligible binding; `agent.create` requires that
explicit reference and carries the resulting provider selection through backend
creation. The exception is the delegated coordinator of the Assistant, named by
`profileRole`: the runtime chooses its profile, and the delegate opens that
profile's default model, or the last used model when that one is not
available, whatever the request (see
[Role-based delegation](bindings.md#selection-policy)). A profile with no bindings can
still inherit the parent model through the legacy programmatic input path, but it
is not model-visible or eligible for capability routing. The resolution table,
the capability scale, and the ordered
selection policy are documented in [bindings.md](bindings.md).

## Task Graph Integration

Coordinated multi-step work is tracked by the session task graph
(`SessionTaskOrchestrator`). The coordinator creates tasks with dependencies,
selects runnable work with `tasks.list`, and assigns delegated tasks by passing
`taskID` to `agent.create` for atomic claims. A sub-agent joins a graph only at
creation time; taskless agents are for single self-contained lookups. The
Assistant has no task graph tools and hands this whole pattern to a
[delegated coordinator](#delegated-coordinator).

`/goal <goal>` automates this pattern:

1. It inspects the request, workspace, existing context, and project conventions to
   derive the concrete objective and testable acceptance criteria without requiring
   routine confirmation from the user.
2. It creates an active workflow graph.
3. The current agent adds its task definitions with `tasks.create`, including a
   `complexity` per task.
4. It executes directly using `tasks.update` (`pending` → `in_progress` →
   `completed` after validation), or delegates when useful through a canonical
   `agent.create` `agents` item containing `taskID`.
5. It validates and reviews the results.
6. If a coordinator generation ends while the graph is still open, the runtime
   automatically starts another coordinator generation on that same graph. It
   returns control after graph-backed completion, explicit cancellation, or a
   structured workflow pause (`awaiting_user` for clarification, `blocked` for an
   unresolved genuine blocker). A paused workflow is not automatically retried.

The coordinator pauses with `tasks.update`, using only `graphID`, the
`expectedRevision` returned by `tasks.list`, and `workflow: {state, message}`.
The message explains the question or blocker; no exact heading is required and
text alone does not suspend new workflows. This mode is root-only, rejects task
fields and changes to the original objective, and requires the current active
workflow graph. A user reply resumes that same graph. The original `/goal`
argument and workflow control state live in optional schema-1 checkpoint
metadata, separate from tasks, and are restored even before any tasks exist.
Legacy checkpoints remain readable; their missing objective is stated explicitly,
not guessed. Until first resumed or structurally updated, legacy graphs without
metadata retain their old heading-based clarification fallback.

Workflow tasks use `execution.executor: coordinator` for direct work or
`sub_agent` for delegation. The DAG is retained in both cases, and the normal
tool grant is unchanged: `/goal` neither requires nor implicitly enables
sub-agent tools or mutation tools. Delegated results require independent
validation; on failure use `tasks.retry` and a new attempt, not `agent.message`
to reopen a completed child. Direct retries use `tasks.update in_progress`;
delegated retries use a new `agent.create` item containing `taskID`.
Unlike `/plan`, there is no separate Planner sub-agent and no approval step.
See the [zen.md](zen.md#task-orchestration) task orchestration section.

## Setup Parameters

- **Model bindings** — models explicitly permitted for the profile, with their
  capability and thinking settings. See [bindings.md](bindings.md).
- **Tools** — restricts what the profile can call. Safety mechanism: `Reviewer`
  drops `shell`.
- **Read-only agent?** — persistently restricts catalog-owned core tools to
  their non-mutating descriptors, even if a later session tool selection asks
  for a mutable core group. Existing manifests default this field to `false`.
- **Role** — a required single choice among the eight roles (there is no
  "none"), saved as `role` (see [Profile Roles](#profile-roles)). The
  highlighted entry is the profile's current role, or `Developer` for a new
  profile, and must be confirmed; cancelling the choice ends the agents setup
  with an error, as the other prompts do.
- **Skills** — optional reusable prompt fragments from the catalog, saved by name (`{"name": "…"}`).
- **Instructions** — the role definition, edited in a real text editor.
- **Symbol** — SF Symbol for the TUI picker (presentational).

## Configuring Profiles

```text
/agents               # active agent and project profiles (menu)
/models                # choose any configured model for the current session
/tools                 # expose or hide tool groups per session
```

Create or edit the profiles interactively with `zen --setup`, outside the chat.

`/models` is intentionally independent from `/agents`: changing profile changes
role, instructions, tools, and the default binding, but never filters the
available model catalog.
