# DS4 in-process engine

ZenCODE runs a DS4 model inside the `zen` process. There is no `ds4-server`, no
HTTP endpoint, and no loopback port. `ZenCODECore` loads a small library,
`libzencode-ds4`, that is built on your machine from your DS4 checkout, and calls
it directly. `zen` has no compile-time dependency on DS4.

The architecture and persistence contract behind this guide is in
[architecture.md](architecture.md#ds4-local-runtime-compatibility-ownership-and-persistence).

## Overview

| Part | What it is | Where |
| --- | --- | --- |
| Engine library | `libzencode-ds4.dylib` (macOS) or `libzencode-ds4.so` (Linux): a ZenCODE C shim (ABI v5) compiled against the `ds4.h` of your checkout and linked with the objects of the DS4 Makefile | `<support>/ds4/engines/<backend>-<hash16>/` |
| Build | `Scripts/build-ds4-engine.sh`, run by `zen --setup` or by hand | Writes the library and `build.json` next to it |
| Runtime | Loaded at runtime with `dlopen` (`RTLD_NOW` and `RTLD_LOCAL`); every engine call runs on one dedicated thread. On macOS a `zen` signed with a certificate loads only an engine signed with the same one (see [Engine signature](#engine-signature-macos)) | One engine per `zen` process |
| Provider | The DS4 provider, with a `ds4Runtime` on each of its models | `settings.json` |

`<support>` is the ZenCODE support directory (`~/.zencode` by default). Setup
copies the shim sources and `build-ds4-engine.sh` (executable) to
`<support>/ds4/shim/` before it builds.

## Requirements by backend

| Backend | Host | Toolchain | Build option (default) |
| --- | --- | --- | --- |
| `metal` | macOS | Xcode Command Line Tools; the checkout's `ds4_metal.m` and `metal/` | None |
| `cpu` | macOS or Linux | `cc`; the shim is built with `-DDS4_NO_GPU` | None |
| `cuda` | Linux | `nvcc` from the CUDA toolkit (`CUDA_HOME` or `NVCC`); the checkout's `ds4_cuda.cu` and `cuda/mmq/` | `--cuda-arch` (`native`); manifest `cudaArch` |
| `rocm` | Linux | `hipcc` from ROCm (`/opt/rocm` or `HIPCC`); the checkout's `ds4_rocm.cu` and `cuda/mmq/` | `--rocm-arch` (`gfx1151`, the `strix-halo` target); manifest `rocmArch` |

Every backend needs `make`, a C compiler (`CC`, default `cc`), a SHA-256 tool
(`shasum`, `sha256sum`, or `openssl`), and these files of the checkout:
`Makefile`, `ds4.h`, `ds4.c`, `ds4_kvstore.c`, `ds4_kvstore.h`,
`ds4_gpu_args.c`, `ds4_gpu_args.h`, `ds4_distributed.h`, and `ds4_tp.h`.
The build script stops with a message when one of them is missing.

Verification status: the `metal` build was verified with a real toolchain on
macOS and the `cpu` build on Linux arm64. `cuda` and `rocm` were verified only
with fake toolchains, so a run on a real GPU is still open.

## Building the engine library

Setup builds the library for you (see [Setup](#setup)). To build it by hand,
run the script with the same arguments setup uses:

```sh
Scripts/build-ds4-engine.sh --root ~/Projects/ds4 --backend metal \
  --shim <support>/ds4/shim --output <output-file>
```

With a `zen` that is installed without the repository, run the script that
setup extracted: `<support>/ds4/shim/build-ds4-engine.sh`. The manual command
that setup prints after a build error uses that path.

| Option | Meaning |
| --- | --- |
| `--root <dir>` | DS4 checkout, which contains `ds4.h` and the Makefile |
| `--backend metal\|cpu\|cuda\|rocm` | Backend to build |
| `--cuda-arch <arch>` | nvcc architecture, for example `sm_120` or `native` (CUDA only) |
| `--rocm-arch <arch>` | ROCm target, for example `gfx1151` (ROCm only) |
| `--shim <dir>` | Directory with `zencode_ds4_shim.c` and `zencode_ds4_abi.h` |
| `--output <file>` | Library to produce; `build.json` is written next to it |

Environment variables: `CC`, `CUDA_HOME`, `NVCC`, and `HIPCC` select the
toolchain, as in the DS4 Makefile. `ZENCODE_DS4_BUILD_JOBS` sets the number of
parallel make jobs (default: the CPU count, at most 4).

For ZenCODE to find the library, `--output` must be
`<support>/ds4/engines/<backend>-<hash16>/libzencode-ds4.dylib` (or `.so` on
Linux). The hash is the first 16 hex characters of the SHA-256 of `ds4.h`,
`zencode_ds4_shim.c` and `zencode_ds4_abi.h` concatenated in that order:

```sh
cat <checkout>/ds4.h <shim>/zencode_ds4_shim.c <shim>/zencode_ds4_abi.h | shasum -a 256 | cut -c1-16
```

The script behaves as follows:

- It builds only the DS4 objects that the library links, by name. Other DS4
  programs are neither rebuilt nor relinked, and `make clean` never runs. The
  object files are written in the checkout, as `make` does, but the checkout's
  programs are not overwritten.
- On Linux it deletes those objects first and rebuilds them with `-fPIC`, which
  `make` cannot detect on its own.
- `build.json` records the root, backend, architecture, date, hash, and
  `abiVersion`.

A change to `ds4.h`, to the shim, or to the ABI header changes the hash and
therefore the directory. Setup reports the library as **rebuild required**
when:

- the expected library exists, but its `build.json` is missing, cannot be read,
  or records another DS4 root, another backend, or another architecture (for
  example after you change the DS4 folder, `cudaArch`, or `rocmArch`);
- the expected directory has no library, but another `<backend>-<hash16>`
  directory of the same backend contains one.

Otherwise it reports the library as **missing**. In both cases the build goes
into the expected directory.

A change only to `ds4.c` does **not** change the hash, so the library is not
reported as stale. After you update `ds4.c`, run the script again with the same
arguments.

The shim sources and the build script are embedded in the binary, so an
installed `zen` can build the library without the repository. Three files are
embedded: `zencode_ds4_abi.h`, `zencode_ds4_shim.c`, and `build-ds4-engine.sh`.
Their canonical copies are
`Sources/ZenCODERuntime/Resources/DS4Engine/zencode_ds4_abi.h`,
`Sources/ZenCODERuntime/Resources/DS4Engine/zencode_ds4_shim.c`, and
`Scripts/build-ds4-engine.sh`. `Scripts/GenerateDS4EngineShimSources.swift`
generates the embedded copy (`DS4EngineShimSources.generated.swift`). Run it with
`--check` to confirm that the copy is current.

### Engine signature (macOS)

The engine is a file that you, and any program that runs as you, can write. Code
in a replaced library would read what the Keychain gives to `zen`. So a `zen`
signed with the local certificate (see
[Code Signing on macOS](zen.md#code-signing-on-macos)) loads only an engine
signed with the same certificate, checked on a private copy of the file.

- Setup signs each engine that it builds or rebuilds. macOS asks to use the key
  of `zen`: enter the password of your login keychain and choose **Allow**, never
  **Always Allow**.
- An engine built before, or one whose signature you did not confirm, is not
  loaded. In the DS4 section of setup, choose **Manage DS4 models**, then
  **Done**: setup asks `Sign this DS4 engine without compiling it again?`
  (default No). Signing declares that you trust what the file holds now, which
  ZenCODE cannot check. If in doubt, choose **Rebuild the DS4 engine**.
- The build script does not sign. After a build by hand, sign the library with the
  certificate of `zen`, or use the command that setup prints after a build
  error, which does both. `codesign -d -r- "$(command -v zen)"` prints the
  certificate as `certificate leaf = H"<sha1>"`:

  ```sh
  codesign --force --sign <sha1> --identifier zencode-ds4-engine \
    --timestamp=none <output-file>
  ```

- A `zen` signed ad hoc, such as a build of `swift build`, loads any engine. A
  `zen` signed with another certificate, for example an Apple one, loads none and
  cannot build one: use a `zen` installed by `Scripts/install.sh`.
- On Linux nothing changes.

## Setup

1. Run `zen --setup` and select **DS4 local runtime (in-process engine)**, or
   reconfigure the DS4 provider from **Providers and models**. Both use the same
   flow and never call `/models`, because setup never loads the engine. When DS4
   is already configured, the section first asks whether to manage the models
   or to rebuild the engine; see
   [Rebuild the DS4 engine](#rebuild-the-ds4-engine).
2. Enter the absolute path of the DS4 checkout. A previously configured folder
   is offered as the default.
3. ZenCODE scans only `<folder>/*.gguf` and `<folder>/gguf/*.gguf`, read-only.
   Each model of the DS4 provider is one of these GGUF files.
   - When no model is configured in the folder yet, setup shows every regular
     GGUF in a multi-select menu and asks the questions of each file you
     select. Vision encoders and DSpark support models are not listed (see
     **Add models** below). An empty selection or cancelling leaves the
     settings unchanged.
   - Otherwise setup opens the **DS4 models** menu, where you work on one model
     at a time; see [Manage the DS4 models](#manage-the-ds4-models).

   Saved models whose GGUF is not in the folder are removed (setup prints a
   note for each one). When you enter a different folder, the other saved
   models move to it with their settings, without their vision projector or
   DSpark support model when the new folder lacks that file.
4. For each model that you add or configure:
   - choose the backend from `metal`, `cuda`, `rocm`, and `cpu` (default: the
     model's previous backend, otherwise `metal` on macOS and `cpu` elsewhere);
   - set the runtime tuning (listed below);
   - optionally choose a vision projector from the other GGUF files of the
     folder. A Mistral 5 model is not asked: its GGUF holds the vision encoder;
   - for a DeepSeek model, choose its DSpark support GGUF to turn DSpark on, or
     **Off**. Only a support model that DSpark already used is proposed again.
     The other families (GLM, Qwen, and Mistral 5) use their built-in MTP
     instead, asked in the tuning;
   - the API model id is never typed. Setup takes it from the catalog of known
     models, then from the file name, then from the id already saved for the
     model when it is a served id. Only when none of the three identifies it,
     setup asks you to pick it from a menu of the ids that DS4 serves.
5. Setup checks the engine library of each model. A library that is
   built needs nothing. A library that is missing, or that must be rebuilt, is
   built after you answer **Build the DS4 engine now?** (default: yes). Setup
   asks this once for all the libraries to build; they are deduplicated by
   folder, backend, and architecture. If you decline, setup prints
   `DS4 engine build skipped. Run the DS4 setup again to build it before using DS4.`
   - If `ds4.h` is missing from the folder, the library cannot be derived. Setup
     prints `DS4 engine (<target>) not built: <error>` and does not offer the
     build.
   - If the build fails, setup prints the error and, when the script was already
     extracted, the manual command. For an unsupported platform, an invalid
     architecture, or an error while extracting the shim, there is no manual
     command: setup tells you to fix the problem and run the DS4 setup again.
   - In every case the staged configuration is kept.

   On macOS setup signs what it builds, and offers to sign a built engine that
   this `zen` does not load (see [Engine signature](#engine-signature-macos)).

   The library state (built, missing, or rebuild required) is shown in the setup
   detail of the provider.
6. Finish setup normally. Only the final setup transaction writes settings.
   Non-DS4 providers, models, API keys, and unrelated settings are kept.
   The models you did not configure keep their settings, and every model
   keeps its id, title, parameter overrides, and thinking options. Setup also
   assigns each DS4 model the `/think`
   levels of its family, without asking anything (see
   [Thinking](#thinking-think)); a model that already has saved levels keeps
   them, and a model configured earlier without levels gets them when you run
   the DS4 setup again.

Setup never downloads a checkout or model weights, probes the hardware, loads a
model, or calls `/models`. Each model keeps its own launch parameters. A new
model starts from the defaults and never inherits the settings of another model.

### Manage the DS4 models

The **DS4 models** menu lists the configured models with their backend,
context, SSD streaming, MTP or DSpark, and vision projector (a Mistral 5
model shows `vision built-in`).

- Select a model, then **Configure** to answer its questions again (step 4) or
  **Delete** to remove it. The other models are not asked anything.
- **Add models** lists the GGUF files of the folder that no model uses yet.
  Vision encoders and DSpark support models are not listed, because they are
  never loaded as a model: setup recognizes them by name (`*DSpark*`,
  `mmproj-*`, `*-Vision-Encoder`, or a name that ends in `-Vision`). They are
  still offered as vision projector and DSpark support model in the questions
  of a model. The Vision Experimental models (`DeepSeek-V4-Flash-Vision-Exp-*`)
  are listed.
  Setup asks the questions of each file you select. A file that had a model
  before this setup starts from that model's settings.
- **Done** keeps the models as they are in the menu and goes on to the engine
  build. At least one model must remain: to remove DS4, delete its provider in
  **Providers and models**.

Esc inside **Configure** or **Add models** discards only that step and returns
to the menu. Esc on the menu discards every change made in it and leaves the
settings unchanged.

### Rebuild the DS4 engine

When DS4 is already configured, the **DS4 local runtime (in-process engine)**
section first shows a menu with two entries. Esc leaves the settings unchanged
and builds nothing.

- **Manage DS4 models** asks for the folder, then opens the
  [DS4 models](#manage-the-ds4-models) menu.
- **Rebuild the DS4 engine** recompiles the library of every configured model in
  place. It rebuilds each library even when setup reports it as built, it does
  not ask **Build the DS4 engine now?** (choosing the entry is the confirmation),
  and it changes no setting. Libraries are deduplicated by folder, backend, and
  architecture. For each one setup prints
  `==> Rebuilding the DS4 engine (<target>)`, then
  `DS4 engine rebuilt (<target>): <path>`. A folder without `ds4.h` is reported
  as `DS4 engine (<target>) not built: <error>` and skipped. A failed build prints
  the error and the manual command, like the build of the flow above.

Use the rebuild after you update the DS4 checkout. Setup reports a library as
**rebuild required** only when `ds4.h`, the ZenCODE shim, the folder, or the
architecture change (see [above](#building-the-engine-library)), so a change to
`ds4.c` alone is not offered as a rebuild. A `zen` that already uses DS4 keeps the library it loaded
until it restarts.

### Runtime tuning asked by setup

Each value is asked per model and defaults to the saved value of that model.
Esc on any prompt discards the answers for that model: in the DS4 models menu
you return to the menu, otherwise the settings stay unchanged.

| Prompt | Setting | Range and default |
| --- | --- | --- |
| Context window | `--ctx` (`contextWindow`) | 1 to 1,048,576 tokens; 65,536 |
| SSD streaming | `--ssd-streaming` | Off |
| MTP | `--mtp` (multi-token prediction built into the GGUF) | GLM, Qwen, and Mistral 5 only; off. DeepSeek models use DSpark instead and always get MTP off |
| CUDA or ROCm architecture | `cudaArch` or `rocmArch` | Asked for `cuda` or `rocm` only |

The vision projector and, for DeepSeek, the DSpark support model are chosen
from the GGUF files of the folder (step 4). A Mistral 5 model asks for no
projector, because its GGUF holds the vision encoder. Choosing a DSpark support
model sets `dspark` and stores the file as `mtpRelativePath`; the other families
get `dspark` off and no `mtpRelativePath`.

Setup does not ask quality mode, warm weights, CPU threads, prefill chunk, MTP
draft tokens and margin, extra engine arguments, or the SSD cache, preload,
and cold options. A model keeps the values it already has, and a new model
gets the DS4 defaults. They remain in the settings file (see below).

## What is persisted

Each DS4 model records an optional `ds4Runtime` object. `rootDirectory` is
required; every other key is optional when decoding, so older manifests load
unchanged.

| Key | Meaning |
| --- | --- |
| `rootDirectory` | Canonical absolute path of the DS4 checkout |
| `modelRelativePath` | Model file, relative to the checkout |
| `backend` | `metal`, `cuda`, `rocm`, or `cpu` |
| `contextWindow` | Context window (`--ctx`) and the context size ZenCODE uses for the model |
| `ssdStreaming`, `ssdStreamingCacheExperts`, `ssdStreamingCacheBytes`, `ssdStreamingPreloadExperts`, `ssdStreamingCold` | SSD streaming and its cache, preload, and cold options |
| `mtp` | Built-in MTP of the GLM, Qwen, and Mistral 5 GGUFs |
| `visionRelativePath` | Vision projector GGUF, relative to the checkout; setup does not set it for Mistral 5 |
| `mtpRelativePath` | MTP/DSpark support GGUF, relative to the checkout; setup stores the DSpark support model of a DeepSeek model here |
| `dspark`, `mtpDraftTokens`, `mtpMargin` | DSpark, draft tokens (1 to 16), and MTP margin (0 to 1000) |
| `quality`, `threads`, `prefillChunk`, `warmWeights` | Engine options |
| `cudaArch`, `rocmArch` | Architecture used when the library is built |
| `extraEngineArguments` | Opaque tokens for DS4's distributed, tensor-parallel, or multi-GPU options; the shim validates them with DS4's public parsers |

Auxiliary files are relative to the checkout and must not be symlinks. The
retired keys are ignored when decoding and never written: `batchedSessions`,
`power`, `steeringRelativePath`, `steeringFFN`, `steeringAttn`, and
`engineSessions`. The engine always runs at full power and without
directional steering, and the session pool capacity is not a setting (see
[Session pool](#session-pool)).

The provider base URL, `http://127.0.0.1:8000/v1`, is a compatibility
placeholder. The engine runs in-process and does not use it.

Nothing else is stored: not the process or engine state, or the KV cache.
The only DS4 state that reaches disk is the optional
checkpoint described in [KV checkpoints](#kv-checkpoints-ds4kv).

## Runtime

### One engine per process

- The `DS4EngineRegistry` keeps at most one engine open per `zen` process. Asking
  for a different DS4 model closes the open engine after the generation in
  progress, then opens the new one.
- Generations are serialized by a FIFO lock: one `sync` and `generate` round at a
  time. Sub-agents that use the same model share its engine and queue.

### Session pool

- Each ZenCODE session has one DS4 session in the engine. The pool holds 2
  sessions and evicts the least recently used one. The limit is fixed in
  ZenCODE, is not configurable, and is never passed to the engine, which sizes
  its memory for one session, like `ds4-agent`.
- An evicted session is rebuilt from the common prefix on its next turn.

### Instance lock

- DS4 holds an instance lock on `/tmp/ds4.lock`, or on the path in
  `DS4_LOCK_FILE` when it is set. A DS4 process that starts while the lock is
  held fails with `DS4 instance lock is held (<detail>): another DS4 process is using this model. Stop the other ds4-server/ds4-agent/ZenCODE session and retry.`
- A model is never shared between processes. Stop the other `zen`, `ds4-agent`,
  or `ds4-server` process and retry.
- Before it opens the model, the shim checks that the model GGUF and the MTP
  and vision GGUFs can be opened, are regular files, and are at least 32 bytes
  long. Otherwise DS4 would call `exit()`.

### Errors and limits of DS4

- The stderr of DS4 is captured while the engine opens and while a session is
  created. The captured text is included in the error message.
- DS4 calls `exit()` when a GGUF is malformed or unsupported, and that ends
  `zen`. This is an accepted limit.
- The Metal kernel sources are found in the checkout. The shim exports
  `DS4_METAL_<STEM>_SOURCE` for each `<root>/metal/<stem>.metal`.

Closing an agent backend (for example on an agent switch) releases only its DS4 sessions; the loaded model stays resident. The engine is closed when `zen` exits normally, when a different DS4 model is requested, or when a new agent backend uses a non-DS4 model while no DS4 session is live. On a normal exit the engine closes only when nothing uses it: no DS4 session is live, and no generation or engine opening is in progress. This check never waits; when the engine is in use, it is left open. An exit by signal does not go through this close: the operating system frees the memory and the lock.

## Using DS4 in ZenCODE

The runtime values of the model (the keys above) come from its settings and
apply when the engine opens; no command changes them while a session runs.

### Thinking (`/think`)

Setup assigns each DS4 model the thinking levels of its family, with `high` as
the default level, so `/think` and the model picker offer them:

| API model id | Levels |
| --- | --- |
| `deepseek-v4.1-flash` (DeepSeek V4.1) | `off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` |
| `mistral-5-nano`, `mistral-5-flash` (Mistral 5) | `off`, `low`, `high`, `max` |
| Every other id (DeepSeek V4, GLM, Qwen) | `off`, `low`, `medium`, `high`, `max` |

Only the levels that select a different DS4 mode are offered: for the other
families `minimal` is the same as `low`, `xhigh` the same as `high`, and `ultra`
the same as `max`. Levels already saved for a model are kept as they are. A
model configured before setup assigned the levels gets them when the DS4 setup
is run again.

Mistral 5 has no `medium`: ds4 maps it to `high`, because its settings know
only `low`, `high`, and `max`. So `minimal`, `xhigh`, and `ultra` are the same as
`low`, `high`, and `max`, and Mistral 5 writes its reasoning between `[THINK]`
and `[/THINK]`.

The selected level maps to the DS4 think mode as follows:

| ZenCODE level | DeepSeek V4.1 (effort level) | Other models (DS4 mode) |
| --- | --- | --- |
| `off` | None | None |
| `minimal` | 10 | LOW |
| `low` | 25 | LOW |
| `medium` | 50 | MEDIUM |
| `enabled` or `high` | 75 | HIGH |
| `xhigh` | 90 | HIGH |
| `max` or `ultra` | 100 | MAX |

Without a selected level the mode is `enabled`, that is HIGH (75 for DeepSeek
V4.1), the default of ds4-agent.

DS4 adapts the mode to the context size, and it lowers MAX when the context is
below the minimum of the model.

### Sampling

Without overrides, a round samples with temperature 0.6, top-p 0.95, min-p 0,
and top-k off. GLM uses temperature 1.0 with the same other values. Mistral 5
uses temperature 1.0, top-p 1.0, min-p 0.005, and top-k off. Qwen4-35B uses
top-k 20, as ds4-agent does: without top-k every draw goes through the
whole vocabulary on the CPU, and exact MTP sampling (`mtp`) makes up to three
draws per draft, which cancels most of the speedup. The generation parameters
of the model in ZenCODE take precedence. Except for GLM and Mistral 5, which
use the ds4 values, these defaults differ from the defaults of ds4-agent.

### Transcript and tools

- Prompts are rendered in tokens with the native chat template and tool syntax
  of the model family: DSML for DeepSeek V4, DSML41 for DeepSeek V4.1, the GLM
  and Qwen syntaxes, and the Mistral 5 syntax (`[TOOL_CALLS]name[ARGS]{json}`).
  The KV cache of the common prefix is reused, and only the new suffix is
  prefilled.
- Turns that were already sent are reproduced exactly, from private `ds4_*` keys
  on the in-memory messages. A turn the engine generated is replayed with the
  exact token ids it sampled (`ds4_raw_tokens`), not with a new tokenization of
  its text: tokenizing the text again can split it differently, and a model with
  recurrent state (Qwen3.8-Flash-Next) would then find a divergence before the
  end of the live state and rebuild the whole prompt (`DS4 prefill: 0 cached`).
  The ids carry the identity of the model that produced them
  (`ds4_raw_tokens_model`, `<model id>-<routed quant bits>-<model name>`) and
  are replayed only by that model; with another model, or for turns without ids,
  the raw text is tokenized instead. Those keys are never saved in snapshots and
  are never sent to other providers.
- With MTP, the end-of-turn token can arrive as an accepted draft, already
  evaluated. The other families rewind it and keep their KV. Mistral 5 cannot
  rewind its state without losing the whole KV, so the engine keeps that token
  in the cache: the next prompt closes the turn with the same token, and only
  the new suffix is prefilled.
- The system prompt is repeated every 50,000 tokens.
- A malformed tool call is returned to the model with a reminder of the syntax.
  Sampling is greedy on the structural parts of a tool block (the opening, the
  tags between the parameters, and the end of a value), as in ds4-agent. The
  content of the parameter values is sampled normally.
- Mistral 5 tool calls are not sampled greedily: the tool syntax is sampled like
  any other text. Its calls are confirmed only by the end-of-turn token: a
  complete block that ends without it fails with
  `missing end of turn after tool call`.
- While the model writes a call to `local.write`, `local.append`,
  `local.edit`, `local.replace`, `local.multiEdit`, or `local.applyPatch`,
  the terminal draws it live, as ds4-agent does, with one difference in the
  header row: ds4-agent labels its calls with a short word (`write`, `append`,
  `edit`, `replace`), while ZenCODE names the tool canonically (`local.write`,
  `local.append`, `local.edit`, `local.replace`, `local.multiEdit`,
  `local.applyPatch`). The header shows only
  the icon and the canonical tool name, never the path, whichever order the
  model writes its arguments in (the path before the text, or after it as in
  `new`, `old`, then `path`); the text follows as it is generated.
  The old and new text of an edit start with `- ` and `+ `. For
  `local.multiEdit`, every `old` and `new` of `edits` is shown the same way, in
  order and without a separator between the edits, and without the JSON around
  it: the strings are decoded as they stream, so the quotes, brackets, keys, and
  escapes are not shown (`\n` is a line break). If the JSON of `edits` is
  malformed, the drawing of that argument stops where it breaks. For
  `local.applyPatch`, the text of `patch` (or of its alias `diff`) is shown as
  it is: its rows already start with their `+`, `-`, or space, so nothing is
  added. A finished row is repainted when it is plain ASCII and narrower than
  the terminal: with the syntax colors of the file's extension or, in a patch,
  with the diff colors (file headers, hunks, additions, removals), the source
  of additions, removals, and context rows in the syntax colors of the file of
  its section (the last `*** Add File:`, `*** Update File:`,
  `*** Delete File:`, or `+++` file header; before the first one only the diff
  colors apply). Any other row stays as written, a line of a patch that other
  output splits included, and
  block comments are colored one row at a time. Nothing is cut: a long file
  scrolls in full. The text is the one the model writes, before any unescaping
  of the call (the JSON strings of `edits` excepted). When other output lands
  while a file is being written (a system message, a request for authorization),
  the preview closes at the end of the row it is on and reopens with its header
  (the tool name alone) at the next text of the call; a path that streams in
  the meantime writes nothing. When the call is complete its compact tool block
  follows. When the block follows the preview of the same tool and path right
  away (no message, overview, or other output in between), the tool-call block
  the model wrote drew only that call, and the channel is an interactive
  terminal, the block does not repeat the header and keeps only
  its status row under the last row of the preview, without a blank row: the
  path and the status (`/tmp/Example.swift ✅ 1.38ms`). For a patch the path is
  the first file it names, followed by `(+N more)` when it names several
  (`/tmp/A.swift (+1 more) ✅`). The path appears only there, whichever order
  the model wrote its arguments in. Otherwise
  it keeps its header and target as for any other tool. The calls of one
  tool-call block run only after the model has written the whole block, so
  when it draws several calls (for example many `local.edit` calls on the
  same file) all the previews come first, and then every call shows its full
  compact block, in order.
  Every other tool shows only its compact block.
  The preview exists only in the terminal chat: ACP, the headless and JSONL
  output, Telegram, the macOS app, saved sessions, and sub-agents never receive
  it.

### Context and compaction

- The context window is the one reported by the open engine. In practice it is
  the `contextWindow` of the manifest, passed as `--ctx`. The manifest is the
  fallback when the engine does not report it.
- ZenCODE compacts the session when the prompt reaches 85% of the context, or
  when the free room is at or below `max(min(8192, ctx/8), reserve + 128)`. The
  reserve is derived from the compaction request, as in ds4-agent. Compaction is
  deterministic: the compaction request is never sent to the model.
- A round generates at most `min(maxOutputTokens, ctx - prompt - reserve)`
  tokens, with `maxOutputTokens` at 50,000 when unset. The compaction reserve is
  subtracted from the free room as well. When the result is not positive, the
  request fails with `The DS4 context is exhausted: ...`.

### Throughput

- While a DS4 model works, the status bar of the TUI shows a single throughput
  label after the token counters. Only DS4 shows it; other providers do not.
- During prefill the label is `p:1.2k/8.0k 512.0 tok/s`: the tokens evaluated so
  far out of the tokens to evaluate in this sync (the prefix already in cache
  is not counted), and the prefill speed. It is `p:0/8.0k` until the speed can
  be measured.
- After prefill, and during generation, the label is `p:512.0 g:42.1 tok/s`: the
  prefill speed next to the live generation speed. When the whole prompt was
  already in cache, only `g:` is shown.
- The label updates at most every 250 ms. The first update of each phase is
  immediate.
- At the end of a round the exact values reported by the engine stay on screen
  until the next request replaces them.
- Speeds always have one decimal.

### Vision

- With `visionRelativePath` set, or for a Mistral 5 model (its GGUF holds the
  vision encoder), images in user messages and tool results are encoded for the
  model. The temporary files are written to `<support>/ds4/tmp`
  and removed right after use. Image observations from tools are sent in the
  user role.
- Without a vision projector, and for a model other than Mistral 5, images are
  removed from the session and the diagnostic
  `DS4 model has no vision encoder configured; images were ignored` is shown.
  Each removed image is replaced by a text notice in the message or
  tool result that carried it, saying that the image was removed and must not
  be guessed, so the model does not believe it saw it. The notice stays in the
  session history.
- If an attached image cannot be read or encoded, all images are removed the
  same way and ZenCODE shows `DS4 could not use the attached images (<reason>);
  images were ignored`. The notice then says that the image could not be read
  or encoded.
- Limit: the images in the history are encoded again on every round.

## KV checkpoints (`.ds4kv`)

- A checkpoint is written only by `/sessions save` and `/sessions <name>`. It is
  stored next to the session file as `<name>.ds4kv`.
- When a session with a DS4 model is loaded, its checkpoint is restored and
  ZenCODE shows `Restored DS4 KV checkpoint.`. If the checkpoint is not
  compatible with the engine, ZenCODE shows
  `DS4 checkpoint not compatible, the prompt will be re-evaluated.` and evaluates
  the prompt again.
- A checkpoint is skipped when the session contains images
  (`KV checkpoint skipped: session contains images.`) or when there is no live
  DS4 state for the session (`DS4 KV checkpoint skipped: no live DS4 state for this session.`).
  Saving never opens the model. Restoring does: it opens the model if it is not
  loaded yet (status `Loading DS4 model …`) and waits its turn in the generation
  queue.
- A session loaded without a usable checkpoint (skipped, absent, or not
  compatible) evaluates the prompt again in full. The earlier prompts are
  rendered again with the recalled memory blocks they were sent with, taken
  from the session history. Sessions saved before ZenCODE recorded the blocks
  render them without.
- A save without a checkpoint removes an older `<name>.ds4kv`. Deleting a
  session deletes its checkpoint.
- The checkpoint carries a versioned JSON trailer (version 1) with the DS4
  metadata of each message, including the token ids of the turns the model
  generated. A trailer written before the token ids were added still loads: those
  turns are replayed from their text. A checkpoint saved while ZenCODE offered
  `/ds4 hints` may carry the hints notes of its context: they are rendered
  again, so the KV still matches, and the next prompt tells the model that
  hints are disabled.
- A checkpoint is not part of session snapshots or task checkpoints. It can be
  several GB, and it is included in backups of the support directory.

## Limits and non-goals

- One model per process. Models are not shared between processes, and the
  instance lock makes a second process fail with an explicit error.
- No batching of several requests in one engine.
- Not implemented: `--prefix-file`, `--raw-prompt`, importing the sessions of
  `~/.ds4/kvcache` from ds4-agent, and automatic KV saving.
- DS4 ends the `zen` process when it meets a malformed or unsupported GGUF.
- `cuda` and `rocm` are not yet verified on a real GPU.

## Troubleshooting

| Message or observation | Meaning | Action |
| --- | --- | --- |
| `libzencode-ds4 is not built for the <backend> backend` | No library for this backend and checkout | Run the DS4 setup and accept the build, or run the script |
| `ZenCODE did not load the DS4 engine <path>: …` | macOS: the engine is not signed with the certificate of this `zen`, or was changed after it was signed | Run `zen --setup`, open **DS4 local runtime**, then sign the engine from **Manage DS4 models** > **Done**, or rebuild it |
| `ZenCODE did not load the DS4 engine: it cannot establish how this zen is signed` | This `zen` is signed in a way it cannot check, for example with an Apple certificate | Use a `zen` installed by `Scripts/install.sh`, or an ad hoc build |
| `The DS4 engine <path> was not signed like this zen, …` | The signature was refused, not answered, or failed | Run `zen --setup` again and sign or rebuild the engine in a terminal of your Mac session |
| `DS4 engine build skipped` | The build was declined during setup | Run the DS4 setup again |
| ABI mismatch or missing symbol in the engine library | The library is stale or was built from other sources | Rebuild it with the command shown in the message |
| `libzencode-ds4 at <path> was built from other sources, another DS4 root or another architecture` | The library does not match this checkout or architecture | Build it again for this checkout |
| `DS4 instance lock is held` | Another DS4 process is using the model | Stop the other process and retry |
| `DS4 model has no vision encoder configured; images were ignored` | Images were sent to a model without `visionRelativePath`; each one was replaced by a text notice for the model | Select a vision projector in setup, or remove the images |
