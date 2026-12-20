# Memory Ownership and Persistence

This guide is part of the compatibility contract in
[architecture.md](architecture.md): the rules below are authoritative for
durable memory storage, retrieval, embedding, recall, and persisted formats.

Project memory is owned by the internal `MemoryEngine` actor at
`Sources/ZenCODERuntime/Memory/Engine`; the runtime's public `Memory`
domain is a thin async facade over it (`MemoryService` →
`MemoryGraphStore` → `MemoryEngine` actor), re-exported by `ZenCODECore`.
The authoritative store is the
per-workspace graph file at
`<supportDirectory>/memory/<project key>/memory.graph.json`, where
`<project key>` is `<stem>-<first 24 hex of SHA256(name)>` for the project
name — the trimmed, NFC-normalized name of the workspace folder, compared
case-sensitively (`ProjectStorageKey`) — and `<supportDirectory>` honours
`ZENCODE_SUPPORT_DIRECTORY` (default `~/.zencode`). The graph therefore follows
a moved workspace folder, and two folders with the same name share one graph.
The graph is two files in that directory: `memory.graph.json`, written
atomically as sorted-key pretty-printed JSON, and, from graph version 4,
`memory.graph.json.vectors`, a binary file with the entries' embedding vectors
(see the vectors file below). Both are owner-only (0600 in a
0700 directory), sit next to the stable `memory.graph.json.lock` used for
`flock`, and are deliberately kept out of the workspace working tree because
the vectors are derived from the entries' content. A process-wide `MemoryGraphStoreRegistry`
caches one open store per graph URL so parallel tool executions share a single
engine instance.

Every session, whatever the role of its profile and also without a profile,
uses the workspace graph of its working directory
(`MemoryGraphTarget.workspace(URL)`), for its `memory.*` tools and its automatic
`<project-memory>` recall, and a delegated sub-agent uses the one of its own
working directory. The one exception is the **Assistant**, the system profile
of the `generic` role (ID `generic`, see
[agents.md](agents.md#assistant)): it has one memory in every folder, inside or
outside a project, the **global graph** (`MemoryGraphTarget.global`) at
`<supportDirectory>/memory/global/memory.graph.json` (default
`~/.zencode/memory/global/memory.graph.json`), with the same format, version,
and registry as the workspace graphs. Its `memory.*` tools, its recall, and
`/memory` address that graph and never the one of the folder it works in; a
custom `generic` profile keeps the workspace graph like any other. The choice
is `MemoryGraphTarget.forSession(profileID:role:workingDirectory:)`. The
`global` directory name cannot collide with a project key, which always
contains a `-`. It is the directory the retired `organizer` role used: an
existing one is read again, and the Assistant sees the entries it holds without
an author, while those the Organizer wrote keep their author (see
[Ownership](#ownership)). The global graph has no automatic learning, which
draws on the evidence of a working directory: only the `memory.*` tools write
it.

**No `project` argument.** None of the seven `memory.*` tools accepts a
`project` argument, for any role: each one refuses it before anything is read
or written, so no graph is opened or created, with
`<tool> does not accept project: reading another project's memory was removed.
Omit project to use the memory of your working directory.` (`<tool>` is the
tool called, for example `memory.search`). An absent or `null` `project` is how a
client spells an optional it leaves out, so it is accepted. The memory of a
project is read by a session, or a sub-agent, that works in that project's
folder.

Opening loads only the graph files — the JSON and, for a version 4 graph, its
vectors file — or starts with an empty graph if no JSON file exists. `open`
never persists: a cold `memory.search` / `memory.read`
neither creates the graph files nor requires a writable support directory.
The first mutation atomically persists the graph. An existing `MEMORY.md`,
whether valid, malformed or unreadable, is completely ignored: it is not
read, parsed, imported, embedded, rewritten or deleted. Its contents cannot
influence memory reads, searches or automatic recall. Previously persisted
JSON graph entries remain available; JSON version compatibility is unchanged.
The file-specific template, filename constant and document errors are removed.

The persistence layer keeps the last decoded graph together with the identity
of the files it was read from — the JSON and, when it exists, the vectors
file: device, inode, size, and modification time in
nanoseconds, read through `FileManager.attributesOfItem` (naming `struct stat`
is not portable under `MemberImportVisibility` on Linux). `load()`,
`reloadReadOnly()`, and the reload inside `transaction` (under `flock`) decode
again only when either identity has changed; a missing JSON clears the cache and
yields an empty graph. An unlocked read takes both identities again after the
bytes were read and keeps the result only when neither file changed in between,
so a concurrent publish can never pair one save's identities with another
save's bytes; otherwise it reads again, up to three times, and then returns its
last decode uncached, which the fingerprints keep safe (a mixed pair can only
lack vectors, see the vectors file below). After a successful
publish the cache is re-primed with the identities of the staging files
(preserved by `rename`) and the graph decoded from the bytes just written, so
the next read, typically the recall of the following turn, pays no decode. The
persistence also keeps the exact bytes of the vectors file it last read or
wrote, with that file's identity: a save rewrites the vectors file only when the
bytes it would write differ or the file on disk is no longer the one recorded,
so a save that changes no vector — an access count, a link, the text of an entry
without a vector — republishes the JSON alone. The cache does not change
semantics: a read returns exactly what decoding the current files would
return, and cross-process freshness holds because every ZenCODE writer publishes
via `rename`, which always creates a new inode.

The persistence actor runs on its own serial executor
(`MemoryPersistenceSerialExecutor`, a private serial dispatch queue per
instance), not on Swift's cooperative pool. Its isolated methods block their
thread: `flock(LOCK_EX)` waits for as long as another process holds the graph
lock, possibly for a whole long transaction, and the reads and writes are
synchronous. On the dedicated queue that thread is a dispatch thread, so lock
waiters never park the cooperative pool's fixed set of workers and unrelated
tasks keep running. The semantics are those of a default actor: jobs run one at
a time and in order, no suspension point is added, and cancellation and
task-locals behave as before. The registry keeps one persistence per graph URL,
so a process has one queue per open graph; a queue owns no thread, and GCD
lends one from its shared pool only while a job runs.

Every mutation — `write`, `update`, `archive`, `delete` — runs through the
engine's transaction primitive
(`MemoryEngine.transaction(_:)`), which commits after save: the body mutates a
private draft of the graph, the draft is persisted first, and it becomes the
live graph only when the save succeeded. A throwing body or a failed save
therefore changes nothing — the in-memory graph stays exactly as it was instead
of silently diverging from disk — and a body that left the graph unchanged never
touches disk. The transaction also serializes read-modify-write sequences that
would otherwise interleave across actor suspension points, and it re-checks
`Task.checkCancellation()` after the write lock is acquired and before the
body/save: a task cancelled while parked at the lock neither commits nor
strands the lock. The graph JSON carries `graph_version` (currently 4); a file
written by a newer engine is rejected on load and left byte-identical, while
older files decode through optional fields with contract defaults (`scope` →
`.project`, `active` → `true`, …). A file with no `graph_version` key at all is
the legacy v1 format (`MemoryGraph.legacyGraphVersion`): it is decoded with the
same contract defaults and normalized to the current version in memory. Loading
never rewrites the files — the on-disk graph stays byte-identical until an
explicit save (a mutation) writes the current version.

Graph version 3 stored each `embedding` as a base64 string of the little-endian
IEEE-754 binary32 components instead of a JSON number array, a lossless
encoding that preserves the bit pattern of every component. The decoder still
accepts both forms, so v1, v2 and v3 files load unchanged; they are normalized to
the current version in memory and rewritten only by the first save (an explicit
mutation or a recall-maintenance checkpoint), never by loading. Builds before
version 3 reject a v3 file with `unsupportedGraphVersion(3)` and leave it
byte-identical, while malformed base64 or a payload that is not a multiple of
four bytes fails decoding as corrupt data. That format existed because
4096-dimensional vectors made the pretty-printed JSON of a 239-entry graph about
21 MB, costing roughly 175 ms to decode and 280 ms to encode on every save;
base64 reduced the file to about 6 MB.

**The vectors file.** Graph version 4 takes the vectors out of the JSON.
Entries keep `embedding_model` but no longer have an `embedding` key: their
vectors are in `memory.graph.json.vectors` (`MemoryVectorFile`), one binary
file next to the JSON, rewritten as a whole through an owner-only staging file
and `rename` like the JSON, and only when the bytes it would hold change. Why:
with base64 vectors the JSON of the ZenCODE graph (289 entries, 280 vectors of
4096 dimensions) had grown to 8.7 MB, and the whole file was rewritten by every
mutation and by every recall-maintenance checkpoint (every 4 recalls by
default), that is many times a day for vectors that almost never change. Saved
as version 4, the same graph is a 2.5 MB JSON plus a 2.3 MB vectors file, and
only a change of a vector rewrites the latter. The components are IEEE-754
binary16, which halves the vectors again; the choice was measured: on that
graph re-embedded with `qwen/qwen3-embedding-4b` (240 active entries, 2560
dimensions) the A/B harness (`ZENCODE_AB_COMPARE_FLOAT16=1`, same vectors and
same query embeddings in one run) gave identical aggregates for binary32 and
binary16 vectors, with no top-5 change in any of its 140 per-query rows and a
largest component error of 3.1e-5. The component type is in the header, so a
binary32 file stays readable. The harness copies the graph named by
`ZENCODE_AB_GRAPH_PATH` together with its `memory.graph.json.vectors`, so a
version 4 graph is measured with its vectors.

Every integer is little-endian on every platform, and the bytes are a function
of the graph alone (records sorted by the UTF-8 bytes of the id):

```
header   magic "ZMVF" (4 bytes) · format version UInt16 = 1
         component type UInt16 (1 = binary16, 2 = binary32) · record count UInt32
record   id length UInt16 · id (UTF-8) · fingerprint UInt64
         content length UInt32 (UTF-8 bytes) · dimension UInt32
         components (dimension × 2 or × 4 bytes)
```

Every entry with a vector has a record, archived ones included; a graph without
vectors has a file with no records. The fingerprint is the 64-bit FNV-1a hash of
the UTF-8 bytes of the entry's `embedding_model` (`unspecified` when absent),
one 0x00 byte and the UTF-8 bytes of its `content`. On load a record's vector is
given to an entry only when the JSON just decoded has an entry with that id, the
same content length and the same fingerprint; any other record is ignored. The
fingerprint detects accidental mismatches, not tampering: the files are
owner-only, and it is not a cryptographic hash (the graph, BM25 path and
persistence stay dependency-free). A save writes the vectors file first and the
JSON second, both under the graph's `flock`. Whatever pair of files a reader
meets — a crash between the two writes, an unlocked read during a publish, a
backup copied without its vectors file — an entry can at most come back without
a vector (for an entry whose text or model changed in between), never with the
vector of another text or model; **Data management › Rebuild memory
embeddings** gives those entries a vector again. An inline `embedding` in a
version 4 JSON is ignored.

A missing, unreadable, truncated or corrupt vectors file, or one with an unknown
format version or component type, is not an error: the file is checked as a
whole (every length against the bytes left, no trailing bytes, no duplicate id,
valid UTF-8) and, if it fails, the graph loads without vectors, so recall uses
BM25 for every entry until the next save rewrites the file and a re-embedding
fills it. Loading still writes nothing. A corrupt JSON remains an error, as
before.

In memory every vector is held at the stored precision: assigning one — from
the embedding provider, from an inline v1–v3 vector or from the vectors file —
rounds each component to the nearest binary16 value (ties to even, subnormals
and signed zeros kept, beyond ±65504 to an infinity; embedding components are
far smaller). The conversion is written by hand (`HalfPrecision`), because
Swift's `Float16` does not exist on macOS x86_64 and the bytes must be the same
on every platform. Therefore the graph an engine adopts after a save, and the one
the cache is re-primed with, are exactly what decoding the files just published
returns; a v3 graph loads with the values its first save writes; and writing
back the binary32 vector a provider returned is not a change, so it never
republishes anything. Earlier builds reject a version 4 graph with
`unsupportedGraphVersion(4)` and leave both files untouched; there is no
export back to version 3. A version 3 JSON next to a vectors file (for instance
an old copy put back by hand) uses its inline vectors and ignores the file.

`ZenCODERuntime` exposes its own public DTOs (`MemoryEntry`, `MemoryScope`,
`MemoryCategory`) declared under `Models` and re-exported by `ZenCODECore`;
the internal `MemoryEngine` implementation stays behind the facade (internal
aliases bridge the two).
The facade API is async: `MemoryService`'s methods (`entry`, `readEntries`,
`searchEntries`, `writeEntry`, `updateEntry`, `setArchived`, `deleteEntry`) are
`async throws` and take a `target:` (`MemoryGraphTarget`), which addresses a
workspace graph (`.workspace(url)`) or the Assistant's global graph
(`.global`).
A nil target fails with `scopeUnavailable` for reads and mutations alike. The tool entry point is
`MemoryTool.executeAsync(_:context:memoryService:)`, whose `MemoryToolContext`
names the graph with `graphTarget:`. The synchronous surface deprecated since
1.1.x — the `scope:` / `workingDirectory:` wrappers that blocked the calling
thread, the synchronous `MemoryTool.execute` and
`MemoryEntry.normalizedContent(_:)` — no longer exists: callers use the async
methods with `try await` and `MemoryContent.normalized(_:)`. Retrieval
is BM25-first: `MemoryEngine.recallDetailed` always runs lexical retrieval through the
pluggable `MemoryIndex` protocol (default `BM25MemoryIndex`; the engine ranks
all the queries of one retrieval through the batch `search(queries:…)`
requirement, whose default implementation searches query by query, so the BM25
index builds its corpus once per retrieval and the evidence gate below reads
the same corpus) and uses those hits
as seeds; a breadth-first relation cascade with depth decay (`maxDepth`, off by
default: see below) can expand them, and a per-retrieval confidence boost of the
selected entries follows. Lexical tokens come
from `MemoryTokenizer`, applied identically to stored text and queries at
retrieval time (nothing derived from it is persisted): words are cut on
non-alphanumerics and on camel-case humps — `AgentCoreSessionRunner` yields
the whole lower-cased identifier and `agent`, `core`, `session`, `runner`, so
both an exact identifier and a prose query reach it — and every token goes
through a light English/Italian suffix stemmer (`tests`/`testing` → `test`,
`validated`/`validation`/`validazione`/`validata` → `valid`,
`memory`/`memories`/`memoria` → `memori`, `stabilize`/`stabilizzati` →
`stabiliz`), so the bilingual journal meets on shared roots where suffixes
allow it; digit-bearing tokens are never altered. It is a heuristic, not a
dictionary, and it does not translate: cross-language matches beyond shared
roots are the semantic path's job. The tokenization of an entry — the term
frequencies and token count of its searchable text, and of its content for the
entity ranking — is kept in process between retrievals by
`MemoryTokenizationCache`, keyed by the exact UTF-8 bytes of the text: an entry
unchanged since an earlier retrieval is not tokenized again (by the other
branch of the recall race, by the next turn, by `memory.search`), while an
edited one is, because its text is another key, and a deleted one is simply
never looked up. Two retrievals that build the same corpus at once (the full
recall and its lexical fallback, below) tokenize each entry once: the first
tokenizes the missing texts in one unstructured task and the second awaits that
task instead of tokenizing them again, so no thread blocks, and cancelling the
losing branch of the race does not cancel the work the other one awaits; the
synchronous lexical passes — the archived ranking of `memory.search`, the
similar-entry check of `memory.write`, the ranking by entity
(`metadataRanking`, which tokenizes the contents) and the evidence of the gate
under a custom `MemoryIndex` — read and fill the same cache without waiting for
work in flight. The cache is bounded — by default 32 768 texts (two per entry,
so a graph of about 16 000 entries stays whole; a smaller count would evict the
oldest texts before the next retrieval looks them up again) and about 32 MiB of
estimated size, the real memory limit — and once an insertion passes either
limit the least recently used texts are evicted down to a low-water mark of 90%
of both limits, so that the ordering by recency, done under the lock, does not
repeat at every insertion of a full cache. Nothing of it is written anywhere:
the graph files, their format and
`graph_version` are unchanged, and rankings, scores, evidence and selection are
exactly those of a fresh tokenization. Every score carries an
age discount (`MemoryAgePolicy`, `EngineMemoryEntry.effectiveConfidence`):
age is measured from the last content change (`max(createdAt, updatedAt)` —
a write, an update or an archive toggle; retrieval maintenance never touches
`updatedAt`), halves after 120 days for facts, entities and custom categories
(90 for preferences, 365 for corrections) and never falls below a floor of
0.2, so between two old entries relevance decides rather than a near-zero
factor; a logarithmic access boost lifts frequently selected entries and the
stored `confidence` scales the whole. The discount is applied to each ranking
*before* fusion — each stage over-fetches and re-sorts by
relevance × freshness, so a slightly older but better match keeps its rank,
whereas applying it after fusion would act on near-flat rank scores and sort
by age alone — and, when the cascade is turned on, only to the graph
neighbours that inherited a seed's decayed score, so every entry is weighted
exactly once.
`memory.search` is strictly read-only: the
store's `search` runs the engine's `searchReadOnlyDetailed` path over a fresh
read-only snapshot of the graph, which shares the same
analyze → retrieve → select pipeline as recall but performs no transactional
maintenance — it never mutates `retrievalCount`/`confidence`/links and cannot
fail on a save error — while automatic recall (`context(for:)`) keeps its
maintenance-bearing path unchanged. The two differ in what they return: an
explicit search widens every retrieval stage (lexical, semantic and cascade
caps) to the requested `limit` (1–50, default 8) and returns the ranked
candidates — the direct hits, plus the graph neighbours only when the cascade
is turned on, which it is not by default — up
to that limit, whereas recall injects only the selector's thresholded subset
(see `ScoreThresholdMemorySelector` below), which guards what enters a turn
unasked. With `includeArchived`, archived entries are ranked with the same
BM25 over the archived subset (the active pipeline skips inactive nodes by
design) and up to half of the limit is reserved for them, so an explicitly
requested archived match stays reachable when active hits fill the page.
Automatic recall revalidates before it
commits: the maintenance transaction re-checks the retrieved candidates and
the selected set against the current graph draft, dropping any entry a
concurrent forget/archive/scope change made stale while the selector was
awaiting, and co-relevance linking only ever connects live endpoints (linking
a missing or inactive node is a no-op), so no dangling edges are persisted and
the returned result never contains eliminated entries. Without an embedder,
BM25 is the sole seed source. With an embedder, the semantic ranking is
**gated per prompt** and the rankings are merged by **max-normalised score
fusion** before the cascade; both rules were chosen by an A/B measurement of
the engine on a real 197-entry graph (14 Italian/English queries with
hand-judged relevance).
Sentence embeddings are anisotropic: the cosine of a prompt against unrelated
entries is not 0 but a prompt-specific baseline (about 0.35–0.45 with
`qwen3-embedding-8b`) with a narrow spread, so the absolute floor
(`similarityThreshold`, 0.4) never filtered anything and every prompt —
including one with no relevant memory — produced a full semantic list.
`MemorySearch.semantic` therefore keeps a hit only when its cosine exceeds the
median of the prompt's distribution by `semanticMinimumZScore` (2.5) robust
standard deviations (1.4826 × median absolute deviation, which a few genuine
matches cannot inflate the way the standard deviation is; it falls back to the
standard deviation when more than half of the values coincide), still above
the absolute floor; a flat distribution yields no semantic seed. The gate
applies only with at least `MemorySearch.minimumGateSampleSize` (8) eligible
vectors, because with fewer a single outlier cannot reach the required z; small
graphs keep the absolute floor alone. Fusion then divides every ranking's
scores by that ranking's top score and sums the normalised values
(`MemorySearch.normalizedScoreFusion`, CombSUM): a hit that dominates one list
keeps a score no mid-ranked entry of two lists can reach, while an entry near
the top of both still outranks the top of either. Reciprocal-rank fusion
(`MemoryRankFusion.reciprocalRank`, k = 60) remains selectable as the measured
reference: its contributions are nearly flat, so any entry present in both
lists outranked an exact lexical hit whenever the semantic list was long and
noisy. Measured on that graph (automatic-recall configuration, ranked
candidates): BM25 alone MRR 0.74, recall@5 0.51, 3 queries with no relevant
entry in the top-5; the previous RRF + absolute-threshold pipeline 0.86 / 0.65 /
2 and one exact lexical top-1 displaced; the current defaults 1.00 / 0.74 / 0
with none displaced. Centering the vectors on the corpus centroid was also
measured and rejected (it lowered the pure-cosine rank of the relevant entries).

The graph expansion is **off by default**: `MemoryEngineConfiguration.maxDepth`
is 0, so retrieval returns the lexical and semantic hits and no entry that is
reachable only through a `relates_to` edge, a shared tag or a cluster. It was
measured on 2026-11-22 on a copy of the real graph (353 active entries,
`qwen3-embedding-8b` vectors, the 14 judged queries plus 10 conversational
prompts, hybrid mode, all variants in the same run):

| Hybrid retrieval | MRR | recall@5 | queries with a relevant selected entry | precision of the selected | selected per query | graph-only selected (relevant) |
| --- | --- | --- | --- | --- | --- | --- |
| `maxDepth` 2 (previous default) | 0.55 | 0.46 | 12/14 | 0.16 | 8.0 | 41 (0) |
| `maxDepth` 0 (default) | 0.57 | 0.48 | 12/14 | 0.25 | 5.4 | 0 |

With lexical retrieval alone MRR (0.44) and recall@5 (0.35) were identical in
every variant, and the expansion reached a single relevant entry that no query
hit found. So the
injected block is smaller and more precise with no measurable loss of recall.
On the conversational prompts ("ok", "procedi", …) hybrid retrieval went from
8.0 to 7.1 selected entries: the noise that remains comes from semantic seeds,
not from the graph. Nothing is removed from the graph: tags, `relates_to` edges
and the co-relevance links (`strengthenCoRelevantLinks`) are still persisted and
maintained, the file formats are unchanged, and `cascadeRaisesSeeds` and
`maxGraphOnlySelections` stay in the configuration as references that are inert
at depth 0. `MemoryGraph.cascadeRetrieve` keeps its own default depth of 2, so
the expansion comes back with `maxDepth: 2`.

Embeddings are opt-in and off by default. With no provider configured, entries
carry no vector and retrieval is pure BM25 (the graph expansion is off by
default, see above). A provider is either a remote OpenAI-compatible endpoint
or a model that runs on this machine ([Local embeddings](#local-embeddings)).
The persisted settings manifest (`AgentMemoryEmbeddingSettingsManifest`,
`settings.json` `memoryEmbedding`) stores a normalized absolute HTTP(S)
endpoint — plus, optionally, an OpenAI-compatible `model` identifier and a
non-secret `providerID` reference to a configured provider whose API key the
resolver reuses at runtime — or, instead of an endpoint, the `local` model of
the local catalog. Since settings v15 `providerID` is the provider's
stable key (`openrouter`), no longer a UUID; the v15 migration rewrites a
UUID reference to the key, or drops it when it names no configured provider.
Legacy v11 endpoint-only values decode unchanged
(`model`/`providerID` nil) and re-encode byte-identically. Setup configures it
interactively ("Memory embeddings": "Use BM25 only", "Use local embeddings",
"Use OpenRouter embeddings" when OpenRouter is a configured provider, "Add
embedding endpoint" or "Change embedding endpoint", and "Remove embedding
configuration" once something is configured; detail line "BM25 only", the stored
endpoint with the model appended when present, or `llama.cpp on this machine ·
<model>` for a local model). When at least one configured provider is OpenRouter, setup proposes an
OpenRouter choice immediately, precompiled to the canonical endpoint
`https://openrouter.ai/api/v1/embeddings` and the referenced provider's key;
without an OpenRouter provider no such proposal appears. Choosing it opens an
"OpenRouter embedding model" submenu listing the models of the public
OpenRouter catalog `GET https://openrouter.ai/api/v1/embeddings/models`
(requested without any API key, bounded by a 15-second timeout), each with its
name, price per million input tokens, and input-token limit. When the catalog
cannot be loaded or is empty, setup says so and shows a built-in snapshot of
that catalog instead. The submenu preselects the currently configured model
when the existing endpoint is OpenRouter and the model is listed, otherwise
`qwen/qwen3-embedding-4b`; a model already saved, such as the earlier default
`qwen/qwen3-embedding-8b`, stays valid. This catalog request is the only network work setup
performs for the remote options of embeddings (the local choice downloads its
files, see [Local embeddings](#local-embeddings)). The manual add/change-endpoint path stays endpoint-only by
design: it never carries over the preset's model/provider reference, so an
edited endpoint cannot silently reuse the provider's key. For that manual
endpoint, setup validates the URL format entirely locally: it never
probes the endpoint, never enumerates models, and never asks for credentials.
When an endpoint is configured, setup shows a note stating that the full text of
every prompt (operator and sub-agent turns, for automatic recall) and of every
memory entry written or updated is sent to that endpoint; without an endpoint,
retrieval stays local (BM25). With local embeddings the text is embedded by
llama.cpp on this machine and never leaves it, and setup says so.
When "save and exit" stores an embedding configuration that differs from the
one setup started with and resolves to a provider, setup then offers to
re-embed every memory graph; see [Memory re-embedding](#memory-re-embedding).
The embedding request never duplicates the provider's API key: when
`providerID` is set the resolver reads
`remoteAPIKeysByProviderID[providerID]` (the API-key map is keyed by provider
key) at runtime only
if the reference resolves to a configured OpenRouter provider **and** the
embedding endpoint is itself an OpenRouter endpoint; any mismatch (custom or
legacy endpoint-only setups, a stale `providerID`, an endpoint on a different
host) sends the request without Authorization, so a manipulated `settings.json`
can never forward an OpenRouter key to an arbitrary host. For compatibility,
the legacy environment variable
`ZENCODE_MEMORY_EMBEDDING_ENDPOINT` is still honoured as a fallback when the
manifest field is absent (i.e. a legacy v10 install that never went through
setup); an explicitly disabled manifest suppresses it. `MemoryEmbedding.provider(...)`
resolves task-local override first, then manifest endpoint, local or disabled, then
environment only when the manifest field is absent, then BM25. A local value
never falls back to the environment. The endpoint
identifies the embedding model itself: `OpenAICompatibleEmbeddingProvider` derives a stable
endpoint-hash `modelID` when none is supplied and deliberately omits `model`
from the request body, so an endpoint-only server chooses; a stored `model` is
sent in the request body instead. Entries record their `embeddingModel`, so a provider change degrades to
lexical retrieval instead of returning wrong matches. Provider resolution sits
behind a task-local seam (`MemoryEmbedding.withProvider(_:operation:)`). Under
a test harness the real process environment is never consulted: resolution
returns no provider — and makes no network call — unless a test explicitly
binds one through the seam, so memory tests stay hermetic even when the
developer's shell exports `ZENCODE_MEMORY_EMBEDDING_ENDPOINT`.

Automatic recall is on by default and adds no second LLM call. Before every
turn — operator and delegated sub-agent alike — `MemoryTurnCoordinator`
resolves the session's graph (the workspace graph of its working directory, or
the global graph for the Assistant)
and runs the store's `context(for:scope:)`
inline: offline BM25 seeds (no graph expansion by default), the evidence gate
(below) and selection through
`ScoreThresholdMemorySelector`. Without an embedding provider, retrieval is local BM25
and costs no extra round trip; with an endpoint, a bounded HTTP call to the
embedding service adds semantic similarity and fusion, and with a local model
the same call goes to the server on this machine. The request is sent
while the engine ranks the graph locally, so the provider's latency overlaps
the lexical pass instead of following it. Neither adds a second
LLM call — what reaches the wire is the formatted block, which
does add input tokens to the outgoing request and is therefore bounded by a
character budget (`ZENCODE_MEMORY_RECALL_MAX_CHARACTERS`, default 4 000
characters, clamped to [200, 32 000]; ZenCODE counts roughly four characters
per token, so the default is about 1k tokens of recalled memory). The local part
of the pipeline, including the one-time JSON graph open on a cold workspace,
is bounded by `ZENCODE_MEMORY_RECALL_TIMEOUT_MS` (default 150 ms, clamped to
[10, 5000]). When an embedding provider (an endpoint or a local model) is
configured, the total budget of the
recall, including the HTTP request to the embedding service, is governed by
`ZENCODE_MEMORY_RECALL_SEMANTIC_TIMEOUT_MS` (default 6 000 ms, clamped to
[10, 10 000]) instead. Resolution: an explicit
semantic value wins; otherwise, if `ZENCODE_MEMORY_RECALL_TIMEOUT_MS` is set and
parseable, it also governs the semantic path, so one variable limits every
recall; otherwise the 6 000 ms default applies. Unparseable values count as
unset. At steady state the graph read is served from the reload cache, so an
unchanged file is not decoded again. When an embedding provider is configured,
`MemoryTurnCoordinator` prepares a maintenance-free local BM25 result alongside
the full semantic recall. The deadline task sleeps for the local bound; if the
store is already resolved and has an embedder at that point, it keeps waiting
up to the semantic bound before the prepared lexical block is injected. A
semantic result completed within that bound wins, and the losing request is
cancelled without being awaited. A store still opening at the local bound (cold
open) cannot extend the wait: the first turn on a cold workspace keeps the local
bound and may be served by the lexical fallback. Without an embedder nothing
changes. The extension exists because hosted endpoints such as OpenRouter answer
in a few hundred milliseconds, and a single 150 ms bound cancelled the semantic
request on nearly every turn, leaving recall silently lexical despite a
configured endpoint; the semantic default was then raised from 1 500 ms to
6 000 ms because, measured against OpenRouter on a real graph, the embedding
request takes 0.5–2 s at the median with tails of several seconds, so the
shorter bound still dropped a third to a half of the recalls onto the lexical
fallback. If the graph cannot
open or the local fallback itself is not ready at the deadline, recall resolves
to no block, which makes the outgoing request byte-identical to one sent with
memory switched off. A session is auto-disabled after three consecutive
unusable attempts; a delivered lexical fallback counts as a success, any other
success resets the counter, and closing or resetting a session discards its
state. Both degradations are visible rather than silent: a pause emits one
warning line per pause event, and a lexical fallback injected because the
semantic request missed its bound emits one warning line per session (every
occurrence is also logged at debug level), on the same channels as the
embedding-failure diagnostics — an installed TUI sink or the preserved stderr
descriptor, plus the opt-in `ZenLogger` copy — so a broken graph or a
chronically slow endpoint cannot quietly turn recall off or lexical. The
request itself stays byte-identical. The memory-tool prompt tells the model
that a missing `<project-memory>` block means either nothing relevant was
found or recall was unavailable, and to call `memory.search` before concluding
that no prior context exists.

**When recall runs within a turn.** On an operator turn
(`AgentCoreSessionRunner.sendPrompt`) the recall depends only on the session,
its graph, the prompt and the profile, so it starts as soon as the turn holds
its session lease, in a task of its own, and runs while the backend and the
session are prepared (backend creation and updates, session creation, the
starting snapshot); the turn awaits it only where it needs the block, just
before the request. Measured, the recall alone takes 0.5–0.6 s with a remote
embedding endpoint and the preparation before it about 50–70 ms, so the
preparation no longer adds to the recall. The block and the request are
exactly those of a recall run at that point. A turn that fails or is
cancelled before it uses the block cancels the recall, and cancelling a turn
while it awaits the recall cancels it too, at once rather than at its bound:
the cancellation reaches the racers of the deadline race, so the engine, which
checks for cancellation under its write lock before recording maintenance,
records none for a block nobody receives. A cancelled recall resolves to no
block and is not an unusable attempt: it does not count toward the pause.

**When recall maintenance is written.** The maintenance a recall records
(boosts, co-relevance links) stays in memory and is written by a checkpoint
every 4 recalls (`recallMaintenanceCheckpointSize`) or by the durability
barrier `MemoryGraphStoreRegistry.flushAll()`, which closing a session, a
backend reset and the runner shutdown run. Each write rewrites the whole
`memory.graph.json` (about 50 ms for a 3.1 MB file: encode plus the re-decode
that re-primes the cache). Headless runs (`zen -p`, `-f`, `--jsonl`, scheduled
jobs) opt in explicitly when they create their session
(`AgentCoreSessionRunner.enableRecallMaintenanceFlushAfterRecall()`): as soon as
a turn's recall has completed, the runner starts the same flush as tracked
background work, while the model is awaited, and the shutdown waits for it;
the close and shutdown barriers then find nothing left to rewrite, so the
rewrite no longer sits between the response and the end of the run (in JSONL,
before the success record). A failed background flush is only logged: the
maintenance stays pending and the close and shutdown barriers write it, with
their errors, as before. The order of the JSONL records and the rule that the
teardown precedes every success record are unchanged. The TUI and the other
surfaces do not opt in: they keep the checkpoint every 4 recalls and the
flushes at close and shutdown.

**Evidence gate.** A prompt with no content of its own ("ok", "procedi", "mi
spieghi meglio?") used to get a block of entries that merely scored best among
weak matches. Before the selector sees the candidates, the engine now keeps only
the retrieval seeds that have evidence for the prompt
(`MemoryEngineConfiguration.recallMinimumLexicalEvidenceRatio`,
`recallMinimumSemanticSimilarity`, `recallLexicalSupportMinimumSimilarity`,
`recallSemanticThresholdModels`; on by default). An entry's *lexical evidence*
is the sum of the BM25 IDF of the distinct query terms it contains, over the
same corpus and with the same formula as the BM25 ranking (it is exposed as
`MemoryCandidateEvidence.lexical`, always as an absolute value). With the
semantic search run and a raw cosine to the first query embedding available for
the entry (it has a vector of the embedder's model) the entry is selectable if
`cos ≥ C || (lexical ≥ L && cos ≥ C2)`; otherwise — no embedder, endpoint
failure, `includeSemantic` off, an entry without a vector of the model — if
`lexical ≥ L`. The defaults are `L = 0.55 × idfMax(n)`, `C = 0.55` and
`C2 = 0.45`; `C2` keeps an entry that merely shares a lot of vocabulary from
being selected when it sits far from the prompt in the embedding space.

- *Why `L` is relative.* An absolute IDF depends on the size of the corpus: a
  term found in a single entry is worth `ln(1 + (n − 0.5) / 1.5)` = 5.46
  among 353 entries but at most 2.64 among 20, so a fixed threshold of 3 would
  empty the recall of every small project. The threshold is therefore
  `ratio × idfMax(n)`, with `idfMax(n)` the IDF of a term present in one
  single document of the BM25 corpus (the active entries of the retrieval
  scope, `n`); 0.55 is the measured 3 on the 353-entry graph (3.005). With no
  entry in the scope (`n = 0`) the lexical rule selects nothing. A `nil` ratio
  asks for any shared term.
- *Why `C` and `C2` are tied to a model.* Raw cosines are not comparable across
  embedding models (an unrelated-entry baseline of 0.35–0.45 for one model may
  be 0.7 for another), and both values were measured on
  `qwen/qwen3-embedding-8b` only. `recallSemanticThresholdModels` (default
  `["qwen/qwen3-embedding-8b"]`) lists the models they apply to, compared
  case-insensitively with the embedder's `modelID`; for any other model `C` and
  `C2` count as `nil`: a hit that passed the z-score semantic gate is semantic
  support and a lexically supported entry has no cosine floor. An empty set
  means *never*; to apply the thresholds to every model use an explicit
  `["*"]`. Setting `L`, `C` and `C2` all to `nil` (the cosine ones also count as
  `nil` for a model outside the set) turns the gate off.
- *What it changes.* It narrows the selection only: the candidates, the
  ranking, `memory.search` and the persisted formats are unchanged, and an entry
  reached only through the graph cascade (off by default) is never selectable.
  When nothing qualifies the selector is not asked and the turn receives no
  memory block, so a prompt like "ok" or "procedi" no longer pulls in entries at
  random; the blocks injected on earlier turns stay in the conversation
  context as they were. It is a floor on evidence, not a classifier of intent: a
  conversational prompt that shares a specific term with an entry, or sits close
  to it in the embedding space, still selects it.

Measured on a copy of the real graph (353 active entries,
`qwen/qwen3-embedding-8b` vectors, hybrid mode, every variant in the same run;
A = the 14 judged queries, B = 10 short prompts with a judged relevant entry,
C = 20 conversational prompts with no retrieval intent; the lexical threshold
was the absolute 3 that `0.55` reproduces on this graph):

| Selection | A: queries with a relevant selected | A: relevant selected | A: precision | A: selected per query | B: prompts with a relevant selected | C: selected per prompt | C: empty blocks | C: distinct entries |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| hybrid, gate off | 12/14 | 19 | 0.25 | 5.5 | 10/10 | 6.90 | 0/20 | 44 |
| hybrid, `L` 0.55 (3), `C` 0.55, `C2` 0.45 (default) | 12/14 | 20 | 0.29 | 4.93 | 10/10 | 1.05 | 7/20 | 7 |
| lexical only, gate off | 10/14 | — | — | — | 10/10 | 4.8 | — | — |
| lexical only, `L` 0.55 (3) | 10/14 | — | — | — | 10/10 | 2.6 | 8/20 | — |

The judged prompts keep every hit and gain one relevant entry, with fewer
entries selected per query, while the conversational prompts drop from 6.9 to
1.05 entries on average and seven of the twenty get no block at all.

Recall is deliberately not prefetched one turn ahead.
`MemoryGraphStoreRegistry` caches exactly one store — and so one engine — per
workspace graph URL, shared by every concurrent session, sub-agent, and tool
call in that workspace, so a result prefetched into the engine could reach a
session other than the one whose prompt it was retrieved for; inline
per-prompt retrieval keeps every recall bound to the prompt that asked for it.

The block travels out-of-band through
`MemoryTurnContext.currentTurnMemoryBlock`, a task-local bound around
`sendPrompt`. The embedding provider is the single fixed provider resolved from
setup for the workspace store; it is independent of the destination chat model
or provider. Operator turns and delegated agents using GLM, Claude, GPT, or any
other configured model query the same memory graph through that embedder, then
receive only the selected memory text. Switching the chat backend neither
re-embeds nor duplicates durable entries. When a prompt enters a session
(`sendPrompt` of each of the three concrete remote generation clients),
`RemoteGenerationClient.recordingTurnAddition(on:block:instruction:)` records
the text the turn adds — the block, then the turn instruction when a turn binds
one (the plan progress, when it changed), separated by a blank line — on that prompt's
user message under a private key, `RemoteGenerationClient.turnAdditionKey`
(`zencode_turn_addition`). At request assembly,
`RemoteGenerationClient.applyingCurrentTurnMemory(to:block:instruction:)`
merges every recorded addition into the outgoing copy of its own message and
removes the key from that copy — the single shared injection point for all
three concrete generation clients, so the wire formats cannot drift. Callers
apply it on every tool round against the fresh value of `session.messages`, so
each round's outgoing copy carries each addition exactly once, and a prompt is
resent on every later turn exactly as it was first sent: the request prefix
stays valid for the provider's prompt cache from one turn to the next. The last
user message still receives the current turn's block and instruction in its
outgoing copy only, unless that same text is already its recorded addition,
which is the case of the prompt of the running turn. The rule serves a single
case: when a mid-turn compaction removed the prompt of the running turn, every
round keeps carrying the block. The in-process DS4 path records the text on its
prompt as well, so the history is the same for every provider. It renders from
its own frozen content (`DS4MessageKeys.userContent`), which it freezes again
from the recorded text when the session is created from history.

The private key is the in-memory form of the text. In history it travels as
`AgentRuntimeMessage.turnAddition`, an optional field that holds the text the
turn of a prompt appended when the prompt was sent (the block, then the turn
instruction); `content` stays what the user typed, and the block never enters
the message content. `RemoteGenerationClient.agentRuntimeMessages(from:)` reads
the private key into that field, so session snapshots and conversation history
carry it, and `RemoteGenerationClient.remoteMessage(from:)` writes it back under
the private key when a session is created from history. The text therefore
survives every rebuild of the session from history — loading a saved session,
switching model or agent, changing the dynamic context, restoring a snapshot,
replacing the history after a `/plan` turn — and earlier prompts are resent
afterwards exactly as they first went out.

Saved sessions write the field inside the `history` messages of the `.session`
file. It is an optional addition: the saved-session version stays 5, a message
without an addition encodes no new key, so sessions without blocks produce the
same files as before, a file saved earlier decodes with the field `nil` and
resends earlier prompts without blocks, and an earlier build ignores the key and
loads the session without blocks. Saved sessions therefore contain the memory
text recalled for every turn, each up to the per-turn recall budget
(`ZENCODE_MEMORY_RECALL_MAX_CHARACTERS`, default 4 000 characters, about 1k
tokens), and so do the archives that include them. The blocks of earlier turns
also stay in the context of the session until compaction removes their
messages.

The text stays out of the displayed transcript (`transcriptHistory`), the
session's checkpoint tree, what the TUI, ACP and Telegram present, the system
prompt, and the session cache key. The private key never reaches a network
payload: the outgoing copy removes it and the chat-completions payload builder
drops it. Compaction estimates
(`AgentConversationCompactionSupport.estimatedTokenCount`) count the turn text
together with the content. One limit remains: restoring from an entry of the
checkpoint tree rebuilds the session from the transcript, so earlier prompts
are resent without the turn text. The in-process DS4 path renders from its own
frozen content (`DS4MessageKeys.userContent`), and when a DS4 session is
created from history its first round freezes again the content of every
earlier prompt that carries the recorded turn text and has no frozen content
yet, so earlier prompts render with the blocks they went out with. This holds
for every rebuild from history: a saved session loaded without a usable KV
checkpoint (skipped for images or for lack of live DS4 state, absent, or not
compatible with the engine), a model or agent switch, a dynamic-context change,
a snapshot restore, and a session started with another provider and continued
with DS4. With a usable checkpoint nothing changes: the trailer restores the
frozen content and the saved KV prefix is reused; a session loaded without one
starts from an empty KV and evaluates the prompt in full, so this concerns the
completeness of the context the model reads, not KV reuse. The alternative
channels were rejected on purpose: `systemPrompt` participates in the session
cache key, and `dynamicContext` is compared by
`matchesSessionIdentityIgnoringThinking`, so either would rotate the cache key
or force a `createSession` on every turn.

The block is an explicitly labelled container (`<project-memory>` …
`</project-memory>`) so the model reads it as background context, not as text
the user just typed. Inside it, `BulletMemoryContextFormatter` renders every
selected entry as one bullet whose first line carries the entry id
(`- [id: <UUID>] …`) — the same id `memory.update` and `memory.archive`
accept, so the model can act on what it was shown without a lookup first —
with the entry's remaining lines indented beneath it. Two properties are
enforced when the block is built: recalled content is escaped so no
`project-memory` tag inside an entry can close the container (both the
`<project-memory` and `</project-memory` spellings are rewritten to
`&lt;project-memory` / `&lt;/project-memory`, case-insensitively, leaving code
otherwise untouched), and the payload is truncated to the recall character
budget on entry boundaries, in ranking order: a bullet and its continuation
lines are one unit, so a journal entry is never cut between its `Summary`,
`State` and `Next`, and a notice reports how many entries were omitted. When
at least one whole entry fits, the notice also lists the omitted entries as
pointers, one line each, so the model can load one with `memory.get`:

```
[…] 3 more entries omitted. Load one with memory.get:
- [id: <UUID>] <title>
- [id: <UUID>] <title>
- [id: <UUID>] <title>
```

The id is the one of the `- [id: …]` prefix of the omitted bullet; a bullet
without a readable id gets no pointer and stays in the count only. The title is
the `Summary:` of the entry when it has one, otherwise its first line that is
not a `Timestamp:` or `Updated:` annotation (an entry with no such line is
listed by its id alone), on one line with the runs of whitespace reduced to one
space. Two limits bound the pointers: at most 8 are
listed, in ranking order, and a title is cut to 100 characters, a closing `…`
included. When more entries were omitted than pointers are listed, the count in
the notice stays the total and the notice says so
(`… Load one with memory.get (first 8 listed):`); when no pointer can be built,
the notice is the bare count. The pointers are built from the escaped text, so
they carry no `project-memory` delimiter, and they are constant overhead like the
notice: they never take room from the whole entries kept. When not even the
first entry fits, it is clipped rather than dropped, the notice says so, and no
pointer is listed. The fixed header, the tags, the notice and the pointers are
constant overhead on top of the budgeted payload.

On a workspace graph, a bullet whose entry cites repository paths that no
longer exist in the current checkout carries one more indented continuation
line, added before escaping and budgeting so it is kept or dropped with its
bullet and counts in the budget: ``Not found in the current checkout (verify
before relying on this entry): `a`, `b` (+2 more).`` (at most five paths are
named). The check, `MemoryCitedPaths`, is conservative on purpose: it looks
only at tokens that contain a `/`, after removing surrounding punctuation, a
line suffix (`:12`, `:12-20`, `:12:3`) or a `#fragment` (`#L12`) and a leading
`./`; it ignores URLs, globs, truncated paths (`…`, `...`), `..`, tokens that
start with `~` or `-`, and anything with a character other than letters,
digits and `_ - . / +` (so also `@`: `Docs/builder.md@v6.1.1` is a file at a
tag, not a file of the checkout). An absolute path counts only under the
workspace root. A relative one counts only when its first component is the
exact name, capitals included, of an entry listed from the root (`Sources`,
`Docs`, …) — a case-insensitive file system would otherwise let `tests/29` find
`Tests` — and, when the token has more than one component, that entry is a
directory (`Package.swift/Package.resolved` is two files joined by a slash).
That keeps prose such as `feat/x` or `IT/EN` from being reported. A missing
path whose last component has no extension is also ignored when its parent
directory (if it exists) or the root holds an entry with that name before the
extension: `Docs/architecture` in “Docs/architecture aggiornati” is prose about
`Docs/architecture.md`. The Assistant's global graph, tied to no checkout, is
never annotated. Neither ranking nor the persisted graph changes.

A second note covers an entry that still describes its work as not committed
after the work was committed. The commits are the operator's and happen
outside the turn, so an entry saved while the work was pending keeps saying so,
and archiving it would lose the decisions it also holds. `MemoryWorkState`
recognizes the state only from explicit markers, without regard to case:
`non committat…` (any ending), `non ancora committat…`, `non è committat…`,
`non è ancora committat…`, `non sono committat…`, `not committed`, `not yet
committed` and `uncommitted`; “working tree”, “in corso” and “WIP” are not
markers. An entry with a marker that cites existing paths (read as
`MemoryCitedPaths` reads them, at most 20 handed to Git) is checked against
Git, read-only and in the workspace root, every command with
`--no-optional-locks` and a limit of 3 seconds: the root must be in a work
tree, `git status --porcelain --untracked-files=all` on those paths must print
nothing (a pending change means the work may really be uncommitted), and `git
log` of `HEAD` on them must hold a commit whose committer date is strictly after
the last change of the entry. The note names the oldest such commit, with its
abbreviated hash and its date: ``Described as uncommitted, but its cited paths
have no pending changes and were committed after this entry (first:
`bc854785f`, 2026-10-28): its State and Next may be outdated; verify before
relying on them.`` It is one more continuation line, after the missing-paths
note when the bullet has both, added before escaping and budgeting like that
one. The last change of a recalled bullet is its `Updated:` line, else its
`Timestamp:` (`YYYY-MM-DD HH:mm <zone>`, read by the journal's own parser; an
`Updated:` that cannot be read is not replaced by the older `Timestamp:`),
and a bullet with no readable date is not annotated; in the tools it is
`max(createdAt, updatedAt)` of the entry. Git is started only for the bullets
that have a marker and a cited path that exists, one after the other, and all
the checks of one recall share a budget of 1.5 seconds (3 seconds for one
`memory.read`, `memory.search` or `memory.get`): past it, the bullets left are
returned as they were. Any error, timeout or missing `git` means no note, and
nothing reaches the turn as a failure. The global graph is never annotated. The
instructions of the memory section of the system prompt also say not to record
whether changes are committed in `State` or `Next`: Git shows it, and the
operator may commit outside the session.

The main model owns durable memory explicitly through the seven `memory.*`
tools — read-only `memory.read`, `memory.search`, `memory.get`; mutating
`memory.write`, `memory.update`, `memory.archive`, `memory.restore` — guided by
the memory section of the system prompt
(`MemoryService.toolUsagePromptSection(readOnly:)`: search before writing, update
instead of duplicating, decide at the end of a turn whether to create, update or
archive, prefer fresh evidence over memory, do not record whether changes are
committed) and by the tool descriptions, which
carry each tool's own contract (`memory.update` keeps the id, the creation date
and `Timestamp`; `memory.archive` is for stale entries and `memory.restore`
reverses it). `memory.read` pages the journal newest-first (`offset`, `limit`,
`hasMore`) and both reads and searches accept a `MemoryEntryFilter` (`tags`,
all required and case-insensitive; `category`). `memory.get` returns one entry
by id, archived or not; `memory.restore` reactivates an archived entry and,
with an embedding provider, gives it a vector when it has none from that model
(see [Memory re-embedding](#memory-re-embedding)). On a workspace graph,
`memory.read`, `memory.search` and `memory.get` with `detail` `full` (the
default) add the same stale-path note as a line after the entry's content and
before its `ID:` line and, right after that note, the Git-state note when the
entry has one; `detail: index`, the structured `rawResult` and the results of
the mutating tools are unchanged. Only those three tools wait for Git, and only
for the entries that carry a marker.
`memory.write` never blocks on similarity: after creating an entry it reports
up to three active entries whose words cover much of the new content —
scored with the engine's BM25 using the new content as the query, relative to
the entry's own score, reported at 0.5 or above — so the model can consolidate
with `memory.update` and archive the other note; exact duplicates are still
deduplicated. The lexical check does not see the chains of one fact — release
8.0.3 then 8.1.0, the phases of a plan that was then completed — whose entries
share few words. When the new entry has a vector of `Qwen3-Embedding` (the
model id contains `qwen3-embedding`, case-insensitive: the local
`Qwen/Qwen3-Embedding-4B-GGUF@…/Qwen3-Embedding-4B-Q4_K_M.gguf` and the remote
`qwen/qwen3-embedding-4b` or `-8b`), the write also compares it, with
`MemorySearch.cosineSimilarity`, with the vector of every other active entry of
the writer's own (see [Ownership](#ownership)) that has one from exactly the
same model and the same number of dimensions, and adds the entries with a
cosine of at least 0.85 that the lexical check did not report, at most three,
by decreasing cosine (ties by id) and after the lexical ones. A lexical entry
that also reaches 0.85 keeps its place and carries the cosine too. The
threshold was measured on the real graph of this project with
`Qwen3-Embedding-4B` (Q4_K_M GGUF, 452 active entries): 35 pairs reach 0.85,
all of them about the same subject, the maximum is 0.917 and there is no true
duplicate. Like the recall cosine thresholds it is a raw cosine of the models it
was measured on, so with any other model, or an entry without a vector (no
embedding provider, a provider that failed or did not start in time), the list
stays lexical only. The comparison uses the vector the write has just computed:
no further embedding request, no network; archived entries and those of another
profile are never reported, and the automatic writer is unchanged. The result
shows each entry as `- <title> (ID: …, overlap 55%)`, with `, semantic 91%` when
it also has the cosine, or `- <title> (ID: …, semantic 91%)` when only the
vector found it, under the line "Similar active entries already exist; if one
covers the same fact or an earlier state of it, consolidate with `memory.update`
and archive the other:". In the `rawResult` every element of `similar` has `id`,
`title` and `similarity` (the lexical overlap, or the cosine of an entry found
only through its vector), and also `basis` (`"lexical"` or `"semantic"`) and,
when the cosine is known, `semanticSimilarity` (a number); the rest of the
`rawResult` is unchanged. For every tag that only the new entry carries, the
result also lists existing tags sharing a word with it (`tagHints`, most used first, e.g.
`linux-validation` → `linux`, `validation`), so the tag vocabulary converges
instead of growing one single-use tag per note. `memory.update` preserves `Timestamp` and always stamps
`Updated` with the time of the update, replacing a stale `Updated` line the
caller carried over. An entry's title is its `Summary`, or else its first line
that is not a `Timestamp`/`Updated` annotation. `MemoryTurnCoordinator`
drives recall only, and
`MemoryTurnCoordinator.discard(sessionID:)` drops only per-session recall health
state on close/reset/rebuild. The engine has no extraction layer of its own:
selective product consolidation uses the runner-owned same-backend path
described below, and opening a store alone never performs an extraction
request.

## Ownership

Every entry records its author: the `name` of the agent profile that wrote it
(not its role or id), in the optional `author` field of the entry JSON. The key
is written only when set, so a graph without authors saves back byte-identical
and `graph_version` stays 4; the public `MemoryEntry` DTO carries it as well.
A profile sees and changes only its own entries, names compared without regard
to case or surrounding whitespace. The rule is `MemoryAuthorScope`, one
predicate: retrieval (automatic recall, its lexical fallback, `memory.search`)
runs on the graph restricted to the profile's entries, so the BM25 IDF and the
`idfMax(n)` of the evidence gate count only those; `memory.read` and
`memory.get`, the duplicate check and the `similar`/`tagHints` of
`memory.write` (its lexical and its vector comparison alike), and
`memory.update`/`archive`/`restore` treat another profile's
entry as not found; the automatic writer is shown, deduplicates against and
writes only the session profile's entries. Recall maintenance (boosts,
co-relevance links) touches only the selected, hence visible, entries.

- A session without a selected profile reads and writes as `Developer`.
- Entries without an author, written before this rule, are attributed on read
  and never migrated: in a project graph they belong to `Developer`; in the
  Assistant's global graph they belong to the Assistant, while the entries
  another profile once wrote there, such as the retired Organizer, keep their
  author and stay out of its sight.
- `memory.write` and the automatic writer stamp the resolved profile name, so
  the same content written by two profiles makes two entries. `memory.update`
  never changes the author: an entry without one keeps none.
- Profiles that cannot write memory, the read-only ones such as Planner and
  Reviewer and those without memory tools, see only their own entries: none,
  until entries are written under their name.
- Renaming a profile detaches its entries: they stay in the graph under the old
  name and come back only under that name.
- Setup maintenance (**Clean memory**, **Rebuild memory embeddings**) covers the
  whole graph, every author included; none of its rules merges or deduplicates
  entries, so an entry never takes over another author's content.
- `/memory` lists and changes only the selected profile's entries, by the same
  predicate (see [Browsing entries with `/memory`](#browsing-entries-with-memory)).
- `memory.get` and the full `memory.read`/`memory.search` show `Author:` for an
  entry that records one; the entries of every `rawResult` gain `author`.

## Browsing entries with `/memory`

`/memory` is the operator's view of the entries of the selected profile in its
graph, archived ones included and marked: the workspace graph of the working
directory, or the global graph for the Assistant. It
reads and writes through `MemoryService`, the service behind the `memory.*`
tools, so it follows [Ownership](#ownership): the author is the `name` of the
selected profile (`Developer` without one), and another profile's entry is
neither listed nor changed, not even by its ID.

- **Terminal panel.** The bare `/memory` opens a modal panel, and every `/memory`
  line (`/memory context` and a wrong argument included) also runs while a
  prompt is generating. It reads the entries once, when it opens (it does not follow the
  graph), newest first: a list, or the detail of the only entry. A
  detail shows the metadata and the whole content, never the embedding vector.
  With several entries the list opens on the newest, and `Esc` goes back to it
  from a detail.
- **Writes.** Only from the detail of an entry, one at a time, by its ID, and
  only where the effective tool grant of the session allows the key: `A`
  archives an active entry (`memory.archive`), `R` restores an archived one
  (`memory.restore`), and `D` deletes either (`memory.archive` and
  `memory.write`, since the delete has no tool of its own). They are the
  operations of the tools, so a restore embeds the entry when a provider is
  configured and the entry has no compatible vector, as `memory.restore` does.
  The grant is read again before each write: a profile that is read-only or has
  no memory tools sees no key and changes nothing. `D` asks for a confirmation
  with the entry's title and only `Y` deletes it, removing the entry from the
  graph with no way back; `N` and `Esc` cancel, and any other key is ignored. A
  delete refuses an entry that changed since the detail showed it. Afterwards
  the focus goes to the adjacent entry (the next, else the previous), and the
  panel closes when the entry was the last.
- **Read-only index.** Without the interactive layout, `/memory` prints the
  newest 50 entries of the profile, archived ones included and marked, as
  titles and metadata, never the content or the vector, and says when more
  exist. It writes nothing.
- **macOS app sidebar.** In the app the bare `/memory` and the toolbar's
  **Memory** button show and hide a sidebar instead, also while a prompt is
  generating. It reads the same entries through the same service
  (`ChatMemoryBrowser`, from `ChatSessionController.memoryBrowser()`), 30 at a
  time as the list scrolls, and reads the loaded ones again when the memory
  changes (`MemoryService.entriesDidChangeNotification`) while it shows. An
  entry's card shows its metadata and whole content, never the vector, and
  writes as the panel does: one write at a time, by the entry's ID, only where
  the grant allows it (the same rule, `ChatMemoryEntryActions`), with the grant,
  the workspace, and the profile read again before each write, and a delete
  that reads the entry again and refuses one that changed.
- **Search.** The terminal's `/` search and the app's search field share one
  rule, `ChatMemorySearchQuery`: it reads the first 200 characters of the text as
  words, and an entry matches when every word occurs in its content (its title
  and `Summary:`), in one of its tags, or in its category, ignoring case and
  diacritics; without words, every entry matches. It filters the view only, in
  the order of the list (newest first, archived entries included, the same author
  and graph). It is not `memory.search`, which ranks its hits and can fuse
  semantic ones: this filter has no ranking, no semantic retrieval, and no
  embedding, and it writes nothing. The app's search field counts the list at
  its end (`N entries`, or `Matches: N of M` while searching, as the panel
  says it), through `ChatMemoryBrowser.count(matching:)`.
- **`/memory context`** prints the memory block that was sent with the last
  prompt, as it was stored with it; nothing is recalled again and nothing is
  written.

`/memory` is not setup maintenance. It applies none of the rules below (age
thresholds, graph hygiene, deduplication, re-embedding of a graph), it covers one
entry at a time on an explicit key or button, and it never reaches another
project's graph or another profile's entries.

## Verifying project memory with `/memory verify`

`/memory verify` is a manual, read-only check of the active entries that the
selected profile owns in the workspace graph of the working directory. It runs
only when you type it, locally, and reports hints to inspect, never a verdict.
`/memory verify <id>` checks one of those entries and also lists the entries to
consolidate it with and those in possible conflict with it. Both are commands of
the shared `/memory` command, not `memory.*` tools, so the model does not call
them.

- **Scope.** Only the visible active entries of the selected profile (its name as
  author, `Developer` without one; see [Ownership](#ownership)). Archived
  entries, other profiles' entries, and the Assistant's global graph, which is
  tied to no checkout, are neither checked nor paired. An id that no active entry
  of the profile has (unknown, archived, or another profile's) gets the same
  answer, not found; a malformed id is an error.
- **Nothing is written.** No graph file, vector, embedding, or recall maintenance
  is touched, nothing is sent to a provider, and no entry is archived, updated,
  merged, or deleted. Changes stay with you: use `/memory` or the agent's
  `memory.*` tools.
- **Cited paths.** The paths an entry cites are read with the same rule as the
  note on cited paths in the `<project-memory>` section above. Each one is looked
  up under the workspace root, one component at a time, with `attributesOfItem`:
  this reads file metadata only, opens no file, and follows no symbolic link,
  inside or outside the workspace. A path is:
  - **missing** only when its directory can be listed and does not hold the name
    (the prose rules of that note apply);
  - **changed** when it is a regular file whose modification time (mtime) is later
    than the last change of the entry, `max(createdAt, updatedAt)`. The mtime is
    only a hint: a checkout, a pull, a Git operation, or an editor can move it
    without changing the content, and an older mtime proves nothing about the
    content either;
  - **unchanged** when it is a regular file not modified after the entry;
  - **other** when it is a directory or another non-regular item: not compared;
  - **excluded** when a symbolic link is on the way or a directory cannot be read:
    never reported as missing.

  An entry's status is *signals* (a missing or changed path), *no signal* (every
  looked-up path is there and none changed), *no checkable source* (none could be
  looked up), or *not checked* (the time budget ran out first).
- **Kind.** The tags `decision` or `decisione` mark a decision, and `observation`
  or `osservazione` an observation. Tags match whole, ignoring case and
  surrounding spaces. With both families or neither, the entry is ordinary. The
  content is never read to decide the kind.
- **Consolidation candidates.** An explicit `supersedes` edge, or the same title
  of at least three words (ignoring case and punctuation). The detail of an entry
  also applies the lexical-similarity rule of `memory.write`, without vectors. A
  candidate is for review: nothing is merged, and two entries in possible conflict
  are never offered as candidates of each other.
- **Possible conflicts.** An explicit `contradicts` edge, or two lines identical
  except for one opposite value: `true`/`false`, `enabled`/`disabled`, or
  `on`/`off`. A line counts only when it is significant: at least twelve letters
  besides the value, or a code-like key before it (`cache.enabled=true`,
  `publishesState: false`). `Enabled: true`, `yes`, and `no` are not compared. A
  conflict is a pair to inspect: the check does not decide which side is right.
- **Limits.** The check allows 5 seconds for path lookups across entries and
  checks up to 30 paths per entry. Entries skipped when time runs out are
  marked as not checked. The summary shows up to 6 flagged entries, newest
  first, 2 paths per signal and 4 pairs per list. The detail shows up to
  6 paths per category and 5 pairs per list. The report counts omitted items
  and shortens evidence lines and paths to 100 characters.

The check does not say whether an entry is true, valid, or current. It points to
what to inspect.

## Memory cleanup

Bulk cleanup of a graph runs only from `zen --setup` › Data management ›
**Clean memory**: there is no bulk slash command, command-line flag, `memory.*` tool
or automatic run, and nothing is saved in `settings.json` or read from the
environment (the thresholds are asked for each time). The flow lists the graphs
found under `<supportDirectory>/memory/` (the current project, the Assistant's
global graph as **Assistant memory**, and the other projects), applies the
chosen rules to the graphs
ticked on the list (Space or X ticks, A all, N none; with nothing ticked,
Enter takes the graph under the cursor), and shows a preview with counts and
titles before asking for an explicit confirmation (default No). With several
graphs the rules and thresholds are asked once, then each graph gets its own
preview and confirmation: a no skips that graph, Esc stops the run and the
graphs already cleaned stay cleaned. The rules, which can be combined, measure
age from the last change, `max(createdAt, updatedAt)`, like retrieval does:

- **Remove archived entries** physically deletes archived entries
  (`active == false`) unchanged for at least N days (default 30; 0 removes
  every archived entry).
- **Archive stale entries** archives active entries that were never recalled
  (`accessCount == 0`) and have not changed for at least N days (default 180,
  at least 1). The threshold is scaled per category with the half-lives of
  `MemoryAgePolicy.default`, `N × halfLife(category) / 120`: a preference
  after 0.75 N, a correction after about 3.04 N, the other categories after N.
  Archiving stamps `updatedAt`, so **Remove archived entries** can only delete
  such an entry N days later; an entry archived in a run is never removed in the
  same run.
- **Graph hygiene** removes inactive entries that were superseded
  (`supersededBy`), edges whose source or target no longer exists, tags and
  clusters without members (recounting the others), and embedding vectors the
  store cannot use: every vector when no embedding provider is configured,
  otherwise those whose `embedding_model` differs from the provider the store
  was opened with. While the settings name a local model that is not available
  (its files are not installed, as after **Import backup**, or its id is not in
  the catalog), no vector is touched: they may well be that model's. A vector
  is not recomputed by the cleanup; it is regenerated
  by the next `memory.update`, `memory.write` or `memory.restore` of that
  entry, or for every graph at once by Data management › **Rebuild memory
  embeddings** (see [Memory re-embedding](#memory-re-embedding)). It also
  trims the co-relevance links of graphs written
  before the per-entry cap existed: every entry is reduced to at most 12
  outgoing `relatesTo` edges with the same criterion recall applies when it
  makes room (weakest first, the oldest among equals — on a graph whose links
  all weigh 0.7, the 12 most recent survive), and each removal takes the mirror
  link with it. It runs after the dangling edges are gone, visits entries in id
  order, so the result is deterministic, and a second run over the result
  changes nothing. Only `relatesTo` edges are touched: tag, cluster, supersedes,
  contradicts and derived-from edges stay. The report counts every removed edge,
  both directions, as "excess links". No format change: hygiene adds no field
  to the graph.

Applying a cleanup is one engine transaction under the graph's file lock. The
plan is computed again on the graph reloaded under the lock, so it can differ
from the preview if another process wrote in between, and the report shown
afterwards is the one applied. Before the graph changes, the pre-cleanup graph
is written in the persisted format to `memory.graph.json.bak` and its vectors
to `memory.graph.json.vectors.bak` in the same directory (the vectors first),
through the owner-only staging files and `rename` used by saves: a previous
copy is replaced atomically, only the last pre-cleanup state is kept, and a
failing backup aborts the transaction with nothing saved. A plan that changes
nothing writes neither the graph nor the backup. The engine never loads the
`.bak` files; restoring them is manual, with `zen` closed: copy
`memory.graph.json.bak` over `memory.graph.json` and
`memory.graph.json.vectors.bak` over `memory.graph.json.vectors`. Copying only
the JSON is safe as well: thanks to the fingerprints, an entry whose text or
model differs from what the live vectors file was written for just comes back
without a vector, which **Rebuild memory embeddings** restores. The backup lives
in the support directory, so a Data management export includes it. The graph
list of **Clean memory** shows the size of the JSON and the vectors file
together. The on-disk formats, the `memory.*` tools and the public
`MemoryService` API are not changed by the cleanup.

For the graph of another project (never the current project), the same menu can
instead delete the whole `<supportDirectory>/memory/<project key>/` directory
(**Delete project memory folder**), and for the Assistant's global graph the
whole `<supportDirectory>/memory/global/` directory (**Delete Assistant memory
folder**), after which its memory starts empty again. The confirmation names the
exact path (`Delete this project's memory folder?` or `Delete the Assistant's
memory folder?`, default No), no copy is made, and the cached store for that
graph is dropped so a stale engine cannot write it back. With several graphs
ticked, **Delete memory folders** lists the exact paths and asks once
(`Delete these <N> memory folders?`, default No). The current project's
directory is never deleted: it is in use, and a multiple selection that
includes it leaves it out.

## Local embeddings

Local embeddings compute the vectors on this machine with the `llama-server` of
[llama.cpp](https://github.com/ggml-org/llama.cpp), instead of sending text to a
remote endpoint. They are an option of `zen --setup` › **Memory embeddings** ›
**Use local embeddings**, available on macOS (Metal) and on Linux (CPU), and
nothing is built, downloaded or started until that choice is confirmed. The
other choices (BM25 only, an endpoint, OpenRouter) are unchanged. The code is
in `Sources/ZenCODERuntime/Local/Embeddings`; the setup flow is in
`ZenCODESetupRunner+MemoryEmbeddingLocal*.swift`.

**Models.** The choice opens the **Local embedding model** submenu, which
preselects the configured model or the default:

| Model | Menu detail | File (pinned Hugging Face revision) |
| --- | --- | --- |
| Qwen3-Embedding-4B (Q4_K_M), default, id `qwen3-embedding-4b` | `2.5 GB download · 2560 dimensions` | `Qwen3-Embedding-4B-Q4_K_M.gguf`, 2,496,703,776 bytes |
| Qwen3-Embedding-0.6B (Q8_0), id `qwen3-embedding-0.6b` | `639 MB download · 1024 dimensions` | `Qwen3-Embedding-0.6B-Q8_0.gguf`, 639,150,592 bytes |

A model whose file is already installed shows `installed`. The catalog is fixed
in the code (`LocalEmbeddingCatalog`): a new model or revision needs a ZenCODE
release.

**What setup does.** After the model it does only what is missing, behind one
question (default Yes): `Build llama.cpp and download 2.5 GB for local
embeddings?`, `Build llama.cpp for local embeddings?` or `Download 2.5 GB for
local embeddings?`, whose help names the source, the destination folders and
the size. Esc on the submenu or the question, or answering No, returns to the
Memory embeddings menu with nothing installed and nothing saved. A failure
(a missing prerequisite, a failed build, an interrupted download) is printed
with the cause and what to do next, saves nothing, and also returns to the menu.
Only when `llama-server` and the model are both installed does setup write
`Local embeddings are ready: <model>. They are saved when you choose Finish
setup.`; **Finish setup** then saves `memoryEmbedding.local` and offers the
re-embedding of the graphs (see [Memory re-embedding](#memory-re-embedding)).

**Prerequisites and build.** Before asking, setup checks, without building,
for git, make, CMake 3.18 or newer, and a working C and C++17 compiler (on
macOS, the Xcode Command Line Tools). What is missing is listed with the
command that installs it (`xcode-select --install`, `brew install cmake`,
`sudo apt install build-essential cmake git`). The build is pinned: llama.cpp
`v1.2.0`, commit `7b923e60af99239b876f33c192b736623ab573cf`, fetched with a
shallow `git fetch` of that commit from
`https://github.com/ggml-org/llama.cpp.git` and checked to be that commit; a
checkout already at it, with no modified tracked file, is reused. Only
`llama-server` is built: Release, static libraries, no web UI, no HTTPS. On
macOS it uses Metal with the shader sources embedded in the binary, so no Metal
toolchain is needed; on Linux it is the CPU backend, optimized for the host.
The script (`Scripts/build-llama-embedding-server.sh`) checks that the binary
links only system libraries, runs `llama-server --version`, and installs it with
an atomic rename. It is embedded in the `zen` binary and written to
`embeddings/llama.cpp/scripts/` before it runs, so an installed `zen` needs no
repository, and its log streams into the terminal. The build tree is kept after
a failure, so choosing the option again resumes it, and removed after a success.
A failed build prints the command that repeats it by hand. One build runs at a
time: setup holds a lock on `llama.cpp/build.lock` for the whole build, and a
second setup that tries to build meanwhile stops with `Another ZenCODE process
is already building llama-server in <folder>. Wait for it to finish, then try
again.` without touching the checkout or the build. Setup says the build
can take several minutes.

**Download.** The model comes from `huggingface.co/<repository>`, pinned to a
full revision, over HTTPS (redirects only to HTTPS, at most 5). Setup first
checks the free disk space: the bytes still to download (the size of the model,
less a partial download that is resumed) plus a 128 MiB margin. The
body is written to a staging file next to the final one
(`.<file>.gguf.partial`), with a lock that keeps two setups from writing it.
Progress is one line rewritten in place, at most once per percent. An
interruption, or a lost connection, keeps the partial file, and the next
attempt resumes it with a `Range` request (the bytes already on disk are
hashed first; a server that sends the whole file restarts it). When the last
byte arrives, the size and the SHA-256 of the whole file are checked against
the catalog and only then is the file renamed into place, so the model file is
always complete; a file with another digest is deleted.

**Lazy, shared server.** Nothing runs at setup. The first embedding request of a
`zen` or ZenApp process starts the server, or reuses the one already running:
every process of one support directory shares a single `llama-server`, which
stops when the last of them exits (see **Lifetime**).
Every start and stop happens under an exclusive `flock` on
`runtime/server.lock`. `runtime/server.json` records the pid, port, llama.cpp
commit, binary and model of the running server, and a recorded server is reused
only when it matches the configuration, its pid still runs the recorded binary
**and** `GET /v1/models` with the key lists the expected model file; a server
that fails the check is replaced, and a signal only ever goes to a pid whose
executable is the recorded `llama-server`. Paths are compared once canonical,
so processes that reach the support directory through different paths (a
symbolic link, `/tmp` and `/private/tmp`) share the same server instead of
replacing each other's. A start checks again, once it holds the lock, that the
files are installed. The server is spawned detached, in a
session of its own, with standard input from `/dev/null`, its output written
to `runtime/server.log` (opened by `zen` with mode 0600, never through a
symbolic link, and handed over as standard output and error), and none of the
descriptors of `zen` (so not the lease file either): closing the terminal or
Ctrl-C does not reach it, and it outlives the process that started it, but not
the processes that use it. It gets 180 seconds to load the model; the port opens
only once the model is loaded. The start does not belong to the
caller: automatic recall waits for its semantic bound
(`ZENCODE_MEMORY_RECALL_SEMANTIC_TIMEOUT_MS`), serves the BM25 block when the
bound passes, and the start goes on, so a later recall finds the server ready.
`memory.write`, `memory.update`, `memory.restore` and `memory.search` wait for a
start at most 30 seconds (`MemoryGraphStore.embeddingStartupWaitLimit`; on the
measured machine the start takes about half a second with the model file in the
page cache, and 30 seconds is about the time to read the 2.5 GB file from a
disk of 100 MB/s): past that the start goes on, a write saves its entry without
a vector and a search ranks with BM25, as when the server fails. Nothing adds
that vector back by itself: the next `memory.update` or `memory.restore` of the
entry embeds it, and Data management › **Rebuild memory embeddings** embeds
every active entry without a vector. The re-embedding run waits for the start.
After a failed start, no new start is tried for 30 seconds, and the error of
that pause names the failure.

**Network and secrets.** The server listens on `127.0.0.1` only, on a free port
chosen at each start. Its key is random, written to `runtime/api-key` (0600, in
a 0700 folder) and passed with `--api-key-file`, never on the command line,
which every user can read; every request carries it. Of the environment, the
server gets only `PATH`, `HOME`, `TMPDIR`, `LANG`, `LC_*`, `USER` and `LOGNAME`:
no `LLAMA_*` variable (llama.cpp reads them as options), no `GGML_*` and none of
the secrets of `zen`. Its `XDG_CONFIG_HOME` is an empty private folder, so a
user-level `config.ini` cannot change its options either. The arguments are
`--embedding --pooling last`, `-c`, `-b` and `-ub` 8192, `-np 1`, `--no-webui`
and `--sleep-idle-seconds 600`.

**Idle and wake.** While a `zen` or ZenApp process uses the server, it unloads
the model after 600 seconds without a request and loads it again at the next
one; the process itself stays until the last of those processes exits (see
**Lifetime**).
`GET /v1/models` answers without loading the model again, and the next
embedding request waits for the reload (about 0.3 seconds on the measured
machine). A connection failure or an HTTP 503 makes the provider ensure the
server again and retry once. Input
longer than 8128 bytes (`maximumInputBytes`, the 8192-token context less 64) is
cut at a character boundary, and its beginning is embedded.

**Fallback to BM25.** A `local` model resolves to a provider only when its id is
in the catalog and both the server binary and the model file (of the catalog
size) are installed, each reached without a symbolic link below the support
directory (setup refuses such a link too); otherwise memory uses BM25, with no
error and no fallback to the environment variable. A server error on a single
request is a failed embedding like any other: the entry is written without a
vector, and recall uses BM25 for that turn. When the server refuses the key
(HTTP 401 or 403, for example because another process restarted it with a new
one), the endpoint is forgotten: the next request checks the recorded server
again, and replaces it if its key no longer works.

**Lifetime.** The server stops when the last `zen` or ZenApp process that uses it
exits. While one is open it stays, and unloads the model after 10 idle minutes.
Every process that uses the local provider (the first embedding request starts
it, and so does the re-embedding of `zen --setup`) takes, once, a shared `flock`
on `runtime/clients.lock` (its lease: mode 0600, opened with `O_NOFOLLOW` and
`O_CLOEXEC`, so the server never inherits it) before it first ensures the
server, and keeps it on a single descriptor, shared by every memory store and
provider of the process, until it exits. A process that cannot get it within 10
seconds goes on without it, as before: it embeds, and does not stop the server
when it exits. A process that never uses local embeddings takes no lease, and
its exit only reads memory: it opens no file, reads no setting and waits for
nothing; nothing is registered when `zen` starts either.

A process gives up its lease when it exits through the shutdown of its session
runner (`zen` in the terminal, `-p` and `-f`, `--telegram`, `--acp`, and ZenApp
when you quit it; the sibling runner of a window or a slot never does), at the
end of `zen --setup`, when a signal ends the terminal chat (Ctrl-C, SIGTERM,
SIGHUP: the terminal handler releases the lease before the process dies), and,
as a net for any other `exit()`, from an `atexit` handler that is registered
when the first lease is taken, never when `zen` starts and never in a test. It
releases its shared lock and tries `LOCK_EX | LOCK_NB`, without waiting. If it
gets the exclusive lock, no other process uses the server: it stops it under
`server.lock`, with the checks of any stop (a pid that still runs the recorded
`llama-server`; SIGTERM, then SIGKILL after 2 seconds; the state file removed),
waiting at most 1 second for that lock, and only then lets go of the exclusive
lock. If it does not get it, another process holds a lease and nothing happens.
If the last client's own startup is waiting for the model to load, it hands
`server.lock` to the exit handler so the server can stop immediately. A start
still waiting for the lock cannot restart the server after that exit.
A process that starts to embed while another is leaving waits, at most 10
seconds, until the stop is over, and then starts a new server, so an exit and a
start never race. `clients.lock` is always taken before `server.lock`, and the
exit never waits for a lease, so no two processes wait for each other. The
release is idempotent. A lease whose file was replaced under it (a backup
import replaced the support directory) is dropped without stopping anything, and
an embedding that needs the server started again after a release (its last
client had just stopped it) takes the lease again.

An unclean exit (a crash, SIGKILL, SIGTERM or SIGHUP outside the terminal chat,
for example a client that kills `zen --acp`, or a second signal to `zen
--telegram`) skips all of that: the kernel releases the lease, nobody stops the
server, and it stays up until the next process that uses it exits cleanly, or
until setup stops it or the machine restarts.

**Stopping.** Besides the exit of the last process, setup stops the server
(SIGTERM, SIGKILL after 10 seconds, `Stopped the local embedding server.`) when **Finish
setup** saves a configuration that replaces or removes the local model (another
model, an endpoint or BM25 only); before Data management › **Import backup**
replaces the support directory, keeping the server lock until the import is
done, so no `zen` or ZenApp process can start it again in the directory being
replaced; and after **Reset configuration**, so that no process can start it
again in between (a start first checks that the settings still select the
model). When a server is recorded, or another process holds the lock (it may be
starting the server), setup first prints `Stopping the local embedding
server…`. The wait for the lock is not shortened: it must outlast a start in
progress (up to 180 seconds), or the stop would fail and the import would go on
without the lock. A failure to stop is a warning, and setup goes on. Apart from
these and from the exit of the last process, nothing stops it: after an unclean
exit it runs until the next process that uses it exits cleanly, or until the
machine restarts, or until the pid in `runtime/server.json` is terminated by
hand.

**Identity of the vectors.** Each vector records its model as
`<repository>@<first 12 characters of the revision>/<file>`:
`Qwen/Qwen3-Embedding-4B-GGUF@f4602530db1d/Qwen3-Embedding-4B-Q4_K_M.gguf` and
`Qwen/Qwen3-Embedding-0.6B-GGUF@370f27d7550e/Qwen3-Embedding-0.6B-Q8_0.gguf`.
It does not depend on the port or the folder, it changes with the repository,
the revision or the file, and it never equals an OpenRouter id
(`qwen/qwen3-embedding-4b`). Vectors of different origins are therefore never
compared: after a switch between a remote endpoint and a local model, or
between the two local models, the entries embedded before are found by keywords
only until **Rebuild memory embeddings** (offered by setup right after the
switch) embeds them again. The vectors have the length of the model
(2560 or 1024); a server answer of another length is an error. The cosine
floors of the recall evidence gate were measured on `qwen/qwen3-embedding-8b`
only, so they do not apply to a local model, which relies on the semantic
z-score gate and the lexical evidence (see **Evidence gate**).

**`settings.json`.** `"memoryEmbedding": {"local": {"model":
"qwen3-embedding-4b"}}`. The key is additive: the manifest version stays 15.
`local` and `endpoint` exclude each other (a file with both keeps the
endpoint), a blank or malformed `local` reads as no local model, and an id that
is not in the catalog stays in the file and resolves to BM25. Earlier versions
of `zen` read a value with only `local` as BM25 only, and if one rewrites
`settings.json` (for example by saving the setup), `local` is lost: choose the
option again, and the files already on disk are reused.

**Backups.** `embeddings/` is left out of the backup export: it holds gigabytes
of files that setup builds and downloads again, and the key and state of a
running server. Versions of `zen` that predate local embeddings do not know the
folder and export it when they find it, gigabytes and the server's API key
included: export with this version. Import replaces the whole support
directory, so after it `embeddings/` is gone; setup stops the server before the
import and holds its lock until the import is done. If the
imported `settings.json` names a local model, memory stays on BM25 (and Data
management › **Rebuild memory embeddings** says that local embeddings are not
installed) until you choose **Use local embeddings** again. Meanwhile Clean
memory › **Graph hygiene** leaves the vectors alone.

**Where the files are**, under `<supportDirectory>/embeddings/` (0700):

```text
llama.cpp/
  build.lock                                  held by the setup that is building (0600)
  scripts/build-llama-embedding-server.sh     the embedded build script
  source/                                     the pinned checkout (+ build-zencode/ during a build)
  builds/v1.2.0-7b923e60af99/bin/llama-server the server
models/<repository>/<revision>/<file>.gguf    the model (.<file>.gguf.partial while downloading)
runtime/
  server.json  server.lock  clients.lock  api-key  server.log   state, locks, key and log (0600)
  config/                                     the empty XDG_CONFIG_HOME of the server
```

**Known limits.** Only macOS and Linux build the server, and on Linux it runs
on the CPU. The first build needs git, make, CMake, a C/C++ compiler and the
network, and the model needs the disk space of its file. A first recall after
the server starts may come from BM25 alone while the model loads, and an entry
written while the start takes more than 30 seconds has no vector until it is
updated or **Rebuild memory embeddings** runs. Text beyond the first 8128 bytes
of an entry or a prompt is not embedded. The server stops when the last process
that uses it exits cleanly; after a crash, SIGKILL or a signal outside the
terminal chat it stays up until the next process that uses it exits. It needs
several gigabytes of memory while the model is loaded (see below). No menu
deletes the files: **Reset configuration** and **Clean support
directory** leave `embeddings/` alone, so to free its space choose **Use BM25
only** (which stops the server), then delete the folder by hand.

**Memory and speed (measured).** On an Apple M5 Max (macOS, Metal), with
llama.cpp `v1.2.0` (`7b923e60`), the default Qwen3-Embedding-4B (Q4_K_M) and
the context, batch and micro-batch of 8192 tokens, the server reports at start
2375 MiB for the model, 1152 MiB for the KV cache and 1440 MiB of compute
buffers. Measured on the process: 3.70 GiB resident (RSS) with the model loaded
(1369 MB physical footprint), 4.29 GiB RSS at the peak, after an input that
fills the context (8129 tokens; 1862 MB footprint), and 173 MB RSS (81 MB
footprint) once the model is unloaded for being idle. The RSS includes the
mapped model file, which the system can drop and read again; the footprint is
the memory not backed by a file. One embedding with the model loaded takes
17–20 ms at the median for a short query, 139 ms for a text of 1.5 KB and
2.55 s for an input that fills the context; the first request after the idle
unload about 0.3 s, and a start about half a second with the model file in the
page cache. The build of `llama-server` took 38 seconds. Other machines, and
Linux on the CPU in particular, are slower; the smaller Qwen3-Embedding-0.6B
needs less memory, but neither was measured.

## Memory re-embedding

Vectors from another model are never compared (see above), so after the
embedding model changes every entry embedded with the previous one falls back
to keyword matching until it is embedded again. Re-embedding does that for
every graph under `<supportDirectory>/memory/` (the current project, the
Assistant's global graph, and the other projects), with the provider each store
opens with from
the saved settings. It runs from two places only; there is no slash command,
flag, `memory.*` tool or automatic run:

- **After setup.** Right after "save and exit" has written `settings.json` and
  reset the store registry, so the stores reopen with the new provider, setup
  offers it when `memoryEmbedding` differs from the configuration setup started
  with and the new one resolves to a provider. Switching to BM25 offers
  nothing, and a cancelled setup never touches a graph.
- **Data management › Rebuild memory embeddings.** The same flow on demand,
  with the provider of the settings saved on disk (not changes staged in the
  current setup run), for instance to resume a stopped run or to retry failed
  entries. Without a provider it says so and does nothing: with BM25 only it
  answers that no embedding endpoint is configured, and with a `local` model
  whose files are not installed it answers that local embeddings are configured
  but not installed, and where to prepare them (`zen --setup` › Memory
  embeddings › Use local embeddings).

Before anything is sent, a list shows the model and, for each graph by folder
name, the active entries to embed — those without a vector or with a vector
from another model — and the archived entries whose vector is deleted, then
the total. Building it makes no request. A graph with nothing to do is listed
as "up to date"; when no graph has anything to do, nothing is asked (after
setup, nothing is printed either). The list recalls that the content of each
entry is sent to the embedding endpoint (with a local model, that it is embedded
by llama.cpp on this machine and never leaves it), and the confirmation defaults to Yes.
Declining after setup points to Data management › Rebuild memory embeddings.

The run, graph by graph:

- **Archived entries** are not embedded, since they are never recalled: their
  vectors are deleted first, without touching `updatedAt`. Archiving an entry
  still keeps its vector.
- **Text and order.** Each request embeds the stored `content`, exactly the
  text `memory.write` and `memory.update` embed, so the vector is the one a
  fresh write would produce. The newest entries go first.
- **Vector length.** The first successful answer of the run fixes the
  dimension. An active entry whose vector comes from the right model but has
  another length, which recall skips, is embedded again too: the list cannot
  see lengths, the summary counts these entries.
- **Blocks.** At most 4 requests are in flight. Vectors are requested outside
  any transaction and saved every 16 entries in one engine transaction, which
  sets a vector only if the entry still exists, is still active, still has the
  content that was embedded and has not meanwhile received a compatible vector:
  a concurrent write, update, archive or delete, from this or another process,
  always wins. A stop or a crash therefore leaves every entry either with its
  new vector or as it was, without a vector or with one recall ignores.
- **Retries.** HTTP 429 (OpenRouter answers "Model busy" under load), 408, 5xx
  and transport failures are retried, up to 5 attempts per entry, after 1, 2, 4
  and 8 seconds. An entry that exhausts its attempts, or fails in any other
  way, keeps its previous state and is counted as failed; the run goes on.
- **Aborts.** HTTP 401, 403 or 404 stops the whole run at once, and so does a
  run whose first 8 entries all fail: no further request is sent. Messages
  carry only a status or an error kind, never a key, a token, the endpoint URL,
  a response body or entry text.
- **Local model.** The first request of the run starts the shared local server
  (see [Local embeddings](#local-embeddings)), so it waits for the model to
  load, however long that takes. A server that cannot be made ready (it is not
  installed, exits or does not become ready while starting, its lock is not
  obtained, a recent start failed, ...) stops the whole run at once, like a
  rejected endpoint: the entries are not counted as failed, and the summary
  says `Memory re-embedding stopped: the local embedding server is not
  available.` followed by the error, with the last lines of `server.log` when
  the server wrote them. A vector of another length from the server is a
  failure of that entry, which counts as failed.

While a graph runs, one line is rewritten in place, for example
`ZenCODE-…: 120/238 (2 failed) · Esc to stop`. **Esc** stops cleanly: no new
request is sent, not even a pending retry, the requests in flight finish and
their vectors are saved, then the run stops and the summary says how to
resume. Ctrl-C keeps its meaning and ends the process; the blocks already
saved stay. The Esc watch is the one used while a turn generates
(`TerminalEscapeStopMonitor`); it is torn down at the end of every run, so the
terminal leaves raw mode before the summary. The summary lists, per graph and
in total, the entries embedded, failed, skipped because they changed meanwhile
and not reached, the archived vectors deleted, and the model with the observed
dimension.

`memory.restore` closes the remaining gap: when the store has an embedding
provider and the restored entry has no vector from its model, the vector is
computed after the restore transaction and saved in a second one, only if the
entry is still active and its content is unchanged. An endpoint failure is
reported like any other mutation fallback and leaves the entry on BM25; the
restore itself never fails because of it.

Re-embedding adds no field to the file format. The dimension of a vector is its
length (the `dimension` of its record in the vectors file).

## Conservative project-memory consolidation

`AgentCoreSessionRunner` is the sole automatic writer owner. After a successful
root turn, `MemoryLearningLedger` offers a bounded
**new tool-evidence delta**, not the conversation. Delegated runtimes do not run
independent extractors; their summaries and task `succeeded` / `validatedAt`
(including empty evidence) are not proof and are not imported into this ledger.
Cancelled/failed turns and unresolved failures do not consolidate. Existing manual
`memory.*` semantics and all public protocols/JSON formats remain unchanged.

The consolidation runs outside the completion of the turn: it starts after the
turn has been finalized (its snapshot and `turnEnded` event), after the shared
chat has been told the turn ended and after its response has returned, as
background work the runner tracks for the session
(`AgentCoreSessionRunner+BackgroundMemoryWork`), with the ledger, permit and
evidence of the turn that produced it. Its rules:

- The next turn of the same session waits for it before it starts, recall
  included, so a turn and a consolidation never overlap on one session.
  Cancelling that turn during the wait cancels the consolidation and ends the
  wait; the turn returns with `CancellationError` before it starts its recall
  or anything else, instead of sitting out the consolidation. The wait ends as
  soon as the consolidation observes the cancellation, which the proposal
  request and the checks before the commit do at once.
- Closing, resetting or rebuilding the session, and resetting or rebuilding
  the backend (a model or agent switch, a runtime change), cancel it; the
  generation and permit checks before every commit remain.
- The runner shutdown waits for it before it stops the backend. The 8-second
  deadline bounds the proposal request, not the consolidation as a whole (see
  the authorization below).
- Headless runs (`zen -p`, `-f`, `--jsonl`, scheduled jobs) close their session
  right after the turn, so they wait for it before the close instead of having
  it cancelled: in JSONL it still precedes the success record, as when it ran
  inside the turn, while the text mode prints the text first. The TUI, ACP and
  the app cancel it when they close the session.
- It stays best effort: errors are only logged, and the response, already
  returned, is never altered.

The authorization request of the proposed mutation can therefore come after the
turn. It has no deadline of its own, so the wait of the next turn and the
shutdown are bounded by it, not only by the 8 seconds of the proposal request.
Every production authorizer (terminal, headless, ACP, app, Telegram) decides it
through `ChatToolConsentAuthorizer`, which approves the ungated `memory.write`
and `memory.update` at once, without asking the operator and without depending
on a running turn; the ACP broker refuses a cancelled request. A custom
interactive `authorizeTool` (public API) is not bounded at all: it can hold the
next turn and the shutdown for as long as it takes to answer. The next turn,
once cancelled, is not held for longer than the authorizer takes to observe the
cancellation.

The initial, intentionally narrow evidence adapters recognize correlated
`local.edit`, `local.multiEdit`, `local.write`, bounded `local.read`,
and `swift.test` / `swift.build` results. A substantive explicit-decision cue in
the current user prompt plus an observed project file can trigger a decision
proposal without an error or test. There is no mandatory user prefix: English
and Italian cue fragments only limit calls; the model must judge actual explicit
project intent. An anaphoric “yes” is insufficient. Other facts require a file
correction and a later verification. Ordinary conversation, assistant claims,
thoughts, task completion, recalled notes, and generic operational preferences
are never evidence. Only an explicit allowlist of known read-only observations
can be ignored safely; other commands (including `local.exec`, `swift.run`,
`swift.package` and pathless `local.applyPatch`) invalidate the delta rather than
leaving an earlier verification apparently current. Later failures, even uncited
or differently scoped, cannot be hidden behind an old pass; every observed failing
invocation needs a later matching pass. Uninterpretable/out-of-root verification
fails closed. Only same-turn chains are supported initially. Root and evidence
paths resolve symlinks before containment checks; both alias and target paths are
screened for sensitivity. This is not protection against concurrent filesystem
symlink replacement between tool execution and evidence observation.

A lesson must cite an observed failure, a supported cause from file/correction
evidence, an identified correction, a later relevant successful verification,
and prevention mentioning the actual project path. Runtime checks citation
existence, kind, ordering, bounds, and identical failing/passing invocation and
workspace scope. Test metadata is parsed only from the structured header and
requires explicit non-timeout/non-truncation flags; raw tails are discarded.
Build summaries lack completeness metadata, so **only invocation/status** is
retained: build diagnostics cannot establish a cause. Causal explanation, actual
project-decision intent, and verification relevance to the correction remain model
judgments, **not automatically proven correctness**. No candidate is a normal
outcome; there is no quota to fill. Unsupported tools/projects may yield no
learning even after useful work.

Eligible events use one additional request (with cost and latency) through the
already active `AgentCoreBackend` / `AgentRuntimeBackend`, reusing its provider,
model and compatible generation/thinking settings, never resolving a new provider
or credentials. The ephemeral session has empty history, no user cache key, no
recall, no runner snapshot/seed/skill/task-graph registration, and an empty tool
allowlist. An internal task-local isolation flag additionally disables tool
catalogue/provider discovery and rejects even attempted execution before logging
or shared-chat delivery. The production remote clients refuse to recreate a
missing isolated session with default grants. ChatGPT cache-key lookup/persistence
is bypassed for this request. Its output/events never reach the normal user
stream; the normal response is unchanged. Structured child tasks enforce an
8-second deadline, cancel/close the temporary session and join request cleanup;
no untracked extraction survives its session or the runner. A non-cooperative custom backend can
extend cleanup latency: bounded abandonment is deliberately not used. Close,
reset and backend replacement fence stale commits and close temporary sessions.
Backend replacement and same-session rebuild rotate the incarnation fence while
sharing the remaining logical-session budget and event deduplication. Old tokens
cannot reserve or commit, and subsequent turns can use only the remaining slots;
only logical reset/close or shutdown discards the budget.

The runtime checks the same tool-grant classifier before the extra request and
again for the proposed `memory.write`/`memory.update`; installed authorization
handlers also approve the concrete mutation. Read-only profiles cannot acquire
write capability through automation. Privacy rejects credential-shaped text,
sensitive paths, and overlong material before request assembly and again before
persistence; known key prefixes, credential fields, bearer/JWT/private keys and
credential-bearing URLs are covered. This is heuristic filtering, **not a
comprehensive secret detector**. At most 24 evidence items (2400 characters each),
24 relevant existing notes (8000 characters total), and a 32000-character / 64000-byte
assembled input are admitted. A saturated evidence ledger fails closed. Notes
are at most 1000 characters including preserved citation IDs and project paths;
raw transcript/logs and truncated evidence are not persisted.

`MemoryGraphStore.commitLearning` is a separate atomic transaction, not a call
to the legacy multi-draft `learn`. The model sees bounded lexically relevant
existing notes solely for semantic deduplication. A complete active-note content
set stays runtime-only for compare-and-swap and global exact/lexical-near-duplicate
checks. Any concurrent/manual content or archive change makes the proposal a
no-op. Semantic equivalence beyond the selected notes is **not guaranteed**.
Only IDs from the actual bounded lookup are accepted for updates. Automatic
updates enrich rather than erase manual information, preserve original metadata,
IDs, tags and archive boundaries, and skip a merge that exceeds the note budget.
This path does not generate embeddings; changed entries clear obsolete vectors.
An incarnation permit is rechecked inside the transaction: at most one mutation
per event and three per root session, including updates. Failed-save reservations
may conservatively consume budget. Retry races cannot spend the same event twice.
Successful commits use the existing memory-change notification; errors are
best-effort diagnostics, never a change to the work result.


ZenCODECore installs its own `ScoreThresholdMemorySelector` (a `MemorySelector`)
in place of the engine's default `TopScoreMemorySelector`. The default returns
every candidate up to `maxResults`, which would defeat the engine's
post-retrieval maintenance: every retrieved entry would be boosted (confidence
flattens toward 1.0), and `selected.count >= 2` would nearly always hold, so
every recall would link its results pairwise, saturating the
graph until cascade retrieval, where it is turned on, degenerates into noise. The threshold selector
keeps only candidates scoring at least half of the top hit, limiting the boost
and co-relevance linking to genuinely strong matches. Even then the links are
bounded (`MemoryRelationPolicy`, carried by `MemoryEngineConfiguration`, so a
replayed maintenance batch applies the policy it was recorded with): a pair
selected together is linked in both directions at weight 0.7, and every further
co-selection of the same pair adds 0.05 up to 0.9 — an existing weight is
never lowered, so a legacy 1.0 stays 1.0, and a pair known in only one
direction takes the heavier weight in both. Each entry keeps at most 12
outgoing `relatesTo` links: before a new link is added to an entry that is at
or over the cap, that entry's weakest links go — the oldest among equals, even
when the weakest weighs as much as the newcomer — until it is back below 12,
and every removed link takes its mirror with it. Reinforcing an existing link
never evicts anything, so recall tidies the entries it touches while the
cleanup's **Graph hygiene** trims the whole graph. The new weight is stored in
place, so the position of a link — its age for eviction — is that of its
creation; only `relatesTo` edges are ever added or removed this way, and the
reverse index drops a source only when no edge of another kind still joins the
two entries. The links add no field to the file format: the weight is the
`weight` the `relates_to` edge already carried.
Rejected candidates are
left untouched: `decayRejectedBy` defaults to 0, so being retrieved near a
prompt without being chosen costs an entry nothing, and the boost records the
access without touching `updatedAt`. It makes no LLM call and no network
request: BM25 scores (and cascade scores, where the cascade is on) have no absolute scale (they depend on corpus
statistics), so the cutoff is relative to each recall's best hit rather than a
fixed threshold. The engine's `MemoryVerifier` protocol is deprecated in favour
of `MemorySelector`. The original five `memory.*` tool names are unchanged
and the read-only vs mutating descriptor split is preserved — `memory.get`
joined the read-only set and `memory.restore` the mutating one, so read-only
profiles gain the lookup but never the reactivation; `memory.write`
reports what actually happened — the tool emits `written`/`deduplicated` from
the store's `(entry, created)` outcome (`writeEntryOutcome`), so a write that
deduplicated against an active entry is reported as a duplicate returning the
existing entry, not as a save. `memory.update`
is an in-place content replacement that preserves the entry id (it does not
supersede), and no `global` entry scope is implemented or advertised — only
`project` (the Assistant's global graph is a separate graph file, not an entry
scope). The public DTO surfaces only `.project`; the store maps it
internally to the engine's scope (`.all`) for `memory.search` and the
automatic recall pipeline, so the richer engine scopes never leak through the
facade.
