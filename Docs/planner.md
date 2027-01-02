# Planner Agent Guide

The `Planner` profile is the read-only planning profile. It authors delegated plans before implementation — it does not edit files.

## What Planner Does

The `Planner` profile inspects the request, conversation, and workspace and
prepares a plan directly when the evidence is sufficient, whether selected
through `/plan` or addressed directly. It asks questions only when a material
decision is genuinely blocking and cannot be resolved from that evidence. Its
plan is a concise, self-contained functional analysis that an implementer can
use with only the plan and the workspace. It provides an ordered, numbered
implementation plan whose every point is self-contained as a specification and
implementable from the plan and workspace after its declared dependencies.
Each point states:

- the concrete observable behavior and relevant flow;
- verified components, files, or symbols involved;
- applicable constraints and edge cases;
- a concrete validation command or manual check; and
- a separate line beginning `Dependencies:`, followed by prerequisite point numbers or `none`.

The plan begins with `Specifiche concordate` and then its numbered
`Implementation plan`. The runtime reads this format strictly: both headings are
written exactly like this, each alone on its line, not translated and not in
bold (a leading `#` is accepted); lists inside a point use bullets, not numbers;
and the `Dependencies:` line has no bullet or bold. A plan that breaks these
rules loses its separate points, and without a recognized heading it is not
taken for a plan (see [How Delegation Works](#how-delegation-works)).

The plan avoids generic formulations, placeholders, repetition, alternatives,
and decisions left to the implementer. It omits context summaries, generic
background, non-pertinent sections, and detail that does not change
implementation; it uses the fewest points and words that preserve implementation
certainty. It resolves needed decisions from the workspace and conversation; when
one is genuinely blocking, it asks one focused question rather than guessing. It
includes non-goals, risks, persistence, compatibility, security, concurrency, and
other cross-cutting details only when they are pertinent to the requested work.
Dependencies form a minimum-safe-edge DAG; independent points remain parallel
where that has a real latency or ownership benefit.

When the work is too large for one coherent plan, the Planner decides on its own
to author several plans to be executed in sequence. The final output is then one
response with one section per plan. Each section starts with its own line
`Piano N/M: <title>` (N counts from 1, M is the total), followed by its own
`Specifiche concordate` and its own numbered `Implementation plan`, whose
numbering restarts at 1. `Dependencies:` may name only points of the same plan.
Each plan is implementable and verifiable on its own once the previous plans are
completed; the plans run in the order they appear, with no dependencies between
plans. A single plan has no `Piano` heading and is unchanged. The runtime reads
each plan's own points from the Planner's text.

## Running A Plan

```text
/plan <goal>          # delegate planning to a read-only Planner
/plan save            # persist the latest complete version of the plan(s)
/plan load            # load the first unfinished saved draft as unapproved
/plan status          # show plan progress and the queued plans
/plan approve         # activate the plan and start implementation
/plan clear           # archive the graph; remove the active plan and queue
```

A goal is required. Examples:

```text
/plan add support for archived memories in the memory search UI
/plan refactor TerminalChat command routing
```

Requires the `sub-agents` tool group. Enable it with `/tools sub-agents` or switch to a profile that includes it (such as `Developer`).

The same `/plan`, `/goal`, and `/review` command families are available from the terminal TUI,
the linked Telegram chat, and ACP clients. All three use the Agent Core command
routing kernel; Telegram keeps the Telegram chat as the response destination,
while ACP keeps the client's original command visible and sends only the hidden
operational prompt to the model. ACP resolves an optional leading `@agent` mention
before command routing.

When a material decision is genuinely blocking, the Planner returns only a
numbered `Planner questions` block and no plan. A question block, or any output
without a `Specifiche concordate`, `Implementation plan`, or `Piano N/M`
heading, keeps the discussion open. A title in bold (`**Specifiche concordate**`,
`**Implementation plan:**`, `**Planner questions**:`) is recognized as a heading
too, although the strict point parser below does not read it. Ordinary follow-up
messages return to the same Planner, or to a new Planner with the goal and
transcript if the previous one no longer exists. Slash commands and live-chat
mentions retain their normal meanings. A new `/plan <goal>` closes the previous
Planner and replaces the unfinished discussion, while `/plan clear` cancels it.
The clarification control state and Planner ownership are runtime-only: neither is
saved in sessions, checkpoints, or the plan library, and collection must restart
after a new session, load/resume, close, or shutdown. Visible
questions and replies may remain in ordinary chat history, but replay never
reactivates the collection and a question block is never accepted by `/plan save`.
While collection is active, `/plan save`, `/plan load`, `/plan approve`, and
`/goal` are refused; `/plan status`, list, delete, a replacement goal, and clear
remain available.

## Profile Tools

`/plan` delegates to a profile with the `planner` role, whatever its ID or
name: the profiles with that role that are visible to the project (the saved
`/agents` selection, or the system profiles without one, such as the
recommended `Planner` with ID `planner`; see
[agents.md](agents.md#profile-roles)). With several candidates the model may use
any of them; with none, `/plan` stops with
`ZenCODE: no agent profile with the planner role is available for this project. Tick one with /agents.`
Selecting the recommended Planner profile directly uses its plan-authoring
policy. The delegated
Planner receives exactly the tools configured on that profile, plus runtime-intrinsic tools;
`agent.create` does not construct a separate tool list. The recommended profile has
`readOnly: true`; the planner role also enforces that core read-only policy for
any planner profile where the flag is absent or false. The filter runs after
`/tools`, app, ACP, or task-bound runtime grants are resolved, removes mutable
catalog-owned core tools, and preserves external or custom non-core grants. Optional
feature, MCP, and other external grants remain outside that classification.

## How Delegation Works

1. The current agent acts only as coordinator: it creates one sub-agent named `plan-author` with a profile that has the `planner` role, asks it to prepare the goal's plan, and never writes, summarizes, or registers the plan or calls `todo.write`.
2. The coordinator waits with `agent.wait` calls of 900 seconds, repeating them while the Planner is running, queued, or pending. If the coordinator ends its turn while the Planner is still working, the runtime waits for it too.
3. The runtime uses the Planner's own output as the turn response, hiding the coordinator's text and replacing it in history. Progress commentary before the Planner's headings is discarded. A question block or output without plan headings keeps the discussion open as described above.
4. For a plan, the runtime reads points from the text with the same strict parser used by `/plan save`: `Specifiche concordate`, a numbered `Implementation plan`, and a separate `Dependencies:` line for every point, with closed and acyclic dependencies. For a `Piano N/M` sequence, the first plan becomes active and the others are queued, each with its own points. If the text does not satisfy the format, it becomes a text-only plan that `/plan approve` implements as one task.

If the Planner produces no output, the turn fails with:

```text
The Planner returned no output for this /plan turn; only the Planner's own output is used as the plan. Run /plan <goal> again.
```

## Saving and Loading Plans

`/plan save` writes a reusable copy of the latest complete version of the plan in
the conversation to a stable, project-scoped plan-library checkpoint owned by the
existing task-graph store.
The graph tasks contain the structured items read from the plan text;
optional checkpoint metadata retains the original goal and complete plan text.
The saved copy is reset to an unapproved draft with pending task statuses, so it
does not carry execution progress or active attempts into another session. In
the current session the saved plan becomes the active one, with its queue; an
approved plan that is not completed stays active when another plan is saved. No
separate plan store or directory is created, and `/sessions new` can discard the
live chat checkpoint without deleting the saved plan.

When the Planner authored a sequence of plans, the first plan becomes the
active, unapproved plan of the session and the following ones form a queue of
plans, persisted with the saved session (an optional field: sessions saved
earlier still load). `/plan save` then saves all the plans of the sequence, the
active one and the queued ones, to the project library in one atomic write and
in sequence order, so their save times increase in that order. Saving again a
plan that is already in the library keeps its original position (its original
save time) instead of moving it to the end. Each plan of a sequence is saved
with the goal `Piano N/M: <title> — <original goal>`.

### Which version is saved

`/plan save` follows the versions of the plan through the conversation, from the
active plan on (from the start without one), and saves the latest complete one.
Text before the first plan heading of a reply is dropped.

- A reply in the strict Planner format — `Specifiche concordate`, a numbered
  `Implementation plan`, and a `Dependencies:` line on its own line for every
  point, with closed and acyclic dependencies — is a complete plan, saved with
  its structured tasks and dependencies exactly like a plan produced by `/plan`,
  so `/plan load` and `/plan approve` use one task per point. Several plans in
  that format, each under its own `Piano N/M: <title>` line, are all saved.
- A reply with plan headings that the strict parser rejects is saved as a
  text-only plan when it has both `Specifiche concordate` and
  `Implementation plan` and its points do not start past 1. Without any earlier
  version and no approved plan, plan headings are enough. A text-only plan
  receives one stable implementation task at approval time rather than an
  invented task breakdown.
- In a sequence, a reply with only some `Piano N/M` sections replaces those
  plans and keeps the others, when every section is a complete plan and its
  numbers match one of the sequence.
- A plan without headings is rewritten by a reply that keeps at least half of
  its words.
- Replies that only change some points, comments, and `Planner questions` are
  never applied. When such a reply answers a later message of yours, `/plan save`
  says that its changes are not in the saved copy: ask for the full updated plan
  and run `/plan save` again.
- Without any plan and with no active one, the latest non-empty assistant
  response is saved as a text-only plan.

A complete plan that shares at least half of the words of the shorter text with
the current version is a **revision**: it keeps the plan ids and the original
goal and replaces the saved copies, and the copies of the plans it drops are
removed from the library unless completed. Below that, it is a **different**
plan: it is saved beside the earlier one, which is left untouched, with the
request that originated it as its goal. An approved plan is never revised: a
plan written after it is a new one, which must be whole (so that implementation
reports do not count), and the approved plan stays the active plan of the
session until it is completed.

A plan of the conversation whose text is exactly that of a saved copy not yet
completed is that copy, so its later revisions still update it when no plan is
active, for instance after `/plan clear` or an agent switch.

In a session for the same working directory with **no active plan**, `/plan load`
retrieves the first saved plan that is not completed — the oldest save among the
unfinished drafts, not the newest — displays it, adds it to the model context,
and resets it to **unapproved** with pending task statuses so it can be reviewed
or revised safely. It refuses to replace an active plan; run `/plan clear` first
when replacing one. Loading does not resume old execution attempts or the source
session and never starts implementation automatically. Use `/plan approve` only
after the loaded plan is ready.

A sequence therefore continues through the library, one plan per session. With
the plans saved in order, `/plan load` loads plan 1; once plan 1 is completed
and its library copy is marked as completed, the next `/plan load` in a later
session loads plan 2, and so on. The session never promotes the next queued
plan on its own. While plans are queued, `/plan approve` approves and implements
only the active (first) plan, `/plan status` shows the active plan and lists the
queued ones, and `/plan clear` discards the active plan and the queue; the
copies saved in the library are untouched. `/plan list` is unchanged and shows
the newest save first.

`todo.write` itself is session-scoped in-memory compatibility state; durable plan data belongs to `SessionTaskOrchestrator` and its atomic task-graph checkpoint.

## After Approval

`/plan approve` creates and activates the graph in the current session, then
immediately starts implementation with the current profile — no additional
prompt is needed. Use `/plan status` during implementation to see graph-projected
progress (`pending`, `in_progress`, `awaiting_validation`, `completed`,
`blocked`, `failed`, `cancelled`).

The intended loop:

```text
/plan <goal> -> /plan save -> /sessions new (or /plan clear) -> /plan load -> review/revise -> /plan approve -> implementation -> /review
```

For a sequence of plans, the loop from `/plan load` repeats for each plan, one
per session: load -> review/revise -> approve -> implementation -> `/review`,
then load the next plan once the previous one is completed.
