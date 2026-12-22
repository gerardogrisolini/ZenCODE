# Model Bindings

A **model binding** is the explicit authorization that connects one agent profile
to one model. It is the single mechanism that turns "which agent" and "which
model" into one routing decision, including when `/goal` chooses to delegate
a task. Direct `/goal` execution does not require a binding or a sub-agent.

Read this page before configuring delegation. Profile concepts and the
delegation lifecycle are in [agents.md](agents.md).

## The Three Concepts

| Concept | What it is | Where it is defined |
| --- | --- | --- |
| **Agent profile** | *Who* does the work: role, instructions, tools, skills | `~/.zencode/agents.json`, edited in `zen --setup` |
| **Model binding** | *With which model*, at *which capability* and *thinking* level | Per profile, inside the same profile record |
| **Workflow task** | *What* has to be done, with a complexity of 1–10 | Session task graph, created by `/plan`, `/goal`, or `tasks.create` |

Delegation is the act of matching the three: a task of a given complexity is
assigned to a role-compatible profile, through one of that profile's authorized
bindings.

## Reading the Bindings Table

The bindings table is shown in `zen --setup`, listing every configured profile with
its authorized bindings:

![The bindings table shown in setup, listing every profile with its authorized model bindings](Images/bindings.png)

| Column | Meaning |
| --- | --- |
| **Profile** | The agent profile. `✱` marks the profile selected in the current session. |
| **Default** | `★` is the profile's default binding, `·` is an additional authorized binding. |
| **Provider** | The provider that serves the model (`ChatGPT Subscription`, `Claude Subscription`, `Z.ai`, any OpenAI-compatible endpoint). |
| **Model** | The model authorized for that profile. |
| **Capability** | Routing strength 1–10 of *that profile/model pair*. |
| **Thinking** | Reasoning effort configured for that binding, validated against the model. |

Reading the screenshot row by row:

- **Builder** shows `no dedicated model bindings`. It stays selectable with
  `/agents` and can still be delegated through the legacy fallback, but it is
  **not** a candidate for capability-based delegation routing.
- **Developer** has three bindings across three providers (7/10, 8/10, 6/10).
  The `★` on `glm-5.2` makes it the profile default for direct/profile-selected
  sessions. Delegation still names one binding explicitly.
- **Minimal**, **Planner**, **Reporter**, and **Reviewer** each expose the
  bindings appropriate to their role — one for the single-model profiles, two
  for those that can trade cost against strength.

The same profile can therefore appear at very different capabilities: capability
belongs to the **binding**, never to the profile alone.

## Capability vs Complexity

- **Capability (1–10)** is set per binding in setup. It answers: how strong is
  this profile when it runs on this model?
- **Complexity (1–10)** is set per task with `tasks.create`. It answers: how hard
  is this unit of work?

Guideline for both scales:

| Range | Task complexity | Typical binding |
| --- | --- | --- |
| 1–3 | Lookup, single-file edit, mechanical change | Small/fast models |
| 4–6 | Multi-file implementation, focused analysis | Mid-tier models |
| 7–10 | Architecture, cross-system integration, deep reasoning | Frontier models |

## Selection Policy

The coordinator applies these rules **in order**, and never picks by capability
alone:

1. Determine the task type and the tools it requires.
2. Exclude profiles whose role or constraints are incompatible — never assign
   implementation to a read-only `Planner` or `Reviewer`.
3. Do not delegate when the child's effective tool grant cannot perform the work.
4. Among that profile's authorized bindings, choose the **lowest capability that
   is greater than or equal to the task complexity**.
5. If no binding of that profile reaches the complexity, use its highest binding
   and report the capability gap explicitly.

Worked example against the table above — a complexity 6 implementation task:

- `Planner` and `Reviewer` are excluded at step 2 (read-only roles).
- `Builder` is excluded because it has no bindings.
- `Minimal` tops out at 5/10, below the required complexity.
- `Developer` is role-compatible; its lowest qualifying binding is `glm-5.2`
  at 6/10, so that binding wins over the 7/10 and 8/10 options.

The runtime only advises when complexity exceeds the chosen capability; the
coordinator remains responsible for the explicit profile and binding choice.

**Role-based delegation.** Only the Assistant names a `profileRole`, and only
for its delegated coordinator (see
[Delegated Coordinator](agents.md#delegated-coordinator)); that item names no
profile, binding, or complexity, and these rules do not apply to it. Among the
profiles of that role associated with the coordinator's project (see
[Project Agents](agents.md#project-agents)), the runtime picks the role's system
profile, otherwise the first in manifest order; the Assistant itself is never a
candidate. The delegate opens the model of that profile as `zen` does at
launch, with the same resolution (`AgentSettingsStore.resolvedEffectiveModelID`):
the profile's default model (its `profile default` binding, or its first
binding when none is marked, with or without a capability) when the model
catalog can route it; otherwise, for a default that is not available or a
profile without bindings, the last used model (the model selected in the
settings, with its thinking level), or the only configured model. None of
these is an error: when none can be routed, the delegate runs on the main
session model.

## Direct Work vs Delegation

Bindings are also a **cost ladder**: a lower capability means a cheaper model,
and work the coordinator performs directly is billed to the main session model,
which normally sits at the top of that ladder. The coordinator therefore weighs
cost, not just speed, when deciding whether to delegate:

- When a role/tool-compatible profile exposes a binding that is cheaper than the
  main session model and still meets the task complexity, the task is delegated
  to the cheapest sufficient binding even if doing it directly would be faster.
  The coordinator keeps the brief (files, constraints, acceptance criteria),
  coordination, and validation of the result.
- Only complexity-1 work whose context is already in hand stays direct.
- When no compatible profile has bindings, delegation saves nothing: the
  coordinator works directly unless real parallelism, separate ownership, or a
  different tool grant justifies a sub-agent.

The same rule applies inside `/goal`, in other task graphs, and for single
delegations outside a task graph.

## What The Model Sees

Profiles with at least one binding that has both a model and a capability are
published in the system prompt as the delegation roster:

```text
Delegatable agent profiles and model bindings:
- Developer [read-write; tools: shell, files, text, ...]: Developer agent. Implement the user's request, ...
  - provider: Z.ai | model: glm-5.2 | pass model: binding:developer-fast | capability: 6/10 | profile default
  - provider: ChatGPT Subscription | model: GPT-5.6 Terra | pass model: binding:developer-terra | capability: 7/10
  - provider: Claude Subscription | model: Claude Opus 5 | pass model: binding:developer-opus | capability: 8/10
```

A binding without a capability is omitted. Bindings are also intersected with
the authoritative `settings.json` model catalog: removed or unauthenticated providers, missing
models, duplicate aliases, and bindings that converge ambiguously on one model
are not advertised. A profile whose bindings are all omitted disappears from
the usable roster — which is why `Builder` in the screenshot is never routed to
automatically. When no routable binding exists, the prompt says so explicitly
and instructs the model not to call `agent.create`. The complete section is
omitted only when delegation itself is unavailable or the session pins one model.
A delegated coordinator (see [Delegated Coordinator](agents.md#delegated-coordinator))
gets the roster of the profiles associated with its own project, with the
bindings of the model catalog read when it was created. The Assistant gets no
roster, and no roster lists it: a *Delegation through a delegated coordinator*
section asks it to hand each request to a delegated coordinator, by role. When
a delegatable profile has the `builder` role, the roster ends with a
*Developing a missing tool* paragraph that asks the model to offer you the
development of a new feature when no tool can do the work, or the change of an
existing tool of a generated feature when it lacks something or could be
improved, and to have that profile build or change it once you agree, or at
once when you already asked for it (see
[Autonomous Feature Development](builder.md#autonomous-feature-development)).

The `binding:<id>` token is the only reference advertised for `model`. Its
namespace cannot collide with a model ID or provider slug. Provider and model
display names are explanatory only and must never be substituted into the tool
call.

## Resolution Rules

The model-visible `agent.create` schema exposes one provider-neutral shape for
every session but a `generic` one, whose schema creates only its delegated
coordinator (`coordinator`, `profileRole`, `prompt`):

```json
{"agents":[{"profile":"Developer","model":"binding:developer-fast","taskID":"task-a","prompt":"Implement the scoped change"}]}
```

It resolves the profile first, then the binding **inside that profile and one
authoritative model-catalog snapshot**:

| Profile configuration and request | Result |
| --- | --- |
| Has bindings, no `model` | Rejected — delegation never silently uses the profile default. |
| Has bindings, matching `binding:<id>` | The explicitly requested, currently routable binding is used. |
| Has bindings, stale, ambiguous, capability-less, or non-matching `model` | Rejected before reservation or task claim. |
| No bindings, no explicit model | Compatibility-only programmatic fallback: the child inherits the exact parent provider/model and stays out of the routing roster. |
| No bindings, explicit model | Rejected — no authorized binding exists. |
| No profile resolved, explicit model | Rejected — a model reference always requires a profile. |
| `profileRole`, no `model` | Only the delegated coordinator of the Assistant: the runtime resolves the role to a profile associated with the coordinator's project, which opens its default binding, or the last used model when that one is not available, as `zen` does at launch (see [Selection Policy](#selection-policy)). Refused in any other session. |
| `profileRole`, with `model` | Rejected — a role never names a binding; use `profile` with its `model`. |

Every rejection happens while the complete batch is prepared, before a taskless
reservation or task claim. The resolved provider selection is carried to the
backend; backend creation does not repeat a global lookup, so two providers may
safely expose the same raw model slug. Historical root fields and aliases remain
accepted for wire compatibility, but blank aliases cannot mask valid values and
conflicting or malformed aliases are rejected.

## Bindings In `/goal`

`/goal <goal>` works until completion or a genuine blocker and keeps a persistent
task DAG for both direct and delegated work. Bindings apply when it delegates:

1. The current agent creates the task graph, assigning each task a `complexity`.
2. For each task it chooses direct execution or useful delegation. For delegated
   work it picks a role-compatible profile and its lowest qualifying binding.
3. It claims delegated work atomically with a canonical `agent.create` `agents`
   item containing `taskID`, `profile`, and `model` only for configured bindings.
   Direct work instead uses `tasks.update` from `pending` to `in_progress`.
4. It validates results before completion. Negative delegated validation records
   failure, followed by `tasks.retry` and a **new** direct or delegated attempt.
   Never use `agent.message` to reopen a completed delegated attempt.

Mapping the screenshot onto a typical workflow graph: analysis tasks go to
`Reporter`, routine implementation to `Developer` on `glm-5.2` (6/10), delicate
refactors to `Developer` on `claude-opus-5` (8/10). `Planner` and `Reviewer`
remain available for tasks that must *produce* a plan or an intermediate
read-only assessment — in `/goal` the overall planning and the final review
stay with the coordinator itself, unlike `/plan` and `/review`.

## Configuring Bindings

```text
zen --setup     # add, edit, or remove bindings per profile
```

Setup asks for, per binding:

- **Model** — the specific provider/model authorized for the profile.
- **Capability (1–10)** — routing strength; setup always stores a value, with `5`
  as the default.
- **Thinking** — reasoning effort, validated against the model's supported
  options.
- **Default** — one binding per profile is marked `★` for direct/profile-selected
  sessions. `agent.create` still requires an explicit `model` reference.

A binding with no capability at all is only possible in a hand-edited or legacy
`agents.json`; it is excluded by both the delegation roster and runtime.

`Esc` goes back one level (see [Esc in Setup](zen.md#esc-in-setup)). On
**Model bindings for <profile>** it discards the changes made to that profile in
this visit and returns to the Agent model bindings menu, with the changes made
to the other profiles still pending until **Done**. On the action menu of a binding (Edit
binding, Make default, Remove binding), or on its model, thinking, or capability
prompt, it returns to the profile's bindings with that binding unchanged.
Choosing *No dedicated model* while editing a binding removes it.

When setup persists provider/model changes, it reconciles `agents.json` against
the same provider-safe catalog. Orphaned and ambiguous bindings are removed,
surviving legacy slug references are upgraded to canonical provider-qualified
model IDs, and a removed default is recalculated deterministically. The bulk
binding editor uses the setup session's in-memory manifest, so changes made
earlier in the same setup run are visible immediately. Provider, credential,
profile, and binding edits are staged in the setup session and written only at
finalization; cancelling or exiting before finalization does not rewrite either
manifest, so it cannot roll back or overwrite another process's update. The
finalizer prevalidates and pre-encodes both manifests, rejects a concurrent change
since setup began, serializes ordinary settings/profile writers with one
cross-process lock, and uses per-file atomic replacement plus compare-and-swap
rollback. A restrictive, directory-synchronized rollback-first journal restores
an interrupted two-file finalization before the next coordinated delegation read
or manifest write; its durable unlink is the commit point.

Then inspect the result:

```text
zen --setup     # outside the chat: add, edit, or remove bindings; the summary shows every profile's authorized bindings
/agents         # switch profile (role, tools, instructions, default binding)
/models         # override the model for the current session only
```

`/models` is independent from `/agents` and never filters the catalog. A manual
model selection overrides the profile default for the **active session**; it
never widens what a delegated sub-agent may run on, because every sub-agent with
a resolved profile is still limited to that profile's authorized bindings.

> **Configure at least one binding for every profile that should receive
> delegated work.** Without it, the profile is invisible to capability routing,
> exactly like `Builder` in the screenshot.

## Bindings From The Arena Ranking

Instead of choosing a model for every profile by hand, setup can assign the
bindings of all profiles from the **Arena agent leaderboard**, the public ranking
that [arena.ai](https://arena.ai) publishes for agentic work. It is one action in
`zen --setup` > Agent model bindings, **Assign from Arena ranking** (right after
**Done**), and it never runs on its own.

**Source.** Each time you choose the action, setup downloads the `agent`
configuration of the `lmarena-ai/leaderboard-dataset` dataset (split `latest`)
from the Hugging Face datasets server, `https://datasets-server.huggingface.co/rows`.
It reads pages of 100 rows, at most 10 pages: the first 1000 rows of the split,
whatever their category; a longer split is read only up to there. Only the
`overall` rows that have a model name and a score count. A missing or unexpected
rank, organization, margin of error, publish date, or cost is treated as absent and
never fails the download.
Nothing is cached or kept: no file of ZenCODE holds a copy, the ranking and the
matching exist only in memory while the action runs, and the next time you choose
the action the ranking is downloaded again.

**Attribution.** The leaderboard is Arena's data, licensed
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). After a successful
assignment the menu shows `Source: Arena agent leaderboard (arena.ai), published <date>,
CC BY 4.0`, where the date is the latest publish date of the rows (the clause is
left out when no row has one).

**No key, no account.** The request is an anonymous `GET` with no credentials.
Nothing of your configuration is sent: the matching happens on your machine, and
no language model is involved.

### Matching

Each model of the setup session's catalog is looked up in the ranking by name:

- **Arena names.** A final parenthesis is removed from the name. If it holds
  `max`, `xhigh`, `high`, `medium`, `low`, or `minimal` (in any case), that is the
  thinking level of the row; any other label gives no level. The rows of one name
  are the variants of one model, one per thinking level.
- **Keys.** Names and catalog entries are compared in lowercase, without
  diacritics, with every run of letters and digits separated from the next by one
  space (`Claude-Opus 4.5` is `claude opus 4 5`). The keys of a catalog model are
  the name in its `modelID` and its title, when it has one. The name leaves out
  the provider (`anthropic/…`, `claude:…`) and a final tag
  (`deepseek/deepseek-r1:free` is `deepseek r1`), but keeps a tag that is a size
  (`qwen3:32b` is `qwen3 32b`), because another size is another model.
- **First, an identical key.** The first key of the model that equals an Arena
  name is the match.
- **Otherwise, the date.** A final number of 4 or 8 digits (`0514`, `20250514`)
  is taken off both sides and the names are compared again, so `claude-sonnet-4`
  finds `claude-sonnet-4-20250514`. When several names are equal that way, the
  one whose date ends with the date in the catalog wins, then the later date.
- **Otherwise, an earlier version.** A model newer than the ranking uses the latest
  earlier version of the same name with the same major number: `claude-opus-5-6`
  uses `claude-opus-5-5` until it has a row of its own. A later version is never
  used. The version is the first group of numbers of one or two digits, with or
  without a `v`, and the menu marks the row with `(earlier version)`.
- **A name without a version** uses the latest version in the ranking, because such
  an API name serves the current one: `deepseek-flash` uses
  `DeepSeek-V4.1-Flash-20261214`. The menu marks the row with `(latest version)`.
- **Not ranked.** A model with no match gets no new binding from this action. Local
  DS4 models are never matched: the ranking measures the hosted model, not the copy
  that runs on your machine.

### Identity of a binding

A binding names its model by `modelID`, which is resolved against the catalog as
delegation routing resolves it: the reference is compared, in lowercase and
without diacritics, with the `id`, `llmID`, and `modelID` of every catalog model.
When several models match, the binding's `modelProvider` must pick one of them
(by provider title or ID). A reference that still matches several models is
**ambiguous** and identifies none. The **canonical identity** of a binding is the
`id` of the model it resolves to; two bindings that resolve to the same canonical
model are **duplicates**.

### Variant, thinking, and capability

- **Variant.** Among the rows of the matched name, the ones with no level or with
  a level the model offers are compatible. The standard variant is the compatible
  row with the highest score; when no row is compatible, the highest score of
  all. **Reporter** and **Tester** take instead the compatible row with the lowest
  cost per task (the lowest score when no row has a cost), because their work is
  light and frequent; with no compatible row they take the standard one. For complex
  work they use that cheap row only when its capability is 7 or more, otherwise the
  standard one.
- **Thinking.** The binding gets the level of its row when the model offers it,
  otherwise the model's default level. A model that offers no thinking levels gets
  none.
- **Capability.** From the score of the row, on the scale of the rows that your
  ranked models can use: `1 + round(9 × (score − min) / (max − min))`, limited to
  1–10. It says how your models compare with each other, not with the rest of the
  leaderboard.
- **Bands.** Each range of [task complexity](#capability-vs-complexity) (1–3, 4–6,
  7–10) gets at least one model. The best model is 10. The lowest is at most 3. When
  no model is in 4–6, the one nearest to the middle of that range, the best and the
  lowest excluded, moves to its nearest end. The order of the models never changes.
- **Fewer than three different scores** cannot cover three ranges: the scale is then
  the one of the whole leaderboard, and 5 when every score of it is equal.
- **Ties.** The ranking gives each score with its margin of error. When the margins
  of two models of the same organization overlap, the one whose Arena name has the
  newer version goes first, and the two swap their places and capabilities: `GPT-6.2
  Sol` goes before `GPT-6.1 Terra`, which is ahead by less than the margin. The menu
  still shows the score of each. Models of other organizations keep their places, and
  a model never goes past one that is better beyond the margin.

### Policy of each role

The ranked models are ordered by score, best first (the newer version goes first in a
tie within an organization, as above, and the catalog order settles an equal score),
and each role takes its bindings from that order:

| Role | Bindings | Default |
| --- | --- | --- |
| `developer` | all in 4–6 and 7–10 without the first of all | the lowest of its models in 7–10 |
| `builder` | the first | the first |
| `planner`, `reviewer` | the first two | the first |
| `generic` (Assistant) | the default of `developer` | the same |
| `reporter`, `tester` | the two of 1–3 and the two of 4–6 that cost the least per task, and the lowest of 7–10 | the best of its models in 4–6 |

- **Developer** leaves the best model to Planner, Reviewer, and Builder, unless it is
  the only one in 7–10. With no model in 7–10, its default is its best model. The
  models of 1–3 are too weak for its work: simple tasks go to its lowest binding, and
  only when every ranked model is in 1–3 does it take the best of them.
- **Reporter** and **Tester:** a model with no cost in the ranking comes after the
  ones with a cost, and the better score settles a tie. With no model in 4–6, the
  default is the best one of 1–3, otherwise the one of 7–10.

A role with a single ranked model gets that model, whatever the role. Profiles
keep their bindings sorted by `id`, as always: the order above only decides which
models a role takes.

### What is kept

- **Bindings of unranked models stay.** A binding is replaced only when it
  resolves to a ranked model. Every other binding is kept unchanged: one for a
  model the ranking does not know (a live voice model, for instance), one for a
  local DS4 model, one for a model no longer in the catalog, and one whose reference
  is ambiguous.
- **Bindings of ranked models are replaced,** even the ones a role does not take
  (Builder keeps only the first model, for instance).
- **Order.** Profiles keep their bindings sorted by `id`, so a kept binding is
  listed by its id like any other.
- **The default.** With new bindings, the default is the one in the table. An
  agent that gets no new binding (no model is ranked) is not touched, and keeps
  its default.
- **Everything else** in the profiles (instructions, tools, skills) is untouched.

### Conflicts

Assignment is all or nothing. Before any agent changes, every profile is checked,
and the whole assignment is refused when, in any profile:

- a kept binding shares its `id` or its model reference with a new binding, so the
  profile would drop one of the two;
- a new binding does not resolve to its own model alone;
- a kept binding that resolved before would no longer resolve to its model;
- the default would not be the one of the table, or a new binding would not
  survive the save.

Then no agent changes, and the menu shows
`Arena ranking not applied: <reason>; bindings unchanged.`, where the reason names
the profile and the binding at fault.

### Saving

When setup finishes, before it writes `agents.json`, it checks every binding against
the models of the catalog it saves. A binding that does not resolve to one model is
removed, whether this action assigned it or you edited it by hand:

- **absent:** its model is not in the saved catalog (not in `settings.json`);
- **ambiguous:** its reference matches several models and its provider does not
  pick one;
- **duplicate:** it resolves to the same model as another binding; every binding
  of that model is removed.

The default stays when its binding survives; otherwise the first binding by `id`
becomes the default.

### Menu and feedback

**Download.** The menu closes and setup shows
`Downloading the Arena agent leaderboard…` while the ranking downloads. Keys typed
meanwhile are ignored: they are discarded when the download ends, so a key typed
during the wait cannot choose **Done** or discard the assignment.

**Outcome.** The menu then reopens with the outcome in its header, above the
bindings table: the ranking, the source, and the result. The numbers of the
ranking are positions among your configured models, not Arena ranks:

```text
Arena ranking of your configured models (local positions, not Arena leaderboard ranks)
1. <provider> / <model> · <Arena name> · <score> · capability N/10 · thinking <level or —>
2. …
Not ranked (bindings kept): <provider> / <model>, …
Source: Arena agent leaderboard (arena.ai), published <date>, CC BY 4.0
Assigned from the Arena ranking: 10 bindings on 7 of 7 agents.
```

One line per ranked model, in order, with the row that stands for it (the standard
variant). `Not ranked (bindings kept)` appears only when a model has no match
or is a local one.
Names and dates come from the server and are shown as one inert line each, without
control characters. The header wraps to the terminal width; when it is taller than
the room, `Tab` moves the focus to it, `↑` and `↓` scroll it, and `Tab` again gives
the focus back to the list.

When nothing is assigned, the agents stay unchanged and the header says why:

- `Arena ranking unavailable: <error>; bindings unchanged.` when the download
  fails: a connection error, an answer other than 2xx (the status is in the error),
  a body that is not the expected JSON, or a ranking with no usable row.
- `No configured model is in the Arena agent leaderboard; bindings unchanged.` when
  no model of the catalog matches.
- `Arena ranking not applied: <reason>; bindings unchanged.` when a conflict blocks
  it (see [Conflicts](#conflicts)).

### Done, Esc, and Reset

None of these actions writes anything on its own: they change the agents of the
setup session in memory.

- **Assign from Arena ranking** (right after **Done**) does everything described
  above.
- **Done** prepares the agents for saving; setup writes `agents.json` when it
  finishes, as described in [Saving](#saving).
- **Esc** on the Agent model bindings menu discards every unsaved change, the
  assignment included.
- **Reset** (right below it) removes every agent's bindings and default binding at
  once, with no confirmation, whatever their source.
