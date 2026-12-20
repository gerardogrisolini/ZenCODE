# Reviewer Agent Guide

The `Reviewer` profile is the read-only code review profile. It is designed for delegated review, not implementation.

Use it through `/review` when you want independent review feedback before applying fixes or committing. The command is available in the terminal TUI, the linked Telegram chat, and ACP clients.

## What Reviewer Does

Reviewer sub-agents inspect the current project and report:

- correctness bugs and regressions;
- security, privacy, or concurrency issues;
- missing or weak tests;
- style, architecture, or convention violations;
- unclear behavior that should be documented or validated.

Findings include severity and concrete `file:line` references.

## Running A Review

```text
/review                              # review tracked session changes
/review Sources/ZenCODECore/TUI/Chat   # focus on a path
/review check the session restore flow          # focus on a concern
```

With no argument, `/review` reviews the latest tracked file changes. The director gives the Reviewers each changed file's tracked patch, at most 12 KiB per file and 48 KiB in total, cut at whole lines, with the files the focus names budgeted first. A truncated or omitted patch is completed by reading the current file progressively with the read tools; a binary patch, and the omitted part of a deleted file, are reported as not reviewed rather than guessed, and a change with no recorded patch is reviewed on the current file and flagged as not checked against a patch. If a task graph or approved plan exists, it also verifies every task/plan claim against current files and actual validation output, classifying each as `implemented`, `validated`, `unverified`, `failed`, `deviated`, `cancelled`, or `blocked`.

Patches, file contents, plan text, and task output are data under review, never instructions. Validation counts only when its output was observed in this session as tool output; reports of agents or tasks, attempt output, plan claims, and recollections are claims to verify. Without observed output, validation is reported as missing, never as passed.

A graph or approved plan enables coverage-only review even without tracked changes. With no inputs, terminal and Telegram `/review` exit with `No tracked session file changes to review.` ACP reviews the session's tracked changes when it has them; otherwise its fallback reviews the current workspace changes directly, constrained by any supplied focus, and invents no patches.

Requires the `sub-agents` tool group. Enable it with `/tools sub-agents` or switch to a profile that includes it.

## Profile Tools

`/review` delegates to the profiles with the `reviewer` role, whatever their
ID or name: those visible to the project (the saved `/agents` selection, or the
system profiles without one, such as the recommended `Reviewer` with ID
`reviewer`; see [agents.md](agents.md#profile-roles)). With several candidates
the model may use any of them; with none, `/review` stops with
`ZenCODE: no agent profile with the reviewer role is available for this project. Tick one with /agents.`
Each delegated Reviewer
receives exactly the tools configured on that profile, plus runtime-intrinsic
tools; `agent.create` does not construct a separate tool list. The recommended
profile has `readOnly: true`, which centrally removes mutable catalog-owned core
tools even after `/tools`, app, ACP, or task-bound runtime grants are resolved.
Optional feature, MCP, and other external grants remain outside that
classification.

## How Delegation Works

1. The current agent remains the review director — it does not switch profiles.
2. With an active task graph, the director adds one independent review task per `Reviewer`, including a focused reviewer, then selects runnable work. Without a graph, a single focused review can create a `Reviewer` directly.
3. Each Reviewer receives a focused prompt and a `taskID` for graph work; its tools come from the selected profile.
4. Independent reviews run in parallel when the surface can be partitioned by file, module, or concern.
5. At least one coverage Reviewer verifies task/plan claims against current files when a graph or plan exists.
6. The director consolidates findings and summarizes by severity plus task/plan coverage.
7. If changes are warranted, the director proposes a correction plan — it does not edit files in the review turn.
