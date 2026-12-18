# Why ZenCODE

Why this project exists and where it differs from other coding agents.

## Agentic workflow

- Agent profiles (`Developer`, `Builder`, `Planner`, `Reviewer`, `Reporter`) with dedicated tools, skills, model bindings, and instructions — see [agents.md](agents.md).
- `/plan` authored by one read-only `Planner`, with `/plan save` and `/plan load` for reviewable handoffs between sessions of the same project; `/review` delegated to read-only `Reviewer` sub-agents.
- `/goal` works until completion or a genuine blocker on a persistent dependency-aware task graph, executing directly or delegating when useful, with validation and retry. Delegated results still require independent validation.
- Capability-based delegation: each profile's model bindings carry a capability score (1–10) and every task a complexity (1–10), so the coordinator steers each unit of work to the lowest-capability sub-agent that still meets it — matching effort to task instead of picking by seniority. See [bindings.md](bindings.md). A whole provider's bindings can be applied to every profile in one step from `binding-presets.json` — see [bindings.md](bindings.md#binding-presets).
- Dynamic Swift Features: the Builder generates reusable Swift packages as durable tools.
- Change tracking and `/undo` as a safety net.
- Saved sessions with checkpoint trees: per-project snapshots with branching, checkpoints, and in-place restore from any point; per-project graph-backed memory with automatic recall — BM25 keyword retrieval, with no graph expansion by default and no second LLM call, injected into every round of the turn as a character-budgeted block (about 1k tokens by default) — optional semantic search via an embeddings configuration (a remote endpoint with an optional model, or a model that runs on this machine with llama.cpp; set up in `zen --setup`, with an OpenRouter proposal when OpenRouter is a configured provider; pure BM25 when unset), and explicit model-managed durable memory through the five `memory.*` tools; plus optional project `AGENTS.md` guidance read into the agent context when present.
- Modular skills selectable per session, installable from GitHub or a local folder.

## Run anywhere

- Drive ZenCODE with any OpenAI-compatible API endpoint (OpenRouter, local servers, any `/v1` provider), or sign in with your existing **ChatGPT** or **Claude subscription** through the browser — no API key needed.
- macOS, Linux, and Windows (via WSL) with cloud providers or subscriptions.
- Runs on low-power ARM Linux boards such as a Raspberry Pi: model inference stays on the remote provider, so even a small single-board computer is enough to host the agent.

## Full control over tools

- Granular selection with `/tools`: decide exactly which tool groups are exposed (filesystem, shell, text, search, Git, memory, sub-agents, Xcode, Figma, features).
- Disable everything (`/tools none`) for minimal or read-only mode.
- Create new durable tools with the Builder and Dynamic Swift Features.

## Native Swift stack

- Natively compiled for Apple Silicon: no interpreted runtime or Node event loop.
- Strong typing and Swift concurrency: less fragility than JavaScript/Node stacks with large dependency trees.
- Smaller attack surface: a self-contained Swift package, no npm dependency chain.

## Performance

- Low client overhead: prompt assembly, tool dispatch, and streaming run in a single compiled Swift process. The main model uses one provider request per round; optional semantic memory adds a separate call only to the configured embedding endpoint, or to the local embedding server on this machine.
- Resume without re-work: sessions restore from on-disk snapshots and checkpoint trees, so continuing a conversation reuses the saved transcript and plan instead of rebuilding local state from scratch.
- Tiny footprint on modest hardware: compiled ahead of time to a native binary with no interpreter or Node runtime, ZenCODE starts in around 20 MB of RAM, growing with the size of the session it keeps in memory. That makes it an ideal fit for constrained devices like a Raspberry Pi, where it stays fast and responsive while the heavy model work runs on the provider.

## Work environment integration

- ACP agent over stdio: connects to compatible clients including **Xcode 27** as a native coding agent.
- Xcode and Figma tools exposed via MCP when available.

## Extras

- Live voice with a live voice model: `/voice` lets you speak to any agent and hear the answers from the provider's realtime model. See [voice.md](voice.md#live-voice).
- Remote control via Telegram, with voice notes transcribed on the machine into prompts on macOS (Apple speech recognition) and Linux (sherpa-onnx). See [voice.md](voice.md#telegram-voice-messages).
- Simple installation via script.
