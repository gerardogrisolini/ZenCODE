# ZenCODE Documentation

Guides for using, extending, and maintaining ZenCODE. Start with the
[project README](../README.md) for installation.

## Getting started

| Guide | Read it for |
| --- | --- |
| [why-zen.md](why-zen.md) | Why the project exists and how it differs from other agents |
| [zen.md](zen.md) | Modes (TUI, Telegram, headless, ACP), CLI options, TUI commands, scheduled prompts (`/cron`), sessions, task orchestration, and project memory |
| [jsonl.md](jsonl.md) | Versioned headless JSONL protocol, lifecycle records, errors, privacy, and consumer examples |

## Agents and delegation

| Guide | Read it for |
| --- | --- |
| [agents.md](agents.md) | Agent profiles (including the recommended `Assistant` profile), tool groups, sub-agent lifecycle, task graph |
| [bindings.md](bindings.md) | Agent/model/workflow bindings, capability routing |
| [builder.md](builder.md) | Creating Dynamic Swift Features with `/feature` |
| [planner.md](planner.md) | Read-only planning with `/plan`, including `/plan save` and `/plan load` handoffs |
| [reviewer.md](reviewer.md) | Read-only code review with `/review` |
| [reporter.md](reporter.md) | Evidence-based code analysis and reports |

## Integrations

| Guide | Read it for |
| --- | --- |
| [xcode.md](xcode.md) | Running `zen` as an ACP coding agent in Xcode 27 |
| [app.md](app.md) | The native SwiftUI macOS app (`Sources/ZenApp`): requirements, running it, windows and workspaces, the conversation, composer, voice, sessions that guide others, tool consent, status bar, sessions, keyboard shortcuts, available commands, limits, and package layout |
| [voice.md](voice.md) | Live voice (`/voice`) and Telegram voice messages on macOS and Linux: live models, voice-message files, language, privacy, troubleshooting |
| [live.md](live.md) | Conversations with GPT-Live about a session (`/live`) on a ChatGPT subscription, in the terminal and the macOS app: requirements, commands, screen, what goes to OpenAI, troubleshooting |
| [web.md](web.md) | The optional `web-tools` feature (`web.search`, `web.fetch`): installation, inputs, output format, content types, macOS and Linux differences, limits, network policy, troubleshooting |

## Project and maintenance

| Guide | Read it for |
| --- | --- |
| [architecture.md](architecture.md) | Layout contract, module boundaries, dependency direction, validation gates |
| [embedding.md](embedding.md) | Embedding `ZenCODECore` in a host app: composition, isolation, turns, overviews, observing a session, the Telegram channel, the sandbox contract, and the semver policy of the Chat API |
| [memory.md](memory.md) | Durable memory ownership, retrieval, embeddings, recall, and persisted graph format |
| [release.md](release.md) | Release checklist and reproducible installs |
| [security.md](security.md) | Protection model for persisted credentials |
| [editing-tool-size-baseline.md](editing-tool-size-baseline.md) | Size baseline enforced by the local editing-tool contract tests |

## Suggested reading order

1. [why-zen.md](why-zen.md) — decide if ZenCODE fits your workflow.
2. [zen.md](zen.md) — set up and drive the agent day to day.
3. [agents.md](agents.md) and [bindings.md](bindings.md) — configure profiles and
   delegation for `/plan`, `/review`, or optional delegation during `/goal`.
   `/goal` also works directly without sub-agent tools, retaining its task graph.
4. The profile guide matching the work you delegate.
5. [architecture.md](architecture.md) — before changing the codebase itself.

This index is the single catalogue of ZenCODE documentation; the project README
links here instead of repeating it.

- [Authenticated subscription catalogs](subscription-catalogs.md): setup discovery,
  account-scoped last-success cache, metadata and Anthropic live-validation limits.
